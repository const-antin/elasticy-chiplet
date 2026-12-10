#!/usr/bin/env python3
"""Generate and audit the self-contained RTL freeze. Never invokes DAM."""
import argparse
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
DEFINES = ['RTL_FREEZE', 'SYNTHESIS', 'HYBRID_VC', 'SIM_SCALAR_BITS=16']
TOP = 'mkRTLFreezeTop'
SOURCE = 'src/System/RTLFreezeTop.bsv'


def remove_simulation_regions(source):
    """Honor explicit synthesis pragmas; never delete unmarked functional code."""
    output = []
    depth = 0
    for line in source.splitlines(keepends=True):
        if re.search(r'\b(?:synopsys|synthesis|pragma)\s+translate_off\b', line):
            depth += 1
        elif re.search(r'\b(?:synopsys|synthesis|pragma)\s+translate_on\b', line):
            if not depth:
                raise ValueError('unmatched translate_on')
            depth -= 1
        elif not depth:
            output.append(line)
    if depth:
        raise ValueError('unmatched translate_off')
    return ''.join(output)


def code_only(source):
    # Preserve strings as whitespace so task-like words in strings do not match.
    return re.sub(r'/\*.*?\*/|//[^\n]*|"(?:\\.|[^"\\])*"', ' ', source, flags=re.S)


def audit_verilog(source, name):
    code = code_only(source)
    forbidden_tasks = re.findall(r'\$(\w+)', code)
    constant_tasks = {'signed', 'unsigned', 'clog2', 'bits', 'size', 'high', 'low', 'left', 'right'}
    bad = [x for x in forbidden_tasks if x not in constant_tasks]
    if bad:
        raise ValueError(f'{name}: non-synthesizable system task(s): {sorted(set(bad))}')
    patterns = {
        'initialization block': r'\binitial\b',
        'runtime real arithmetic': r'\b(?:real|realtime|shortreal)\b',
        'delay': r'#\s*(?:\d|\d*\.)',
        'foreign interface': r'\b(?:DPI|BDPI|VPI|PPLI)\b',
        'file-loaded primitive RegFileLoad/BRAMLoad': r'\b(?:RegFileLoad|BRAM\w*Load)\b',
        'deprecated GEMM': r'\bmkGemmNode\w*\b',
    }
    for description, pattern in patterns.items():
        if re.search(pattern, code):
            raise ValueError(f'{name}: {description}')

    # BSC can infer a tile-wide one-hot shifter from its result context, even
    # when the sliced index cannot address any of the upper bits (DC VER-37).
    # This targeted check recognizes sized literal-one shifts by signal slices;
    # it is not a general Verilog width analyzer. Full-width data/mask shifts
    # and constant shifts are deliberately outside its scope.
    pattern = r"(\d+)'[bBdDhH]0*1\s*<<\s*[A-Za-z_$][\w$]*\s*\[\s*(\d+)\s*:\s*(\d+)\s*\]"
    for match in re.finditer(pattern, code):
        width, high, low = map(int, match.groups())
        index_bits = abs(high - low) + 1
        if width > (1 << index_bits):
            raise ValueError(f'{name}: oversized one-hot shift: {match.group(0)}; '
                             f'shift at {1 << index_bits} bits then zero-extend')

    # Narrowing the shifter alone did not avoid DC VER-37: the remaining
    # tile-wide x < 128 also failed. For unsigned powers of two, checking
    # that the upper input bits are zero expresses the range without a
    # wide numerical comparator. Flag this emitted form for source repair.
    for match in re.finditer(r"<\s*(\d+)'([bBdDhH])([0-9a-fA-F_]+)", code):
        width, base, digits = match.groups()
        value = int(digits.replace('_', ''), {'b': 2, 'd': 10, 'h': 16}[base.lower()])
        if int(width) > 128 and value > 0 and value & (value - 1) == 0:
            raise ValueError(f'{name}: wide power-of-two range comparison: {match.group(0)}; '
                             'use an upper-bit zero test')


def instantiated_module_counts(source):
    code = code_only(source)
    # BSC and its standard primitives emit instances at statement/line starts.
    instances = re.findall(r'(?:^|[;\n])\s*(\w+)\s*(?:#\s*\([\s\S]*?\)\s*)?\s+\w+\s*\(', code)
    keywords = {'module', 'function', 'task', 'if', 'else', 'for', 'while', 'case',
                'always', 'always_ff', 'always_comb', 'assign', 'input', 'output',
                'wire', 'reg', 'parameter', 'localparam', 'generate', 'begin', 'end',
                'endmodule', 'endfunction', 'endtask', 'endgenerate', 'initial'}
    return Counter(x for x in instances if x not in keywords)


def instantiated_modules(source):
    return set(instantiated_module_counts(source))


def hierarchy_counts(top, files):
    """Count elaborated BSC instances, including repeated reusable partitions."""
    modules = {}
    for path in files:
        for name, body in re.findall(r'\bmodule\s+(\w+)\b(.*?)\bendmodule\b', code_only(path.read_text()), re.S):
            modules[name] = instantiated_module_counts(body)
    cache, active = {}, set()
    def visit(name):
        if name in cache:
            return cache[name]
        if name in active:
            raise ValueError(f'recursive module hierarchy: {name}')
        if name not in modules:
            raise ValueError(f'unresolved counted module: {name}')
        active.add(name)
        counts = Counter({name: 1})
        for child, multiplicity in modules[name].items():
            for descendant, count in visit(child).items():
                counts[descendant] += multiplicity * count
        active.remove(name)
        cache[name] = counts
        return counts
    return dict(sorted(visit(top).items()))


def dependency_closure(top, directories):
    modules = {}
    for directory in directories:
        for path in sorted(Path(directory).glob('*.v')):
            for module in re.findall(r'\bmodule\s+(\w+)', code_only(path.read_text())):
                modules.setdefault(module, path)
    required, visited = [], set()
    def visit(module):
        if module in visited:
            return
        visited.add(module)
        if module not in modules:
            raise ValueError(f'unresolved Verilog module: {module}')
        path = modules[module]
        if path not in required:
            required.append(path)
        for dependency in sorted(instantiated_modules(path.read_text())):
            visit(dependency)
    visit(top)
    return required


def run(command, *, log=None, cwd=ROOT, physical_limit=None, timeout_seconds=None, monitor_memory=False):
    environment = dict(os.environ, LC_ALL='C')
    if log:
        if physical_limit is not None or monitor_memory:
            from memory_guard import run_bounded
            returncode = run_bounded(command, cwd=cwd, environment=environment, log=log, limit_bytes=physical_limit, timeout_seconds=timeout_seconds)
        else:
            with Path(log).open('w') as output:
                returncode = subprocess.run(command, cwd=cwd, stdout=output, stderr=subprocess.STDOUT, env=environment).returncode
        if returncode:
            print(Path(log).read_text()[-6000:], file=sys.stderr)
            raise RuntimeError(f'command failed ({returncode}); see {log}')
    else:
        subprocess.run(command, cwd=cwd, check=True, env=environment)


def bsc_library():
    executable = shutil.which('bsc')
    if not executable:
        raise RuntimeError('bsc is required')
    # A BLUESPECDIR override is permitted for packaged compiler installations.
    root = Path(os.environ.get('BLUESPECDIR', str(Path(executable).resolve().parent.parent / 'lib')))
    if not (root / 'Verilog').is_dir():
        raise RuntimeError('cannot locate BSC Verilog library; set BLUESPECDIR')
    return root


def source_manifest(extra_sources=()):
    paths = list((ROOT / 'src').rglob('*.bsv'))
    paths += [Path(p).resolve() for p in extra_sources]
    paths += [p for p in (ROOT / 'res').rglob('*') if p.is_file()]
    contrib = ROOT / 'bsc-contrib' / 'Libraries'
    if contrib.exists():
        paths += list(contrib.rglob('*.bsv'))
    return {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in sorted(set(paths))}


def build(args):
    work = args.build_dir.resolve()
    objects, raw, logs = work / 'objects', work / 'raw', work / 'logs'
    for path in [objects, raw, logs]:
        path.mkdir(parents=True, exist_ok=True)
    library = bsc_library()
    source = (ROOT / args.source).resolve()
    sources = source_manifest([source])
    source_record = work / 'source-manifest.json'
    if args.package_only:
        if not source_record.exists() or json.loads(source_record.read_text()) != sources:
            raise ValueError('package-only requires a successful generation with unchanged BSV sources')
    directories = sorted({p.parent for p in (ROOT / 'src').rglob('*.bsv')})
    contrib = ROOT / 'bsc-contrib' / 'Libraries'
    if contrib.exists():
        directories += sorted({p.parent for p in contrib.rglob('*.bsv')})
    search = ':'.join(map(str, [source.parent, *directories, ROOT / 'res'])) + ':+'
    command = ['bsc', '-u', '-verilog', '-cpp', '-Xcpp', '-Wno-invalid-pp-token',
               '-aggressive-conditions', '-no-warn-action-shadowing',
               '-remove-dollar', '-remove-unused-modules',
               '-steps-max-intervals', '1000000', '+RTS', '-K3G', *([] if args.unlimited_bsc_memory else ['-M' + args.bsc_max_heap]), '-RTS',
               '-bdir', str(objects), '-vdir', str(raw), '-info-dir', str(objects),
               '-p', search]
    defines = list(DEFINES)
    if args.pipeline_alus:
        defines.append('PIPELINE_ALUS')
    for definition in defines:
        command.extend(['-D', definition])
    command.extend(['-g', args.top, args.source])
    (work / 'command.json').write_text(json.dumps(command, indent=2) + '\n')
    if not args.package_only:
        print(f'Generating {args.top}; log: {logs / "bsc.log"}', flush=True)
        run(command, log=logs / 'bsc.log', monitor_memory=True,
            physical_limit=None if args.unlimited_bsc_memory else int(args.max_physical_gib*(1<<30)))
        if source_manifest([source]) != sources:
            raise ValueError('BSV sources changed during generation; rerun the build for a consistent hierarchy')
        source_record.write_text(json.dumps(sources, indent=2) + '\n')
    files = dependency_closure(args.top, [raw, library / 'Verilog'])
    release = args.output.resolve()
    release.mkdir(parents=True, exist_ok=True)
    prep = work / 'preprocess'
    prep.mkdir(exist_ok=True)
    names = []
    provenance = []
    for source in files:
        original = source.read_text()
        clean = remove_simulation_regions(original)
        candidate = prep / source.name
        candidate.write_text(clean)
        target = release / source.name
        run(['iverilog', '-g2012', '-E', '-DBSV_NO_INITIAL_BLOCKS', '-DSYNTHESIS',
             '-I', str(library / 'Verilog'), '-o', str(target), str(candidate)])
        audit_verilog(target.read_text(), target.name)
        names.append(target.name)
        provenance.append({'file': target.name, 'origin': 'generated' if source.parent == raw else 'bsc-library',
                           'input_sha256': hashlib.sha256(original.encode()).hexdigest(),
                           'output_sha256': hashlib.sha256(target.read_bytes()).hexdigest()})
    counts = hierarchy_counts(args.top, [release / name for name in names])
    if args.top == TOP:
        expected = {
            'mkReconfigurableCOMPUTE_DIRECT': 16,
            'mkReconfigurableMATMUL_2BUF_1BUF_WithNeighbors': 16,
            'mkBF16MatmulPipeline': 16,
            'module_matmulMacStep': 256,
            'module_bf16MacStep': 65536,
            'module_gemmTile': 0,
            'module_bf16Dot': 0,
            'mkReconfigurablePMU_3META_COMPUTE': 36,
            'mkReconfigurableIO_3META': 12,
            'mkSynthBSV_PMU': 84,
            'mkSharedALU': 68,
            'mkBF16SumSingle': 52,
            'mkBF16SumShared': 16,
            'module_bf16Sum': 0,
            'module_bf16SumStep': 1088,
            'mkHybridSystemTransportNode': 45,
            'mkHybridSystemTransportNodeBypass': 45,
            'mkHybridVCRouterCore': 45,
            'mkHybridVCRouterBypassCore': 45,
            'mkFreezeIOCell': 4,
            'mkFreezeIOCellBypass': 8,
            'mkFreezeCUCell': 16,
            'mkFreezeMMUCell': 16,
            'mkFreezePMUCellBypass': 36,
            'mkFreezeNeighborCell': 8,
            'mkFreezeNeighborCellOdd': 8,
            'mkFreezeNeighborBottom': 2,
            'mkFreezeNeighborBottomOdd': 2,
            'module_neighborGrants': 108,
        }
        for module, number in expected.items():
            if counts.get(module, 0) != number:
                raise ValueError(f'GRID_N=4 instance count mismatch for {module}: {counts.get(module, 0)} vs {number}')
    release_top = args.top
    if args.top == TOP:
        from pins import make_wrapper
        wrapper = make_wrapper((release / (TOP + '.v')).read_text(), expected_io=12, expected_pmu=336)
        audit_verilog(wrapper, 'ElasticyRTL.v')
        (release / 'ElasticyRTL.v').write_text(wrapper)
        names.append('ElasticyRTL.v')
        provenance.append({'file': 'ElasticyRTL.v', 'origin': 'pins.py',
                           'output_sha256': hashlib.sha256(wrapper.encode()).hexdigest()})
        release_top = 'ElasticyRTL'
    copying = library.parent / 'COPYING'
    if copying.exists():
        shutil.copyfile(copying, release / 'BSC-COPYING')
    (release / 'files.f').write_text('\n'.join(names) + '\n')
    compiler = subprocess.check_output(['bsc', '-v'], text=True).splitlines()[0]
    manifest = {'top': release_top, 'core': args.top, 'compiler': compiler,
        'defines': defines, 'source': args.source, 'source_sha256': sources,
        'instance_counts': counts, 'files': provenance, 'validation': {'status': 'pending'},
        'resource_limits': {'bsc_heap': None if args.unlimited_bsc_memory else args.bsc_max_heap,
                            'bsc_physical_gib': None if args.unlimited_bsc_memory else args.max_physical_gib,
                            'static_check_physical_gib': args.max_physical_gib}}
    manifest_path = release / 'manifest.json'
    manifest_path.write_text(json.dumps(manifest, indent=2) + '\n')
    print(f'Audited {len(files)} files; static check: {args.static_check}', flush=True)
    if args.static_check == 'per-module':
        from static_check import validate_modules
        validation = validate_modules([release / name for name in names], work / 'static-validation',
                                      physical_limit=int(args.max_physical_gib*(1<<30)),
                                      timeout_seconds=args.static_check_timeout)
    else:
        run(['iverilog', '-g2012', '-s', release_top, '-o', str(work / 'elaboration.vvp'),
             '-f', 'files.f'], cwd=release, log=logs / 'elaboration.log',
             physical_limit=int(args.max_physical_gib*(1<<30)), timeout_seconds=args.static_check_timeout)
        validation = {'method': 'full-hierarchy Icarus elaboration', 'full_hierarchy_elaboration': True}
    validation['status'] = 'passed'
    manifest['validation'] = validation
    manifest_path.write_text(json.dumps(manifest, indent=2) + '\n')
    print(f'PASS: complete {args.top} hierarchy generated and audited; {validation["method"]} passed at {release}', flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-dir', type=Path, default=ROOT / 'build' / 'rtl-freeze')
    parser.add_argument('--output', type=Path, default=ROOT / 'rtl' / 'generated')
    parser.add_argument('--top', default=TOP)
    parser.add_argument('--source', default=SOURCE)
    parser.add_argument('--max-physical-gib', type=float, default=11.0, help='compiler process-family physical footprint ceiling, including compressed memory')
    parser.add_argument('--unlimited-bsc-memory', action='store_true', help='explicitly disable BSC heap and physical-memory caps; still record measured peak')
    parser.add_argument('--bsc-max-heap', default='6G', help='GHC maximum heap size; does not include all physical process memory')
    parser.add_argument('--package-only', action='store_true')
    parser.add_argument('--static-check', choices=['full', 'per-module'], default='full',
                        help='full hierarchy expansion or bounded per-module structural elaboration')
    parser.add_argument('--static-check-timeout', type=float, default=600,
                        help='seconds allowed per static-check invocation (default: 600)')
    parser.add_argument('--pipeline-alus', action='store_true',
                        help='enable pipelined BF16 matmul and row/column reductions (-D PIPELINE_ALUS)')
    args = parser.parse_args()
    try:
        if args.max_physical_gib <= 0 or args.static_check_timeout <= 0 or not re.fullmatch(r'[1-9][0-9]*[KMGkmg]?', args.bsc_max_heap):
            raise ValueError('compiler memory limits must be positive sizes')
        build(args)
    except (ValueError, RuntimeError, subprocess.CalledProcessError) as error:
        print(f'FAIL: {error}', file=sys.stderr)
        return 1
    return 0

if __name__ == '__main__':
    raise SystemExit(main())
