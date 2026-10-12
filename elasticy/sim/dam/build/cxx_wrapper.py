#!/usr/bin/env python3
"""Compile Bluesim schedules in parallel using the selected C++ compiler."""
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import subprocess
import sys


def main():
    args = sys.argv[1:]
    compiler = os.environ['DAM_CXX']
    if os.environ.get('DAM_LINK_MODE', 'ordinary') == 'ordinary':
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
    jobs = max(1, int(os.environ.get('DAM_BUILD_JOBS', '1')))
    parts = max(jobs, (sum(1 for _ in source.open()) + 79999) // 80000)
    splitter = Path(__file__).resolve().parents[3] / 'res/split_schedule.py'
    subprocess.run([sys.executable, str(splitter), str(source), str(parts)],
                   env=dict(os.environ, BSC_SPLIT_MIN_LINES='0'), check=True)
    output_index = args.index('-o')
    output = args[output_index + 1]
    flags = [x for i, x in enumerate(args) if i not in (output_index, output_index + 1) and x != str(source)]
    sources = sorted(source.parent.glob('schedule_part_*.cxx')) + [source]
    def compile_part(path):
        obj = path.with_suffix('.part.o')
        subprocess.run([compiler, *flags, '-I', str(source.parent), '-o', str(obj), str(path)], check=True)
        return obj
    with ThreadPoolExecutor(max_workers=jobs) as pool:
        objects = list(pool.map(compile_part, sources))
    subprocess.run(['ld', '-r', '-o', output, *map(str, objects)], check=True)
    for obj in objects:
        obj.unlink()


if __name__ == '__main__':
    main()
