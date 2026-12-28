"""Encode each distinct BSV configuration once, preserving production pack rules."""
from concurrent.futures import ThreadPoolExecutor
import fcntl
import hashlib
import json
from pathlib import Path
import platform
import re
import subprocess
import sys
import tempfile

from build import ROOT, ELASTICY, common, digest, encode, run, tool

_DECL = re.compile(r'(?m)^[ \t]*Maybe#\([^\n]+\) cfg_(\d+)\s*=')
_DISPLAY = re.compile(r'\$display\("OPCONFIG (\d+) %h", bits_(\d+)\);')


def _sha(text):
    return hashlib.sha256(text.encode()).hexdigest()


def _identity(scalar_bits, pmu_sets):
    files = [Path(__file__), ROOT/'build.py']
    for directory in (ELASTICY/'src', ELASTICY/'bsc-contrib/Libraries'):
        files += sorted(directory.rglob('*.bsv'))
    bsc, cxx = tool('bsc'), tool('c++')
    return dict(scalar_bits=scalar_bits, pmu_sets=pmu_sets,
                compiler=subprocess.check_output([bsc, '-v'], text=True), bsc=bsc,
                cxx=cxx, cxx_version=subprocess.check_output([cxx, '--version'], text=True),
                platform=platform.platform(), cpp_optimization='-O0',
                files={str(p.relative_to(ELASTICY)): digest(p) for p in files})


def _split(source):
    matches = list(_DECL.finditer(source))
    if not matches:
        return None
    finish = source.index('$finish(0);', matches[-1].start())
    blocks = []
    seen = set()
    for match, end in zip(matches, [m.start() for m in matches[1:]]+[finish]):
        index = int(match[1])
        if index in seen:
            raise ValueError(f'duplicate encoder configuration {index}')
        seen.add(index)
        block = source[match.start():end].strip()
        displays = list(_DISPLAY.finditer(block))
        if len(displays) != 1 or displays[0][1] != match[1] or displays[0][2] != match[1]:
            raise ValueError(f'configuration {index} must have one matching OPCONFIG display')
        refs = re.findall(r'\b(?:cfg|bits)_(\d+)\b', block)
        if any(ref != match[1] for ref in refs) or not re.search(r'Bit#\(16384\) bits_', block):
            raise ValueError(f'configuration {index} is not an independent 16384-bit encoding')
        block = re.sub(r'\b(cfg|bits)_\d+\b', lambda m: m[1]+'_0', block)
        block = re.sub(r'OPCONFIG \d+', 'OPCONFIG 0', block)
        blocks.append((index, block))
    return source[:matches[0].start()], source[finish:], blocks


def _sequential_source(prefix, suffix, blocks):
    # Separate rules keep constant packing in small C++ functions. One giant
    # emit rule creates huge stack frames when compiled without optimization.
    if not re.search(r'rule emit;\s*$', prefix) or not re.match(r'\$finish\(0\);\s*endrule', suffix):
        raise ValueError('unsupported configuration encoder wrapper')
    prefix = re.sub(r'rule emit;\s*$', '', prefix)
    suffix = re.sub(r'^\$finish\(0\);\s*endrule', '', suffix)
    rules = [f'rule encode_{i} (encoder_index == {i});\n{block}\n'
             f'encoder_index <= {i+1};\nendrule\n' for i, block in enumerate(blocks)]
    return (prefix+'Reg#(UInt#(32)) encoder_index <- mkReg(0);\n'
            +''.join(rules)+f'rule finish (encoder_index == {len(blocks)});\n'
            +'$finish(0);\nendrule\n'+suffix)


def _load(path):
    try:
        data = json.loads(path.read_text())
        bits = data['bits']
        if (data['key'] == path.stem and re.fullmatch('[0-9a-f]{4096}', bits)
                and data['sha256'] == _sha(bits)):
            return bits
    except (OSError, ValueError, KeyError, TypeError):
        pass
    return None


def _save(path, bits):
    # Concurrent programs can share entries; readers never see a partial file.
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(mode='w', dir=path.parent, delete=False) as file:
            temporary = Path(file.name)
            json.dump(dict(key=path.stem, bits=bits, sha256=_sha(bits)), file)
        temporary.replace(path)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def _compile(path, scalar_bits, pmu_sets):
    build = path.parent/'encoder'
    flags = common(build, scalar_bits, pmu_sets)
    log_path = build/'build.log'
    try:
        with log_path.open('w') as log:
            run([tool('bsc'), *flags, '-u', '-g', 'mkOperatorConfigs', str(path)], log)
            # The program prints constants once. Optimizing its C++ is wasted work.
            run([tool('bsc'), *flags, '-e', 'mkOperatorConfigs', '-o', 'encode',
                 '-Xc++', '-O0'], log, cwd=build)
    except subprocess.CalledProcessError:
        if log_path.is_file():
            tail = '\n'.join(log_path.read_text(errors='replace').splitlines()[-60:])
            sys.stderr.write(f'--- {log_path} (tail) ---\n{tail}\n')
        raise
    return subprocess.check_output(['./encode'], text=True, cwd=build)


def _batch(entries, prefix, suffix, cache, scalar_bits, pmu_sets):
    key = _sha('\n'.join(key for key, _ in entries))
    directory = cache/'builds'/key
    directory.mkdir(parents=True, exist_ok=True)
    with (directory/'lock').open('w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if all(_load(cache/'values'/f'{key}.json') is not None for key, _ in entries):
            return
        blocks = []
        for index, (_, block) in enumerate(entries):
            block = re.sub(r'\b(cfg|bits)_0\b', lambda m: f'{m[1]}_{index}', block)
            blocks.append(block.replace('OPCONFIG 0 ', f'OPCONFIG {index} ')+'\n')
        source = _sequential_source(prefix, suffix, blocks)
        path = directory/'OperatorConfigs.bsv'
        if not path.exists() or path.read_text() != source:
            path.write_text(source)
        output = _compile(path, scalar_bits, pmu_sets)
        values = {}
        for line in output.splitlines():
            parts = line.split()
            if not parts or parts[0] != 'OPCONFIG':
                continue
            if len(parts) != 3 or not re.fullmatch('[0-9a-fA-F]{4096}', parts[2]):
                raise ValueError('invalid packed BSV configuration')
            index = int(parts[1])
            if index in values:
                raise ValueError('duplicate packed BSV configuration')
            values[index] = parts[2].lower()
        if set(values) != set(range(len(entries))):
            raise ValueError('configuration encoder omitted or added nodes')
        for index, (key, _) in enumerate(entries):
            _save(cache/'values'/f'{key}.json', values[index])


def encode_graph(path, scalar_bits, pmu_sets, jobs, batch_size=256, *, cache_root=None):
    if jobs < 1 or batch_size < 1:
        raise ValueError('encoder jobs and batch size must be positive')
    path = Path(path).resolve()
    split = _split(path.read_text())
    if split is None:
        return encode(path, scalar_bits, pmu_sets)
    prefix, suffix, blocks = split
    context = dict(identity=_identity(scalar_bits, pmu_sets), prefix=prefix, suffix=suffix)
    context_key = _sha(json.dumps(context, sort_keys=True))
    cache = (Path(cache_root) if cache_root is not None else ROOT/'artifacts/encodings')/context_key
    (cache/'values').mkdir(parents=True, exist_ok=True)
    unique = {_sha(block): block for _, block in blocks}
    values = {key: _load(cache/'values'/f'{key}.json') for key in unique}
    missing = [(key, block) for key, block in unique.items() if values[key] is None]
    batches = [missing[i:i+batch_size] for i in range(0, len(missing), batch_size)]
    print(f'Encoding {len(blocks)} BSV configurations: {len(unique)} distinct, '
          f'{len(unique)-len(missing)} cached, {len(batches)} batches, {jobs} jobs', flush=True)
    with ThreadPoolExecutor(max_workers=jobs) as pool:
        list(pool.map(lambda entries: _batch(entries, prefix, suffix, cache, scalar_bits, pmu_sets), batches))
    for key, _ in missing:
        values[key] = _load(cache/'values'/f'{key}.json')
        if values[key] is None:
            raise ValueError('missing or corrupt encoded configuration cache entry')
    return '\n'.join(f'OPCONFIG {index} {values[_sha(block)]}' for index, block in blocks)+'\n'
