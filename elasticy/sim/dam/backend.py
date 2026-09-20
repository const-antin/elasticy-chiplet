"""Standalone cached Bluesim models and DAM execution for Elasticy."""
from __future__ import annotations

import contextlib
import fcntl
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import re
import shutil
import signal
import subprocess
import sys
import tempfile

MODEL_CONFIG_BITS = 8192


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def source_files(repo: Path):
    elasticy = repo
    files = []
    for tree in ('src', 'res', 'bsc-contrib/Libraries'):
        for path in (elasticy / tree).rglob('*'):
            if path.is_file() and path.suffix in ('.bsv', '.h', '.c', '.cpp', '.sh', '.py', '.defines', '.bsh', '.vh'):
                files.append(path)
    node = repo / 'sim/dam/node'
    files.extend(node.rglob('*.bsv'))
    files.extend(node / name for name in ('native/node_bridge.cpp', 'native/stackfix.c'))
    files.extend((repo / 'sim/dam/build').glob('*.py'))
    return sorted(set(files))


def tool_identity():
    bsc = os.environ.get('BSC') or shutil.which('bsc')
    if not bsc:
        raise RuntimeError('DAM model build/cache requires bsc on PATH or BSC=/path/to/bsc')
    compiler = Path(bsc).resolve()
    version = subprocess.run([str(compiler), '-v'], text=True, capture_output=True, check=True)
    cxx = os.environ.get('CXX') or shutil.which('clang++') or 'c++'
    cxx_version = subprocess.run([cxx, '--version'], text=True, capture_output=True, check=True)
    cc = os.environ.get('CC', 'cc')
    cc_version = subprocess.run([cc, '--version'], text=True, capture_output=True, check=True)
    binaries = {str(compiler): digest(compiler)}
    # bsc is commonly a shell launcher around bin/core/bsc.
    core = compiler.parent / 'core/bsc'
    if core.is_file():
        binaries[str(core)] = digest(core)
    for tool in (cc, cxx):
        path = Path(shutil.which(tool) or tool).resolve()
        binaries[str(path)] = digest(path)
    return {'bsc': str(compiler), 'bsc_version': version.stdout + version.stderr,
            'binaries': binaries, 'cxx': cxx, 'cxx_version': cxx_version.stdout,
            'cc': cc, 'cc_version': cc_version.stdout,
            'BLUESPECDIR': os.environ.get('BLUESPECDIR'),
            'platform': platform.system(), 'machine': platform.machine()}


@contextlib.contextmanager
def locked(path: Path):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def artifact_names():
    return ('node', 'node.so', 'model.json',
            'stackfix.dylib' if platform.system() == 'Darwin' else 'stackfix.so')


def valid_cache(directory: Path, key: str):
    try:
        record = json.loads((directory / 'cache.json').read_text())
        return record['key'] == key and all(
            digest(directory / name) == record['artifacts'][name] for name in artifact_names())
    except (OSError, ValueError, KeyError, TypeError):
        return False


def build_model(repo: Path, directory: Path, grid_n: int, opt_level: int, scalar_bits: int = 1, link_mode: str = 'ordinary', *, transport_mode: str = 'legacy', grid_x: int = 2, grid_y: int = 2):
    subprocess.run([sys.executable, str(repo / 'sim/dam/build/build_node.py'),
                    '--grid-n', str(grid_n), '--build-dir', str(directory),
                    '--opt-level', str(opt_level), '--scalar-bits', str(scalar_bits),
                    '--link-mode', link_mode, '--transport-mode', transport_mode,
                    '--grid-x', str(grid_x), '--grid-y', str(grid_y),
                    '--jobs', os.environ.get('DAM_BUILD_JOBS', str(os.cpu_count() or 1))], check=True)


def model_identity(repo: Path, grid_n: int, opt_level: int, scalar_bits: int = 1, link_mode: str = 'ordinary', *, transport_mode: str = 'legacy', grid_x: int = 2, grid_y: int = 2):
    return {'schema': 3, 'protocol': 4, 'scalar_bits': scalar_bits, 'link_mode': link_mode, 'build_jobs': os.environ.get('DAM_BUILD_JOBS', str(os.cpu_count() or 1)), 'grid_n': grid_n, 'opt_level': opt_level,
                'transport_mode': transport_mode, 'grid_x': grid_x, 'grid_y': grid_y,
                'tools': tool_identity(),
                'sources': {str(p.relative_to(repo)): digest(p) for p in source_files(repo)}}


def validate_model_metadata(metadata: dict, grid_n: int, opt_level: int, scalar_bits: int,
                            link_mode: str, transport_mode: str, grid_x: int, grid_y: int):
    """Reject a compiled descriptor that cannot describe the requested v4 worker."""
    hybrid = transport_mode == 'hybrid'
    width, height = 2*grid_n+1, 2*grid_n+2
    expected = {'grid_n': grid_n, 'protocol_version': 4, 'scalar_bits': scalar_bits,
                'opt_level': opt_level, 'link_mode': link_mode,
                'transport_mode': int(hybrid), 'grid_x': grid_x, 'grid_y': grid_y,
                'width': width, 'height': height,
                'lanes': (10 if hybrid else 4)*(width+height)}
    if any(type(metadata.get(name)) is not type(value) or metadata[name] != value
           for name, value in expected.items()):
        raise ValueError('built model metadata does not match requested hardware')
    fields = ('data_words', 'config_words', 'data_bits', 'control_bits',
              'data_vcs', 'data_depth', 'control_depth', 'skid_slots')
    if any(type(metadata.get(name)) is not int for name in fields):
        raise ValueError('built model descriptor is incomplete')
    data_words, config_words, data_bits, control_bits = (metadata[name] for name in fields[:4])
    data_vcs, data_depth, control_depth, skid_slots = (metadata[name] for name in fields[4:])
    config_bits = metadata.get('config_bits')
    if (type(config_bits) is not int or config_bits != MODEL_CONFIG_BITS or
            config_words != (config_bits+31)//32):
        raise ValueError('built model descriptor has an inconsistent config envelope')
    if not (1 <= data_words <= 4096 and 1 <= config_words <= 4096 and
            1 <= data_bits <= data_words*32 and 1 <= control_bits <= data_words*32 and
            metadata['lanes'] <= 1024):
        raise ValueError('built model descriptor has invalid widths or lane count')
    if hybrid:
        if not (2 <= data_vcs <= 32 and data_depth > 0 and
                control_depth >= 2 and skid_slots == data_vcs):
            raise ValueError('built model descriptor has invalid hybrid capacities')
    elif any((data_vcs, data_depth, control_depth, skid_slots)):
        raise ValueError('built model descriptor has invalid legacy capacities')
    maximum = max(data_bits, control_bits, data_vcs+3 if hybrid else 0)
    if data_words != (maximum+31)//32:
        raise ValueError('built model descriptor has a nonminimal data envelope')


def ensure_model(repo: Path, grid_n: int, opt_level: int = 2, scalar_bits: int = 1, link_mode: str = 'ordinary', *, force_rebuild: bool = False, transport_mode: str = 'legacy', grid_x: int = 2, grid_y: int = 2) -> Path:
    if type(grid_n) is not int or not 1 <= grid_n <= 31:
        raise ValueError('DAM GRID_N must be 1..31 and the full mesh must fit 64x64 coordinates')
    if type(scalar_bits) is not int or scalar_bits not in (1, 4) or type(opt_level) is not int or opt_level not in range(4) or link_mode not in ('ordinary', 'symbolic'):
        raise ValueError('invalid DAM scalar width, optimization level or link mode')
    if transport_mode not in ('legacy', 'hybrid'):
        raise ValueError('invalid DAM transport mode')
    if (type(grid_x) is not int or type(grid_y) is not int or grid_x < 1 or grid_y < 1 or
            grid_x*(2*grid_n+1) > 64 or grid_y*(2*grid_n+2) > 64):
        raise ValueError('DAM compiled topology exceeds six-bit global coordinates (64x64)')
    identity = model_identity(repo, grid_n, opt_level, scalar_bits, link_mode,
                              transport_mode=transport_mode, grid_x=grid_x, grid_y=grid_y)
    key = hashlib.sha256(json.dumps(identity, sort_keys=True).encode()).hexdigest()
    cache = repo / 'sim/dam/artifacts/node-cache'
    destination = cache / key
    with locked(cache / f'{key}.lock'):
        if not force_rebuild and valid_cache(destination, key):
            print(f'  [dam] reusing GRID_N={grid_n} model {key[:12]}', flush=True)
            return destination
        print(f'  [dam] building GRID_N={grid_n} model {key[:12]}', flush=True)
        cache.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix=f'.{key[:12]}-', dir=cache) as temporary:
            staging = Path(temporary)
            build_model(repo, staging, grid_n, opt_level, scalar_bits, link_mode,
                        transport_mode=transport_mode, grid_x=grid_x, grid_y=grid_y)
            if model_identity(repo, grid_n, opt_level, scalar_bits, link_mode,
                              transport_mode=transport_mode, grid_x=grid_x, grid_y=grid_y) != identity:
                raise RuntimeError('hardware sources or toolchain changed during build; rerun to build a consistent model')
            metadata = json.loads((staging / 'model.json').read_text())
            validate_model_metadata(metadata, grid_n, opt_level, scalar_bits, link_mode,
                                    transport_mode, grid_x, grid_y)
            artifacts = {name: digest(staging / name) for name in artifact_names()}
            if metadata.get('artifact_sha256') != {name: sha for name, sha in artifacts.items()
                                                   if name != 'model.json'}:
                raise ValueError('built model artifact hashes do not match manifest')
            record = {'key': key, 'identity': identity, 'artifacts': artifacts}
            (staging / 'cache.json').write_text(json.dumps(record, indent=2) + '\n')
            if destination.exists():
                shutil.rmtree(destination)  # Replace only this locked key after a successful validated build.
            staging.rename(destination)
    return destination


def ensure_driver(repo: Path) -> Path:
    simulator = repo / 'sim/dam'
    runtime = simulator / 'runtime'
    dependency = simulator / 'deps/dam'
    setup = simulator / 'setup_dam.py'
    # Verify the exact fork revision even when the dependency is already present.
    subprocess.run([sys.executable, str(setup)], cwd=simulator, check=True)
    paths = [runtime / 'Cargo.toml', runtime / 'Cargo.lock', setup,
             dependency / 'Cargo.toml']
    paths += sorted((runtime / 'src').rglob('*.rs'))
    paths += sorted((dependency / 'src').rglob('*.rs'))
    macros = dependency / 'dam-macros'
    paths.append(macros / 'Cargo.toml')
    paths += sorted((macros / 'src').rglob('*.rs'))
    toolchain = subprocess.run(['rustc', '-vV'], text=True, capture_output=True, check=True).stdout
    toolchain += subprocess.run(['cargo', '--version'], text=True, capture_output=True, check=True).stdout
    flags = {key: value for key, value in os.environ.items() if key in
             ('RUSTFLAGS', 'CARGO_ENCODED_RUSTFLAGS', 'CARGO_BUILD_TARGET')
             or key.startswith('CARGO_PROFILE_RELEASE_')}
    identity = ''.join(f'{p}:{digest(p)}\n' for p in paths) + toolchain + json.dumps(flags, sort_keys=True)
    key = hashlib.sha256(identity.encode()).hexdigest()
    executable = runtime / 'target/release/elasticy-dam'
    marker = simulator / 'artifacts/driver.json'
    with locked(marker.with_suffix('.lock')):
        try:
            record = json.loads(marker.read_text())
            if record == {'key': key, 'sha256': digest(executable)}:
                return executable
        except (OSError, ValueError):
            pass
        subprocess.run(['cargo', 'build', '--release', '--locked'], cwd=runtime, check=True)
        marker.write_text(json.dumps({'key': key, 'sha256': digest(executable)}) + '\n')
    return executable


def run_process(command, cwd: Path, log_path: Path, timeout_secs: float):
    """A timeout terminates the whole driver/worker process group."""
    with log_path.open('w') as log:
        proc = subprocess.Popen(command, cwd=cwd, stdout=log, stderr=subprocess.STDOUT,
                                start_new_session=True)
        try:
            return proc.wait(timeout=timeout_secs)
        except BaseException:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(proc.pid, signal.SIGTERM)
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pass
            raise
        finally:
            # The driver can exit on SIGTERM while a worker ignores it. Always
            # clean the isolated group, including after a premature driver exit.
            with contextlib.suppress(ProcessLookupError):
                os.killpg(proc.pid, signal.SIGKILL)
            proc.wait()


def merge_logs(run_dir: Path, output: Path, count: int):
    errors = []
    def copy_checked(source, target):
        for line in source:
            target.write(line)
            if re.search(r'\bFAIL\b|\b[Ff]atal\b|^ERROR:|(?:chiplet|node) transport:', line):
                errors.append(line.strip())
    with output.open('w') as combined:
        for index in range(count):
            path = run_dir / f'chip_{index}.log'
            combined.write(f'===== DAM chiplet {index} =====\n')
            if not path.is_file():
                errors.append(f'missing chiplet log {index}')
                continue
            with path.open(errors='replace') as source:
                copy_checked(source, combined)
        for name in ('driver.log', 'completion.log'):
            path = run_dir / name
            if path.is_file():
                with path.open(errors='replace') as source:
                    copy_checked(source, combined)
        for error in errors:
            combined.write(f'ERROR: {error}\n')
    return errors


def run_config(config_path: Path, *, timeout_secs: float = 600,
               log_path: Path | None = None, elasticy_root: Path | None = None,
               force_rebuild: bool = False):
    """Run a standalone config; relative paths are based on its containing folder.

    Omit model to build/cache GRID_N automatically. Returns (success, merged_log).
    Workload preparation and numerical output analysis belong to the caller.
    """
    if not math.isfinite(timeout_secs) or timeout_secs <= 0:
        raise ValueError('DAM wall-clock limit must be positive')
    root = elasticy_root or Path(__file__).resolve().parents[2]
    config_path = config_path.resolve()
    config = json.loads(config_path.read_text())
    n, nx, ny = (config[key] for key in ('grid_n', 'grid_x', 'grid_y'))
    if any(type(v) is not int or v <= 0 for v in (n, nx, ny)):
        raise ValueError('DAM grid dimensions must be positive integers')
    if nx * (2*n+1) > 64 or ny * (2*n+2) > 64:
        raise ValueError('DAM mesh exceeds six-bit global coordinates (64x64)')
    if type(config.get('max_cycles', 1000000)) is not int or config.get('max_cycles', 1000000) <= 0:
        raise ValueError('DAM cycle limit must be positive')
    for key in ('instructions', 'data_dir', 'run_dir', 'model'):
        if key in config:
            path = Path(config[key]).expanduser()
            config[key] = str((config_path.parent / path).resolve())
    if force_rebuild and 'model' in config:
        raise ValueError('force_rebuild requires an automatically built model')
    if 'model' not in config:
        config['model'] = str(ensure_model(root, n, config.get('opt_level', 2), config.get('scalar_bits', 1), config.get('link_mode', 'ordinary'), force_rebuild=force_rebuild, transport_mode=config.get('transport_mode', 'legacy'), grid_x=nx, grid_y=ny) / 'node')
    model_dir = Path(config['model']).parent
    driver = ensure_driver(root)
    run_dir = Path(config['run_dir'])
    run_dir.mkdir(parents=True, exist_ok=True)
    output = log_path.resolve() if log_path else run_dir / 'simulation.log'
    output.parent.mkdir(parents=True, exist_ok=True)
    resolved_config = run_dir / 'runtime-config.json'
    resolved_config.write_text(json.dumps(config, indent=2) + '\n')
    print(f'  [dam] {nx}x{ny} GRID_N={n}; artifacts {run_dir}', flush=True)
    error = None
    try:
        rc = run_process([str(driver), 'fabric', str(resolved_config)], Path(config['data_dir']),
                         run_dir / 'driver.log', timeout_secs)
        if rc:
            error = f'DAM driver exited {rc}'
    except subprocess.TimeoutExpired:
        error = f'DAM simulation exceeded {timeout_secs:g} seconds; workers terminated'
    errors = merge_logs(run_dir, output, nx*ny)
    try:
        report = json.loads((run_dir / 'report.json').read_text())
        if report['grid'] != [nx, ny] or report['grid_n'] != n:
            raise ValueError('DAM report hardware mismatch')
        if report['observed_quiet_cycles'] < config.get('quiet_cycles', 20) or report['global_done_cycle'] >= report['simulated_cycles']:
            raise ValueError('DAM report lacks stable completion')
        completion = (run_dir / 'completion.log').read_text()
        markers = re.findall(r'^CHIPLET_EXECUTION_CYCLES=(\d+)\s*$', completion, re.MULTILINE)
        if markers != [str(report['execution_cycles'])] or completion.splitlines().count('Chiplet test complete') != 1:
            raise ValueError('DAM completion marker is missing or inconsistent with report')
        if (model_dir / 'cache.json').exists():
            intact = valid_cache(model_dir, model_dir.name)
        else:
            artifacts = json.loads((model_dir / 'model.json').read_text())['artifact_sha256']
            intact = bool(artifacts) and all(digest(model_dir / name) == sha for name, sha in artifacts.items())
        if not intact:
            raise ValueError('DAM model artifacts changed during execution')
    except (OSError, ValueError, KeyError, TypeError) as exc:
        error = error or str(exc)
    if error or errors:
        with output.open('a') as log:
            log.write(f'ERROR: {error or errors[0]}\n')
        print(f'  [dam] failed: {error or errors[0]}', file=sys.stderr)
        return False, output
    print(f"  [dam] execution cycles: {report['execution_cycles']}; log {output}", flush=True)
    return True, output
