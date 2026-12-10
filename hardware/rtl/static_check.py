"""Bounded structural elaboration; validation stubs never enter the RTL release."""
import re
from pathlib import Path


def uncomment(source):
    return re.sub(r'("(?:\\.|[^"\\])*")|/\*.*?\*/|//[^\n]*',
                  lambda match: match.group(1) or ' ', source, flags=re.S)


def module_signatures(source):
    """Keep exact generated port/parameter declarations, dropping implementation."""
    code = uncomment(source)
    result = {}
    for match in re.finditer(r'\bmodule\s+(\w+)\b(.*?)\bendmodule\b', code, re.S):
        name, body = match.groups()
        end = body.find(';')
        if end < 0:
            raise ValueError(f'{name}: missing module header terminator')
        header, body = body[:end + 1], body[end + 1:]
        # Function-local input declarations are not module ports. Preserve
        # constant functions for parameterized primitive port dimensions.
        functions = re.findall(r'\bfunction\b.*?\bendfunction\b', body, re.S)
        body = re.sub(r'\b(?:function|task)\b.*?\bend(?:function|task)\b', ' ', body, flags=re.S)
        declarations = re.findall(r'(?m)^\s*(?:input|output|inout|parameter|localparam)\b[^;]*;', body)
        result[name] = f'module {name}{header}\n' + '\n'.join(declarations + functions) + '\nendmodule\n'
    if not result:
        raise ValueError('no module definitions found in delivered source')
    return result


def validate_modules(files, work, physical_limit=11*(1<<30), timeout_seconds=600):
    """Elaborate every actual module body once against child signatures only."""
    files = [Path(path).resolve() for path in files]
    work = Path(work).resolve()
    work.mkdir(parents=True, exist_ok=True)
    signatures, owners, definitions = {}, {}, {}
    for path in files:
        defined = module_signatures(path.read_text())
        definitions[path] = set(defined)
        for name, signature in defined.items():
            if name in owners:
                raise ValueError(f'duplicate module definition: {name}')
            signatures[name], owners[name] = signature, path
    checked = []
    for name, path in sorted(owners.items()):
        # A file may define several modules. Keep all of those real bodies;
        # replace only modules from other files with exact child signatures.
        stubs = work / (name + '-child-signatures.v')
        stubs.write_text('\n'.join(signature for child, signature in sorted(signatures.items())
                                   if child not in definitions[path]))
        log = work / (name + '.log')
        command = ['iverilog', '-g2012', '-Wportbind', '-Wimplicit', '-s', name,
                   '-o', str(work / (name + '.vvp')), str(path), str(stubs)]
        from memory_guard import run_bounded
        import os
        try:
            returncode = run_bounded(command, cwd=work, environment=dict(os.environ),
                                     log=log, limit_bytes=physical_limit, timeout_seconds=timeout_seconds)
        except RuntimeError as error:
            raise RuntimeError(f'bounded static elaboration stopped for {name}: {log}: {error}') from error
        output=log.read_text()
        if returncode or re.search(r'\b(?:warning|error):', output, re.I):
            raise RuntimeError(f'bounded static elaboration failed for {name}: {log}')
        checked.append(name)
    return {'method': 'per-module actual source with temporary child signatures',
            'modules': checked, 'module_count': len(checked),
            'full_hierarchy_elaboration': False,
            'parameterization': 'module defaults; parent overrides checked against preserved child signatures',
            'temporary_validation_files': str(work)}
