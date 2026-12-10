#!/usr/bin/env python3
"""Generate Make dependency rules for BSV files by tracing imports from a root file.

Usage: python3 gen_bsv_deps.py BUILD_DIR ROOT_FILE SRC_DIR [SRC_DIR2 ...] [--top MODULE]
Outputs a Makefile to stdout with .bo targets and their dependencies,
including only packages transitively reachable from ROOT_FILE.
When --top MODULE is given, the root file's compilation includes -g MODULE.
"""
import os, sys, re, shlex, subprocess

def main():
    args = sys.argv[1:]
    top_module = None
    if '--top' in args:
        idx = args.index('--top')
        top_module = args[idx + 1]
        args = args[:idx] + args[idx + 2:]

    build_dir = args[0]
    root_file = args[1]
    src_dirs = args[2:]

    pkg_to_file = {}
    for src_dir in src_dirs:
        for root, _, files in os.walk(src_dir):
            for f in files:
                if f.endswith('.bsv'):
                    pkg = f[:-4]
                    if pkg not in pkg_to_file:
                        pkg_to_file[pkg] = os.path.join(root, f)

    # The root file always wins its package name: checked-in test programs
    # (e.g. test/attention_*/PackedConfigs.bsv) must not shadow a generated
    # TOPFILE that shares the package name.
    root_pkg_name = os.path.basename(root_file).replace('.bsv', '')
    if os.path.isfile(root_file):
        pkg_to_file[root_pkg_name] = root_file

    import_cache = {}
    def get_local_deps(pkg):
        if pkg in import_cache:
            return import_cache[pkg]
        filepath = pkg_to_file.get(pkg)
        if not filepath:
            import_cache[pkg] = []
            return []
        # Use BSC's actual preprocessor: inactive backend imports must not
        # enter the graph, and includes may introduce additional definitions.
        options = shlex.split(os.environ.get('BSC_PATHS', ''))
        definitions = shlex.split(os.environ.get('BSC_DEFS', ''))
        macros = []
        i = 0
        while i < len(definitions):
            flag = definitions[i]
            if flag == '-D':
                macros.extend(definitions[i:i+2]); i += 2
            elif flag.startswith('-D'):
                macros.append(flag); i += 1
            else:
                i += 1
        processed = subprocess.run(
            ['bsc', '-E', '-cpp', '-Xcpp', '-Wno-invalid-pp-token',
             *options, *macros, filepath], check=True, capture_output=True, text=True,
            env=dict(os.environ, LC_ALL='C', LANG='C'))
        deps = [m for m in re.findall(r'\bimport\s+(\w+)\s*::', processed.stdout)
                if m in pkg_to_file]
        import_cache[pkg] = deps
        return deps

    root_pkg = os.path.basename(root_file).replace('.bsv', '')
    reachable = set()
    queue = [root_pkg]
    while queue:
        pkg = queue.pop()
        if pkg in reachable or pkg not in pkg_to_file:
            continue
        reachable.add(pkg)
        queue.extend(get_local_deps(pkg))

    targets = []
    for pkg in sorted(reachable):
        filepath = pkg_to_file[pkg]
        local_deps = get_local_deps(pkg)
        dep_bos = ' '.join(f'{build_dir}/{d}.bo' for d in local_deps if d in reachable)
        target = f'{build_dir}/{pkg}.bo'
        targets.append(target)
        print(f'{target}: {filepath} {dep_bos}')
        print(f'\t@echo "--- {filepath} ---"')
        if top_module and pkg == root_pkg:
            print(f'\t@$(BSC_CMD) -g {top_module} {filepath}')
        else:
            print(f'\t@$(BSC_CMD) {filepath}')
        print()

    print('.PHONY: all')
    print(f'all: {" ".join(targets)}')

if __name__ == '__main__':
    main()
