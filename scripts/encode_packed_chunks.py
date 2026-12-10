"""Encode generated configurations using constant-folded Bluespec pack() results.

BSV remains responsible for type checking and pack().  Unlike the legacy smoke
FSM, no runtime selector spans the program. The default backend extracts the
literal writes from BSC's generated Verilog,
avoiding simulator/C++ compilation entirely. It accepts only literal constants,
never evaluates Verilog expressions. The independent Bluesim backend writes in
<=32-bit pieces. Unspecified union padding is consistently resolved to zero.
"""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]

# Keep this helper in the generated encoder, not the hardware dependency tree.
# The final partial word must not acquire extra leading hex digits.
WORD_WRITER = r'''
function Action writePackedWords(File fh, AnyGroupConfig cfg);
  action
    Bit#(SizeOf#(AnyGroupConfig)) bits = pack(cfg);
    Integer width = valueOf(SizeOf#(AnyGroupConfig));
    Integer headWidth = ((width-1)%32)+1;
    Bit#(32) head = truncate(bits >> (width-headWidth));
    $fwrite(fh, "%0" + integerToString((headWidth+3)/4) + "h", head);
    for (Integer i = (width-headWidth)/32-1; i >= 0; i = i-1) begin
      Bit#(32) word = truncate(bits >> (32*i));
      $fwrite(fh, "%08h", word);
    end
    $fwrite(fh, "\n");
  endaction
endfunction
'''


def split_records(text):
    """Read generated records and the explicit emission order; never sort IDs."""
    module_match = re.search(r'\(\* synthesize \*\)\s*module mkPackedConfigsSmoke\b', text)
    if module_match is None:
        raise ValueError('missing generated mkPackedConfigsSmoke encoder')
    module = module_match.start()
    matches = list(re.finditer(r'^Reconfigurable\w+_Config config_(\d+) = ', text[:module], re.M))
    if not matches:
        raise ValueError('no generated group configuration records found')
    prefix = text[:matches[0].start()]
    records = {int(m[1]): text[m.start():matches[i+1].start() if i+1 < len(matches) else module]
               for i, m in enumerate(matches)}
    if len(records) != len(matches):
        raise ValueError('duplicate configuration IDs')
    entries = [(tag, int(index)) for tag, index in re.findall(
        r'encoder\.writeInstruction\(tagged (\w+) config_(\d+)\);', text[module:])]
    if len(entries) != len(records) or {i for _, i in entries} != set(records):
        raise ValueError('emission order does not cover each configuration exactly once')
    return prefix, records, entries


def emit_chunk(prefix, records, entries, number, backend="bluesim"):
    name = f'PackedEncoderChunk{number}'
    source = prefix.replace('package PackedConfigs;', f'package {name};')
    source += '\n'.join(records[index] for _, index in entries)
    if backend == "bluesim":
        source += WORD_WRITER
    source += f'''\n(* synthesize *)
module mk{name}(Empty);
  rule encode;
    File fh <- $fopen("instructions.hex", "w");
    if (fh == InvalidFile) begin
      $display("ERROR: encoder could not open instructions.hex");
      $finish(1);
    end else begin
      $fwrite(fh, "%08h\\n", 32'd{len(entries)});
'''
    for tag, index in entries:
        if backend == 'bluesim':
            source += f'      writePackedWords(fh, tagged {tag} config_{index});\n'
        else:
            source += f'      AnyGroupConfig instruction_{index} = tagged {tag} config_{index};\n'
            source += f'      $fwrite(fh, "%h\\n", pack(instruction_{index}));\n'
    source += '      $fclose(fh);\n      $finish(0);\n    end\n  endrule\nendmodule\nendpackage\n'
    return name, source


def extract_constants(rtl, count):
    """Read only BSC-folded $fwrite literals; reject expressions/unknown bits.

    This is deliberately a tiny accepted grammar, not a Verilog interpreter.
    If a compiler changes its output shape, fail closed and use --backend
    bluesim to serialize the same typed input through a simulator instead.
    """
    calls = re.findall(r'\$fwrite\s*\((.*?)\)\s*;', rtl, re.S)
    if len(calls) != count+1 or len(re.findall(r'\$fwrite\b', rtl)) != count+1:
        raise ValueError('BSC literal encoder has the wrong number of writes')
    parsed = []
    handles = set()
    for call in calls:
        m = re.fullmatch(r'\s*(\w+)\s*,\s*"(%(?:08)?h\\n)"\s*,\s*'
                         r"(\d+)'([hdbHDB])([0-9a-fA-F_]+)\s*", call)
        if m is None:
            raise ValueError('BSC encoder emitted a nonliteral write; use --backend bluesim')
        handle, fmt, width, base, digits = m.groups()
        width = int(width)
        value = int(digits.replace('_', ''), {'h': 16, 'd': 10, 'b': 2}[base.lower()])
        if width < 1 or value.bit_length() > width:
            raise ValueError('BSC literal exceeds its declared width')
        handles.add(handle)
        parsed.append((fmt, width, value))
    if len(handles) != 1 or parsed[0] != ('%08h\\n', 32, count):
        raise ValueError('BSC literal encoder has an invalid count/header')
    payload = []
    for fmt, width, value in parsed[1:]:
        if fmt != '%h\\n':
            raise ValueError('BSC literal encoder has an unexpected output format')
        payload.append(f'{value:0{(width+3)//4}x}')
    if len({width for _, width, _ in parsed[1:]}) != 1:
        raise ValueError('BSC literal encoder has inconsistent instruction widths')
    return payload


def read_payload(path, count):
    lines = path.read_text().splitlines()
    if not lines or not all(re.fullmatch('[0-9a-fA-F]+', line) for line in lines):
        raise ValueError(f'{path}: malformed instruction hex')
    if int(lines[0], 16) != count or len(lines) != count+1:
        raise ValueError(f'{path}: wrong instruction count')
    if len({len(line) for line in lines[1:]}) != 1:
        raise ValueError(f'{path}: inconsistent instruction widths')
    return lines[1:]


def encode(packed, out_dir, bsc_defs='', *, chunk_size=128, jobs=2, make_cmd=None, env=None, backend='constants'):
    if backend not in ('constants', 'bluesim'):
        raise ValueError('backend must be constants or bluesim')
    if chunk_size < 1 or jobs < 1:
        raise ValueError('chunk-size and jobs must be positive')
    packed, output = Path(packed).resolve(), Path(out_dir).resolve()
    prefix, records, entries = split_records(packed.read_text())
    output.mkdir(parents=True, exist_ok=True)
    # Fresh build directories are required: BSC freshness ignores macro changes.
    # They also isolate concurrent invocations and retain failure diagnostics.
    run_dir = Path(tempfile.mkdtemp(prefix='run-', dir=output))
    build, binary = run_dir / 'build', run_dir / 'bin'
    chunks = [entries[i:i+chunk_size] for i in range(0, len(entries), chunk_size)]
    environment = os.environ.copy()
    environment.update(env or {})
    environment.update(LC_ALL='C', LANG='C')
    environment['BSC_DEFS'] = bsc_defs
    make_cmd = list(make_cmd or ['make'])
    started = time.monotonic()
    # b_compile_mono omits make's validator; preserve that check explicitly.
    with (run_dir / 'validation.log').open('w') as log:
        subprocess.run(['python3', str(ROOT/'hardware/res/validate_program.py'), str(packed)],
                       cwd=ROOT/'hardware', env=environment, stdout=log,
                       stderr=subprocess.STDOUT, check=True)

    def encode_part(number):
        part = chunks[number]
        directory = run_dir / f'chunk-{number:04d}'
        directory.mkdir()
        name, source = emit_chunk(prefix, records, part, number, backend)
        path = directory / f'{name}.bsv'
        path.write_text(source)
        start = time.monotonic()
        with (directory / 'build.log').open('w') as log:
            common = [*make_cmd, '-C', str(ROOT/'hardware'),
                      f'TOPFILE={path}', f'TOPMODULE=mk{name}']
            if backend == 'constants':
                command = [*common, 'v_compile',
                    f'V_BUILD_DIR={build}', f'V_RTL_DIR={build}/rtl', f'BIN_DIR={binary}',
                    'BSC_VERILOG_FLAGS=-aggressive-conditions -no-warn-action-shadowing '
                    f'-cpp -steps 20000000 -steps-warn-interval 5000000 -unspecified-to 0 {bsc_defs}']
                artifact = build / 'rtl' / f'mk{name}.v'
            else:
                command = [*common, 'b_compile_mono', 'b_link', 'b_sim',
                    f'BSC_DEFS={bsc_defs} -unspecified-to 0', f'B_SIM_BUILD_DIR={build}',
                    f'BIN_DIR={binary}', f'SIM_WORK_DIR={directory}']
                artifact = build / f'mk{name}.cxx'
            subprocess.run(command, env=environment, stdout=log,
                           stderr=subprocess.STDOUT, check=True)
        if backend == 'constants':
            payload = extract_constants(artifact.read_text(), len(part))
            (directory/'instructions.hex').write_text(
                f'{len(part):08x}\n'+'\n'.join(payload)+'\n')
        payload = read_payload(directory / 'instructions.hex', len(part))
        print(f'encoded chunk {number+1}/{len(chunks)} ({len(part)} instructions)', flush=True)
        return payload, {'instructions': len(part), 'seconds': time.monotonic()-start,
                        'generated_bytes': artifact.stat().st_size}

    # Populate immutable dependencies first. Subsequent chunks use distinct top
    # modules and build products, while reading these same dependency objects.
    result = [encode_part(0)]
    with ThreadPoolExecutor(max_workers=jobs) as pool:
        result.extend(pool.map(encode_part, range(1, len(chunks))))
    payload = [line for part, _ in result for line in part]
    if len({len(line) for line in payload}) != 1:
        raise ValueError('chunks disagree on encoded instruction width')
    target = output / 'instructions.hex'
    temporary = run_dir / 'instructions.hex'
    temporary.write_text(f'{len(payload):08x}\n'+'\n'.join(payload)+'\n')
    report = {'instructions': len(payload), 'hex_digits': len(payload[0]),
              'seconds': time.monotonic()-started, 'bsc_defs': bsc_defs,
              'padding': 0, 'backend': backend, 'chunks': [stats for _, stats in result]}
    (run_dir/'report.json').write_text(json.dumps(report, indent=2)+'\n')
    os.replace(temporary, target)
    print(f'ENCODED {len(payload)} instructions in {report["seconds"]:.2f}s: {target}', flush=True)
    return target


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--packed', type=Path, required=True)
    parser.add_argument('--out-dir', type=Path, required=True)
    parser.add_argument('--bsc-defs', default='')
    parser.add_argument('--chunk-size', type=int, default=128)
    parser.add_argument('--jobs', type=int, default=2)
    parser.add_argument('--backend', choices=['constants', 'bluesim'], default='constants')
    args = parser.parse_args()
    encode(args.packed, args.out_dir, args.bsc_defs, chunk_size=args.chunk_size, jobs=args.jobs, backend=args.backend)


if __name__ == '__main__':
    main()
