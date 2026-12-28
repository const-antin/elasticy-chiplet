#!/usr/bin/env python3
"""Compile Bluesim schedules in parallel using the selected C++ compiler."""
from concurrent.futures import ThreadPoolExecutor
import os
import json
from pathlib import Path
import subprocess
import sys


def main():
    args = sys.argv[1:]
    compiler = os.environ['DAM_CXX']
    if os.environ.get('DAM_LINK_MODE', 'ordinary') in ('ordinary', 'shared'):
        args = [x for x in args if x not in ('-Wl,-Bsymbolic', '-Bsymbolic')]
    if 'clang' in Path(compiler).name:
        # Generated schedules access enormous nested hardware-state records.
        # Clang's type-based alias analysis can dominate their build time.
        # Conservative aliasing preserves behavior and avoids those scans.
        args = ['-fbracket-depth=4096', '-fno-strict-aliasing', *args]
    source = next((Path(x) for x in args if x.endswith('.cxx') and Path(x).name.startswith('model_mk')), None)
    if source is None or '-c' not in args:
        subprocess.run([compiler, *args], check=True)
        return
    # Modern BSC (2026.07+ / fastbsc) natively partitions large schedules into
    # model_mkFoo.cxx + model_mkFoo_part_0..N.cxx and compiles them in parallel
    # via compile_mkFoo.mk. Do not run split_schedule.py on pre-split files.
    m_part = '_part_' in source.stem
    sib_parts = sorted(
        source.parent.glob(f'{source.stem}_part_*.cxx') if not m_part
        else source.parent.glob(f'{source.stem.split("_part_")[0]}_part_*.cxx'),
        key=lambda p: int(p.stem.rsplit('_', 1)[1]),
    )
    if m_part or sib_parts or ('static void schedule_posedge_CLK(' not in source.read_text(errors='ignore')):
        call_args = list(args)
        if os.environ.get('DAM_CXX_TAIL_O0') == '1':
            if 'clang' not in Path(compiler).name:
                raise RuntimeError('DAM_CXX_TAIL_O0 requires Clang with GlobalISel CSE flags')
            is_head = not m_part
            is_tail = bool(sib_parts) and (source.name == sib_parts[-1].name)
            if is_head or is_tail:
                call_args = [x for x in call_args if not x.startswith('-O')] + [
                    '-O0', '-mllvm', '-enable-cse-in-irtranslator=false',
                    '-mllvm', '-enable-cse-in-legalizer=false',
                ]
        subprocess.run([compiler, *call_args], check=True)
        return
    jobs = max(1, int(os.environ.get('DAM_BUILD_JOBS', '1')))
    parts = max(jobs, (sum(1 for _ in source.open()) + 79999) // 80000)
    splitter = Path(__file__).resolve().parents[3] / 'res/split_schedule.py'
    subprocess.run([sys.executable, str(splitter), str(source), str(parts)],
                   env=dict(os.environ, BSC_SPLIT_MIN_LINES='0'), check=True)
    output_index = args.index('-o')
    output = args[output_index + 1]
    flags = [x for i, x in enumerate(args) if i not in (output_index, output_index + 1) and x != str(source)]
    sources = sorted(source.parent.glob('schedule_part_*.cxx')) + [source]
    tail_o0 = os.environ.get('DAM_CXX_TAIL_O0') == '1'
    tail = max((p for p in sources if p != source),
               key=lambda p: int(p.stem.rsplit('_', 1)[1]), default=None)
    overrides = {}
    if tail_o0:
        if 'clang' not in Path(compiler).name:
            raise RuntimeError('DAM_CXX_TAIL_O0 requires Clang with GlobalISel CSE flags')
        for path in (source, tail):
            if path is not None:
                overrides[path.name] = ['-O0', '-mllvm', '-enable-cse-in-irtranslator=false',
                                        '-mllvm', '-enable-cse-in-legalizer=false']
        source.with_suffix('.native-overrides.json').write_text(json.dumps(overrides, indent=2)+'\n')
    def compile_part(path):
        part_flags = flags
        if path.name in overrides:
            part_flags = [x for x in flags if not x.startswith('-O')] + overrides[path.name]
        obj = path.with_suffix('.part.o')
        subprocess.run([compiler, *part_flags, '-I', str(source.parent), '-o', str(obj), str(path)], check=True)
        return obj
    with ThreadPoolExecutor(max_workers=jobs) as pool:
        objects = list(pool.map(compile_part, sources))
    subprocess.run(['ld', '-r', '-o', output, *map(str, objects)], check=True)
    for obj in objects:
        obj.unlink()


if __name__ == '__main__':
    main()
