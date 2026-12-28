"""Standalone cached Bluesim models and DAM execution for Elasticy."""
from __future__ import annotations

import concurrent.futures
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


# `designs/` sits at the repository root, beside hwsim, which reads the same
# files. It belongs to the checkout rather than to the `repo` argument callers
# pass for hardware-source hashing, so it is resolved from this file.
DESIGNS_DIR = Path(__file__).resolve().parents[3] / 'designs'


def design_modules():
    if str(DESIGNS_DIR) not in sys.path:
        sys.path.insert(0, str(DESIGNS_DIR))
    import resolve as resolve_lib
    return resolve_lib


def resolve_design(config: dict):
    """The design this configuration runs on, and the file it lives in.

    Default is non-chiplet: a mesh of nodes composing one chip. `"chiplet": true`
    selects the historical layout where every node is a separate chip with its
    own IO ring. An explicit `"design"` (name or path) overrides both.
    """
    design, path = design_modules().resolve(
        grid_n=config['grid_n'], grid_x=config['grid_x'], grid_y=config['grid_y'],
        chiplet=bool(config.get('chiplet')), name=config.get('design'),
        hierarchical=bool(config['hierarchical']) if 'hierarchical' in config else None)
    if 'hierarchical' not in config:
        config['hierarchical'] = design.is_hierarchical()
    if design.mode == 'chiplet' and not config.get('hierarchical'):
        raise ValueError('chiplet designs require hierarchical routing with a COMM node; '
                         'use non-chiplet (monolithic) mode for fabrics without COMM')
    if design.is_hierarchical() != bool(config.get('hierarchical')):
        raise ValueError('hierarchical configuration must match the selected design')
    if config.get('hierarchical') and config.get('transport_mode') != 'hybrid':
        raise ValueError('hierarchical routing requires hybrid transport')
    return design, path


def source_files(repo: Path, design_build: bool = False):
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
    if design_build:
        # The layout emitter and loader generate BSV, so a change to them
        # changes the hardware even when no .bsv file moved. They have no
        # effect on a GRID_N build and do not enter its source identity.
        files.extend(DESIGNS_DIR.glob('*.py'))
    return sorted(set(files))


def source_key(path: Path, repo: Path) -> str:
    """Stable identity name; designs/ lives outside the elasticy root."""
    try:
        return str(path.relative_to(repo))
    except ValueError:
        return f'designs/{path.name}'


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


def class_build_workers() -> int:
    """Node classes built at once. Since the phase7_store split one class
    peaks near 3 GB, so a whole one-chip design (6 classes) fits in one wave;
    DAM_BUILD_CLASS_WORKERS lowers it on smaller machines."""
    workers = int(os.environ.get('DAM_BUILD_CLASS_WORKERS', '6'))
    if workers < 1:
        raise ValueError('DAM_BUILD_CLASS_WORKERS must be at least 1')
    return workers


def build_model(repo: Path, directory: Path, grid_n: int, opt_level: int, scalar_bits: int = 1, link_mode: str = 'ordinary',
                design_path: Path | None = None, node_class: str | None = None, *,
                transport_mode: str = 'legacy', grid_x: int = 2, grid_y: int = 2,
                cache_memory: bool = False, l2_node: bool = False, l2_bypass: bool = False,
                upper_node: bool = False, boundary_pipeline_latency: int = 1):
    shape = (['--design', str(design_path), '--l2-node', *(['--l2-bypass'] if l2_bypass else [])] if l2_node
             else ['--design', str(design_path), '--composed-service', 'upper'] if upper_node
             else ['--design', str(design_path), '--node-class', node_class] if design_path
             else ['--grid-n', str(grid_n)])
    subprocess.run([sys.executable, str(repo / 'sim/dam/build/build_node.py'),
                    *shape, '--build-dir', str(directory),
                    '--opt-level', str(opt_level), '--scalar-bits', str(scalar_bits),
                    '--link-mode', link_mode, '--transport-mode', transport_mode,
                    '--grid-x', str(grid_x), '--grid-y', str(grid_y),
                    *(['--boundary-pipeline-latency', str(boundary_pipeline_latency)]
                      if boundary_pipeline_latency > 1 else []),
                    *(['--cache-memory'] if cache_memory else []),
                    '--jobs', os.environ.get('DAM_BUILD_JOBS', str(os.cpu_count() or 1))], check=True)


def use_psg_tiles(transport_mode: str, *, cache_memory: bool = False,
                  l2_node: bool = False, composed_service: bool = False,
                  hierarchical: bool = False, io_pmu: bool = False) -> bool:
    """Default to synthesized router+PSG tile boundaries on hierarchical hybrid IO-PMU builds."""
    raw = os.environ.get('DAM_PSG_TILES')
    if raw is not None:
        if raw not in ('0', '1'):
            raise ValueError('DAM_PSG_TILES must be 0 or 1')
        return raw == '1'
    return (transport_mode == 'hybrid' and not cache_memory and not l2_node
            and not composed_service and hierarchical and io_pmu)


def model_identity(repo: Path, grid_n: int, opt_level: int, scalar_bits: int = 1, link_mode: str = 'ordinary',
                   node_class: str | None = None, *, design_path: Path | None = None,
                   transport_mode: str = 'legacy', grid_x: int = 2, grid_y: int = 2,
                   cache_memory: bool = False, l2_node: bool = False, l2_bypass: bool = False,
                   upper_node: bool = False, boundary_pipeline_latency: int = 1):
    # The L2 and upper COMM nodes have no node class, so the paired loader cannot be used.
    design = (design_modules().Design.load(design_path) if (l2_node or upper_node)
              else load_build_design(design_path, node_class)[0])
    if design is not None:
        grid_x, grid_y = design.grid_x, design.grid_y
    identity = {'schema': 7, 'protocol': 9, 'scalar_bits': scalar_bits, 'link_mode': link_mode, 'build_jobs': os.environ.get('DAM_BUILD_JOBS', str(os.cpu_count() or 1)), 'grid_n': grid_n, 'opt_level': opt_level,
                'transport_mode': transport_mode, 'grid_x': grid_x, 'grid_y': grid_y,
                'tools': tool_identity(),
                'sources': {source_key(p, repo): digest(p) for p in source_files(repo, node_class is not None)}}
    if os.environ.get('DAM_IO_RAMULATOR') == '1':
        import importlib.util
        source=Path(__file__).resolve().parents[1]/'ramulator_io/contract.py'
        spec=importlib.util.spec_from_file_location('io_hbm_contract',source)
        contract=importlib.util.module_from_spec(spec);spec.loader.exec_module(contract)
        identity['io_ramulator']={'sources':contract.fingerprint(source.parents[2]),
            'fabric_period_fs':int(os.environ.get('RAMULATOR_FABRIC_PERIOD_FS','1000000'))}
    # Only present when set, so that adding the cache backend does not change
    # the identity of every PMU model ever cached. Cache limits and DLSM
    # variants are run-time settings (DAM_RUNTIME_KNOBS), not identity.
    if cache_memory:
        identity['cache_memory'] = True
    if use_psg_tiles(transport_mode, cache_memory=cache_memory, l2_node=l2_node,
                     composed_service=upper_node,
                     hierarchical=bool(design is not None and design.is_hierarchical()),
                     io_pmu=bool(design is not None and design.uses_io_pmu())):
        identity['psg_tile_boundaries'] = True
    streaming_setup = os.environ.get('DAM_HYBRID_STREAMING_SETUP', '0')
    if streaming_setup not in ('0', '1'):
        raise ValueError('DAM_HYBRID_STREAMING_SETUP must be 0 or 1')
    if streaming_setup == '1':
        if (transport_mode != 'hybrid' or design is None or
                not (design.generator or {}).get('hierarchical') or l2_node):
            raise ValueError('Streaming setup requires hierarchical hybrid transport')
        identity['streaming_setup'] = True
    pipeline_alus = os.environ.get('DAM_PIPELINE_ALUS', '0')
    if pipeline_alus not in ('0', '1'):
        raise ValueError('DAM_PIPELINE_ALUS must be 0 or 1')
    if pipeline_alus == '1':
        identity['pipeline_alus'] = True

    # Same reason as in build_node.py: only present when set, so enabling the
    # trace does not rehash every model ever cached.
    if os.environ.get('CACHE_PMU_TRACE'):
        identity['cache_pmu_trace'] = True
    if os.environ.get('CACHE_CFG'):
        identity['cache_cfg'] = os.environ['CACHE_CFG']
    if 'DAM_LOCAL_MEMORY_READ_TILES' in os.environ:
        rate = int(os.environ['DAM_LOCAL_MEMORY_READ_TILES'])
        if not 1 <= rate <= 64:
            raise ValueError('DAM_LOCAL_MEMORY_READ_TILES must be between 1 and 64')
        identity['local_memory_read_tiles_per_cycle'] = rate
    # An L2 model and a fabric model must not hash alike, or the cache hands
    # one out for the other; nor may the banked and bypass L2 models.
    if l2_node:
        identity['l2_node'] = True
    if l2_bypass:
        identity['l2_bypass'] = True
    if upper_node:
        identity['upper_node'] = True
        identity['design_fingerprint'] = design.fingerprint()
        identity['design_mode'] = design.mode
    if boundary_pipeline_latency > 1:
        identity['boundary_pipeline_latency'] = boundary_pipeline_latency
    if node_class is not None:
        identity['node_class'] = node_class
        # Global source capacity and compiled topology depend on the design,
        # even when two designs contain the same local class.
        identity['design_fingerprint'] = design.fingerprint()
        identity['design_mode'] = design.mode
    return identity


def load_build_design(design_path, node_class):
    if (design_path is None) != (node_class is None):
        raise ValueError('design_path and node_class must be supplied together')
    if design_path is None:
        return None, None
    design = design_modules().Design.load(design_path)
    classes = design.node_classes()
    if node_class not in classes:
        raise ValueError(f'design has no node class {node_class!r}')
    return design, classes[node_class][0]


def spill_size(design, node, transport_mode):
    """A node's PMU spill slice; only one chip's nodes have one, under either
    transport. The spill planes follow whichever transport planes the node has."""
    if design is None:
        return (0, 0)
    return design.spill_size(node)


def spill_placement(design, node, transport_mode):
    """The run-config fields the driver hands a node at set_location."""
    if spill_size(design, node, transport_mode) == (0, 0):
        return {'spill_origin': [0, 0], 'spill_peers': 0}
    return {'spill_origin': list(design.spill_origin(node)), 'spill_peers': design.spill_peers(node)}


def design_links(design, transport_mode):
    """Expand physical data links using each endpoint's own plane stride.

    The design numbers spill lanes after two legacy planes; hybrid has five,
    so its spill lanes shift by three planes."""
    strides = [2*(node.width+node.height) for node in design.nodes()]
    links = [list(link) for link in design.links()]
    # Existing designs describe the six historical spill planes. Append the
    # independent accumulation-completion plane with the same peer topology
    # as req_data; it carries only PMUAccumCompletionBits.
    spill_strides = [2*sum(spill_size(design, node, transport_mode)) for node in design.nodes()]
    ack_links = []
    for src, sl, dst, dl in links:
        step = spill_strides[src]
        if step and 2*strides[src]+5*step <= sl < 2*strides[src]+6*step:
            ack_links.append([src, sl+step, dst, dl+spill_strides[dst]])
    links += ack_links
    if transport_mode == 'legacy':
        return links
    physical = [link for link in links if link[1] < strides[link[0]]]
    spill = [[src, sl+3*strides[src], dst, dl+3*strides[dst]]
             for src, sl, dst, dl in links if sl >= 2*strides[src]]
    return [[src, sl+plane*strides[src], dst, dl+plane*strides[dst]]
            for src, sl, dst, dl in physical for plane in range(5)] + spill


def validate_io_memory_metadata(metadata):
    """Also applied to explicitly supplied models, before launching a worker."""
    requested_ramulator = os.environ.get('DAM_IO_RAMULATOR') == '1'
    compiled_ramulator = metadata.get('io_ramulator')
    if requested_ramulator != bool(compiled_ramulator):
        raise ValueError('Model IO memory backend differs from requested backend')
    if requested_ramulator:
        memory_root = Path(__file__).resolve().parents[2] / 'sim/ramulator_io'
        pinned = (memory_root / 'UPSTREAM_REVISION').read_text().strip()
        expected = {'revision': pinned,
                    'fabric_period_fs': int(os.environ.get('RAMULATOR_FABRIC_PERIOD_FS', '1000000')),
                    'bridge_sha256': digest(memory_root / 'ramulator_io.cpp')}
        if compiled_ramulator != expected:
            raise ValueError('Model IO Ramulator build parameters differ from requested backend')


def validate_model_metadata(metadata: dict, grid_n: int, opt_level: int, scalar_bits: int,
                            link_mode: str, transport_mode: str, grid_x: int, grid_y: int,
                            *, design=None, node=None, cache_memory: bool = False,
                            upper_node: bool = False):
    """Reject a compiled descriptor that cannot describe the requested v8 worker."""
    if not isinstance(metadata, dict):
        raise ValueError('built model descriptor must be an object')
    validate_io_memory_metadata(metadata)
    streaming_setup = os.environ.get('DAM_HYBRID_STREAMING_SETUP', '0')
    if streaming_setup not in ('0', '1'):
        raise ValueError('DAM_HYBRID_STREAMING_SETUP must be 0 or 1')
    if bool(metadata.get('streaming_setup', False)) != (streaming_setup == '1'):
        raise ValueError('Model streaming setup mode differs from requested transport')
    pipeline_alus = os.environ.get('DAM_PIPELINE_ALUS', '0')
    if pipeline_alus not in ('0', '1'):
        raise ValueError('DAM_PIPELINE_ALUS must be 0 or 1')
    if bool(metadata.get('pipeline_alus', False)) != (pipeline_alus == '1'):
        raise ValueError('Model pipeline_alus mode differs from requested configuration')
    hybrid = transport_mode == 'hybrid'
    # The L2 node declares a nominal 1x1 with no spill slice: it has no tiles,
    # so nothing derives its geometry, and the grid_n formula would describe a
    # fabric node.
    l2_node = cache_memory and design is not None and node is None and not upper_node
    if l2_node or upper_node:
        width, height = 1, 1
        spill_width, spill_height = 0, 0
    else:
        width, height = (node.width, node.height) if node else (2*grid_n+1, 2*grid_n+2)
        spill_width, spill_height = spill_size(design, node, transport_mode)
    expected = {'protocol_version': 9, 'scalar_bits': scalar_bits,
                'opt_level': opt_level, 'link_mode': link_mode,
                'transport_mode': int(hybrid), 'grid_x': grid_x, 'grid_y': grid_y,
                'width': width, 'height': height,
                'spill_width': spill_width, 'spill_height': spill_height,
                'lanes': 25 if upper_node else (10 if hybrid else 4)*(width+height) + 14*(spill_width+spill_height)}
    if cache_memory and design is not None and not upper_node:
        if l2_node:
            expected['lanes'] = design.l2_node_lanes()
        else:
            expected['lanes'] += design.cache_lanes_per_node()
    if design is not None and not l2_node and not upper_node and design.is_gateway_node(node):
        expected['lanes'] += 5
    if design is not None and not l2_node and not upper_node and design.uses_external_offchip_pool(node):
        credit_clients = (len(node.units('IO')) + len(node.units('PMU')) +
                          len(node.units('MMU')) + (1 if cache_memory else 0))
        if credit_clients > 8:
            expected['lanes'] += 1
            expected['credit_lane'] = expected['lanes'] - 1
            expected['credit_clients'] = credit_clients
    if design is not None:
        expected.update(node_class=('l2' if l2_node else 'upper' if upper_node else node.class_key()),
                        design_fingerprint=design.fingerprint(),
                        design_mode=design.mode)
    else:
        expected['grid_n'] = grid_n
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
            1 <= width <= 64 and 1 <= height <= 64 and metadata['lanes'] <= 1024):
        raise ValueError('built model descriptor has invalid widths or lane count')
    if hybrid:
        if not (2 <= data_vcs <= 32 and data_depth > 0 and
                control_depth >= 2 and skid_slots >= data_vcs and skid_slots % data_vcs == 0):
            raise ValueError('built model descriptor has invalid hybrid capacities')
    elif any((data_vcs, data_depth, control_depth, skid_slots)):
        raise ValueError('built model descriptor has invalid legacy capacities')
    maximum = max(data_bits, control_bits, data_vcs+3 if hybrid else 0)
    # v7+ envelopes use a fixed shared WireBits across grid sizes, spill lanes,
    # and wide-credit lanes, so reject only envelopes that would truncate payloads.
    if data_words < (maximum+31)//32:
        raise ValueError('built model descriptor data envelope truncates transport payloads')


def load_prebuilt_design_models(manifest_path: Path, design, grid_n: int,
                               opt_level: int, scalar_bits: int, link_mode: str,
                               transport_mode: str) -> dict[str, Path]:
    """Validate explicitly supplied regular-PMU models without entering the cache.

    The manifest is an explicit artifact selection, not a claim that these
    binaries were built by the current compiler. Each model retains its own
    compiler provenance, and normal post-run artifact checks still apply.
    """
    manifest_path = manifest_path.resolve()
    manifest = json.loads(manifest_path.read_text())
    classes = design.node_classes()
    if (manifest.get('design_fingerprint') != design.fingerprint() or
            not isinstance(manifest.get('models'), dict) or
            set(manifest['models']) != set(classes)):
        raise ValueError('prebuilt model manifest does not match all design classes')
    models = {}
    for key, value in manifest['models'].items():
        if not isinstance(value, str):
            raise ValueError('prebuilt model directory must be a path string')
        directory = (manifest_path.parent / value).resolve()
        metadata = json.loads((directory / 'model.json').read_text())
        if metadata.get('cache_memory') is not False:
            raise ValueError('prebuilt design model must use the regular PMU')
        if os.environ.get('DAM_PSG_TILES') == '1' and metadata.get('psg_tile_boundaries') is not True:
            raise ValueError('prebuilt model lacks requested router-plus-PSG tile boundaries')
        expected_rate = int(os.environ.get('DAM_LOCAL_MEMORY_READ_TILES', '2'))
        if metadata.get('local_memory_read_tiles_per_cycle') != expected_rate:
            raise ValueError('prebuilt model local memory read rate differs')
        validate_model_metadata(metadata, grid_n, opt_level, scalar_bits,
                                link_mode, transport_mode, design.grid_x,
                                design.grid_y, design=design, node=classes[key][0])
        expected_names = set(artifact_names()) - {'model.json'}
        hashes = metadata.get('artifact_sha256', {})
        if (set(hashes) != expected_names or
                any(digest(directory / name) != hashes[name] for name in expected_names)):
            raise ValueError('prebuilt model artifact integrity check failed')
        if (directory / 'cache.json').exists() and not valid_cache(directory, directory.name):
            raise ValueError('prebuilt cached model integrity check failed')
        models[key] = directory
    return models


def ensure_model(repo: Path, grid_n: int, opt_level: int = 2, scalar_bits: int = 1, link_mode: str = 'ordinary', *, force_rebuild: bool = False, transport_mode: str = 'legacy', grid_x: int = 2, grid_y: int = 2,
                 design_path: Path | None = None, node_class: str | None = None,
                 cache_memory: bool = False, l2_node: bool = False, l2_bypass: bool = False,
                 upper_node: bool = False, boundary_pipeline_latency: int = 1) -> Path:
    # The L2 and upper COMM nodes have no node class, so they cannot go through the paired loader.
    design, node = ((design_modules().Design.load(design_path), None) if (l2_node or upper_node)
                    else load_build_design(design_path, node_class))
    if design is None and (type(grid_n) is not int or not 1 <= grid_n <= 31):
        raise ValueError('DAM GRID_N must be 1..31 and the full mesh must fit 128x128 coordinates')
    if type(scalar_bits) is not int or scalar_bits not in (1, 4) or type(opt_level) is not int or opt_level not in range(4) or link_mode not in ('ordinary', 'symbolic'):
        raise ValueError('invalid DAM scalar width, optimization level or link mode')
    if transport_mode not in ('legacy', 'hybrid'):
        raise ValueError('invalid DAM transport mode')
    if design is not None:
        grid_x, grid_y = design.grid_x, design.grid_y
        # The L2 node's geometry is nominal 1x1 and its lane budget is spent on
        # seams, not edges, so the edge-derived bound does not apply to it.
        spill = (0, 0) if (l2_node or upper_node) else spill_size(design, node, transport_mode)
        if not l2_node and not upper_node and (10 if transport_mode == 'hybrid' else 4)*(node.width+node.height) + 14*sum(spill) > 1024:
            raise ValueError('DAM node exceeds 1024 boundary lanes')
    elif (type(grid_x) is not int or type(grid_y) is not int or grid_x < 1 or grid_y < 1 or
            grid_x*(2*grid_n+1) > 128 or grid_y*(2*grid_n+2) > 128):
        raise ValueError('DAM compiled topology exceeds seven-bit global coordinates (128x128)')
    identity = model_identity(repo, grid_n, opt_level, scalar_bits, link_mode,
                              design_path=design_path, node_class=node_class,
                              transport_mode=transport_mode, grid_x=grid_x, grid_y=grid_y,
                              cache_memory=cache_memory, l2_node=l2_node, l2_bypass=l2_bypass,
                              upper_node=upper_node, boundary_pipeline_latency=boundary_pipeline_latency)
    key = hashlib.sha256(json.dumps(identity, sort_keys=True).encode()).hexdigest()
    cache = repo / 'sim/dam/artifacts/node-cache'
    destination = cache / key
    label = (('the shared L2 bypass node' if l2_bypass else 'the shared L2 node') if l2_node
             else 'the upper COMM node' if upper_node
             else f'node class {node_class}' if node_class
             else f'GRID_N={grid_n}')
    with locked(cache / f'{key}.lock'):
        if not force_rebuild and valid_cache(destination, key):
            print(f'  [dam] reusing {label} model {key[:12]}', flush=True)
            return destination
        print(f'  [dam] building {label} model {key[:12]}', flush=True)
        cache.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix=f'.{key[:12]}-', dir=cache) as temporary:
            staging = Path(temporary)
            build_model(repo, staging, grid_n, opt_level, scalar_bits, link_mode,
                        design_path=design_path, node_class=node_class,
                        transport_mode=transport_mode, grid_x=grid_x, grid_y=grid_y,
                        cache_memory=cache_memory, l2_node=l2_node, l2_bypass=l2_bypass,
                        upper_node=upper_node, boundary_pipeline_latency=boundary_pipeline_latency)
            if model_identity(repo, grid_n, opt_level, scalar_bits, link_mode,
                              design_path=design_path, node_class=node_class,
                              transport_mode=transport_mode, grid_x=grid_x, grid_y=grid_y,
                              cache_memory=cache_memory, l2_node=l2_node, l2_bypass=l2_bypass,
                              upper_node=upper_node, boundary_pipeline_latency=boundary_pipeline_latency) != identity:
                raise RuntimeError('hardware sources or toolchain changed during build; rerun to build a consistent model')
            metadata = json.loads((staging / 'model.json').read_text())
            validate_model_metadata(metadata, grid_n, opt_level, scalar_bits, link_mode,
                                    transport_mode, grid_x, grid_y, design=design, node=node,
                                    cache_memory=cache_memory, upper_node=upper_node)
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
    target_dir = Path(os.environ['CARGO_TARGET_DIR']).resolve() if os.environ.get('CARGO_TARGET_DIR') else runtime / 'target'
    executable = target_dir / 'release/elasticy-dam'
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
            # Best-effort: once the driver has been waited on, a group we can no
            # longer signal (gone, or its pgid recycled to another owner) must
            # not turn a finished run into a reported failure.
            with contextlib.suppress(ProcessLookupError, PermissionError):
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


def _export_design_ramulator_config(offchip: dict, run_dir: Path, root: Path,
                                    design_source: Path | None = None) -> Path:
    """Resolve or generate a Ramulator JSON config from design.offchip_memory."""
    if 'config' in offchip:
        p = Path(offchip['config']).expanduser()
        if not p.is_absolute() and design_source is not None:
            p = (design_source.parent / p).resolve()
        return p
    run_dir.mkdir(parents=True, exist_ok=True)
    out = run_dir / 'ramulator-memory.json'
    cmd = [sys.executable, str(root / 'sim/ramulator_io/memory_config.py'),
           '--preset', offchip.get('preset', 'hbm3'), '--out', str(out)]
    for key, flag in (('channels', '--channels'), ('org', '--org'), ('rate', '--rate'),
                      ('refresh', '--refresh'), ('address_order', '--address-order')):
        if key in offchip:
            cmd += [flag, str(offchip[key])]
    env = dict(os.environ)
    if 'RAMULATOR_ROOT' in env:
        py = str(Path(env['RAMULATOR_ROOT']).resolve() / 'python')
        env['PYTHONPATH'] = py + (os.pathsep + env['PYTHONPATH'] if env.get('PYTHONPATH') else '')
    subprocess.run(cmd, env=env, check=True)
    return out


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
    if type(config.get('max_cycles', 1000000)) is not int or config.get('max_cycles', 1000000) <= 0:
        raise ValueError('DAM cycle limit must be positive')
    for key in ('instructions', 'data_dir', 'run_dir', 'model'):
        if key in config:
            path = Path(config[key]).expanduser()
            config[key] = str((config_path.parent / path).resolve())
    if force_rebuild and 'model' in config:
        raise ValueError('force_rebuild requires an automatically built model')
    saved_env: dict[str, str | None] = {}
    def _set_env(name: str, value: str) -> None:
        if name not in saved_env:
            saved_env[name] = os.environ.get(name)
        os.environ[name] = value
    try:
        design_preview = None
        if 'model' not in config:
            design_preview, _ = resolve_design(config)
            offchip = design_preview.offchip_memory or {}
            if offchip.get('backend') == 'ramulator':
                if os.environ.get('DAM_IO_RAMULATOR') != '1':
                    _set_env('DAM_IO_RAMULATOR', '1')
                if 'RAMULATOR_FABRIC_PERIOD_FS' not in os.environ:
                    _set_env('RAMULATOR_FABRIC_PERIOD_FS', str(design_preview.fabric_period_fs()))
                if 'local_memory_read_tiles' in offchip and 'DAM_LOCAL_MEMORY_READ_TILES' not in os.environ:
                    _set_env('DAM_LOCAL_MEMORY_READ_TILES', str(offchip['local_memory_read_tiles']))
                if 'ELASTICY_RAMULATOR_CONFIG' not in os.environ:
                    exported = _export_design_ramulator_config(
                        offchip, Path(config['run_dir']), root, design_preview.source)
                    _set_env('ELASTICY_RAMULATOR_CONFIG', str(exported))
            elif os.environ.get('DAM_IO_RAMULATOR') == '1' and 'RAMULATOR_FABRIC_PERIOD_FS' not in os.environ:
                _set_env('RAMULATOR_FABRIC_PERIOD_FS', str(design_preview.fabric_period_fs()))
        if os.environ.get('DAM_IO_RAMULATOR') == '1':
            import importlib.util
            source=root/'sim/ramulator_io/contract.py'
            spec=importlib.util.spec_from_file_location('io_hbm_contract',source)
            contract=importlib.util.module_from_spec(spec);spec.loader.exec_module(contract)
            gate=os.environ.get('ELASTICY_RAMULATOR_GATE')
            if not gate:raise ValueError('Pass IO Ramulator multi-reader tests and set ELASTICY_RAMULATOR_GATE before running a layer')
            for name in ('ELASTICY_RAMULATOR_CONFIG','ELASTICY_IO_LAYOUT','RAMULATOR_ROOT'):
                if name not in os.environ:raise ValueError(f'{name} is required for IO Ramulator')
            contract.require_pass(gate,root,os.environ['ELASTICY_RAMULATOR_CONFIG'],
                                  int(os.environ.get('RAMULATOR_FABRIC_PERIOD_FS','1000000')), os.environ['RAMULATOR_ROOT'],
                                  frontend_tiles=min(2,int(os.environ.get('DAM_LOCAL_MEMORY_READ_TILES','2'))))
        return _run_config_body(config, config_path, root, n, nx, ny,
                                timeout_secs=timeout_secs, log_path=log_path,
                                force_rebuild=force_rebuild)
    finally:
        for name, old in saved_env.items():
            if old is None:
                os.environ.pop(name, None)
            else:
                os.environ[name] = old


def _run_config_body(config: dict, config_path: Path, root: Path, n: int, nx: int, ny: int, *,
                     timeout_secs: float, log_path: Path | None, force_rebuild: bool):
    if 'model' in config:
        if config.get('hierarchical') or config.get('chiplet'):
            raise ValueError('chiplet/hierarchical models require the explicit design/node plan')
        # A precompiled single model can only describe a fabric of identical
        # nodes; that is the GRID_N layout, which is the chiplet design.
        design, design_path = None, None
        if config.get('design') or not config.get('chiplet'):
            raise ValueError('an explicit model only applies to a uniform chiplet fabric; '
                             'set "chiplet": true and drop "design", or omit "model"')
        if nx * (2*n+1) > 128 or ny * (2*n+2) > 128:
            raise ValueError('DAM mesh exceeds seven-bit global coordinates (128x128)')
        model_dirs = [Path(config['model']).parent]
    else:
        design, design_path = resolve_design(config)
        if (design.grid_x, design.grid_y) != (nx, ny):
            raise ValueError(f'design {design.name} is cut into {design.grid_x}x{design.grid_y} '
                             f'nodes but the configuration asks for {nx}x{ny}')
        transport = config.get('transport_mode', 'legacy')
        if design.inter_chiplet:
            for src_key, dst_key in (('credits', 'credits'), ('period', 'period'),
                                     ('bypass', 'bypass'), ('latency_cycles', 'fifo_latency_cycles')):
                if src_key in design.inter_chiplet and dst_key not in config:
                    config[dst_key] = design.inter_chiplet[src_key]
        boundary_latency = int(config.get('fifo_latency_cycles', 1)) if transport == 'hybrid' else 1
        # DAM_MEMORY_SYSTEM=cache selects the cache backend without a config
        # edit, like the other memory-experiment knobs.
        if os.environ.get('DAM_MEMORY_SYSTEM') not in (None, '', 'dlsm', 'cache'):
            raise ValueError(f"unknown DAM_MEMORY_SYSTEM {os.environ['DAM_MEMORY_SYSTEM']!r}")
        config['cache_memory'] = bool(config['cache_memory']) if 'cache_memory' in config else os.environ.get('DAM_MEMORY_SYSTEM') == 'cache'
        # Node models are independent of one another, so build them
        # concurrently. Bounded because each build already runs its own
        # parallel C++ link (--jobs); the per-build job count is part of the
        # model identity, so it is not reduced to compensate.
        prebuilt_path = config.get('prebuilt_models') or os.environ.get('DAM_PREBUILT_MODELS')
        prebuilt = None
        if prebuilt_path:
            if force_rebuild or config['cache_memory']:
                raise ValueError('prebuilt design models require regular PMU and no force_rebuild')
            selected = Path(prebuilt_path).expanduser()
            if not selected.is_absolute():
                selected = config_path.parent / selected
            prebuilt = load_prebuilt_design_models(
                selected, design, n, config.get('opt_level', 2),
                config.get('scalar_bits', 1), config.get('link_mode', 'ordinary'), transport)
            config['prebuilt_models'] = str(selected.resolve())

        def _build(key, **extra):
            if prebuilt is not None:
                return prebuilt[key]
            return ensure_model(root, n, config.get('opt_level', 2),
                                config.get('scalar_bits', 1),
                                config.get('link_mode', 'ordinary'),
                                force_rebuild=force_rebuild, design_path=design_path,
                                transport_mode=transport,
                                grid_x=design.grid_x, grid_y=design.grid_y,
                                boundary_pipeline_latency=boundary_latency, **extra)

        build_specs = [(key, {'node_class': key,
                              'cache_memory': config['cache_memory']})
                       for key in design.node_classes()]
        partitioned_hier = design.is_partitioned_chiplet() and design.is_hierarchical()
        if partitioned_hier:
            build_specs.append(('\0upper', {'node_class': None, 'upper_node': True}))
        if config['cache_memory']:
            # One fabric model per class covers every cache split and hint
            # policy (run-time DAM_CACHE_* limits); only the all-L1 split needs
            # the L2 node built without an L2.
            percent = os.environ.get('DAM_CACHE_L1_PERCENT') or '50'
            if percent not in ('25', '50', '75', '100'):
                raise ValueError(f'DAM_CACHE_L1_PERCENT must be 25, 50, 75 or 100, got {percent!r}')
            build_specs.append(('\0l2', {'node_class': None, 'cache_memory': True,
                                          'l2_node': True, 'l2_bypass': percent == '100'}))
        width = min(len(build_specs), class_build_workers())
        models = {}
        with concurrent.futures.ThreadPoolExecutor(max_workers=width) as pool:
            futures = {pool.submit(_build, key, **kw): key for key, kw in build_specs}
            for fut in concurrent.futures.as_completed(futures):
                models[futures[fut]] = fut.result()
        config['nodes'] = []
        for node in design.nodes():
            chip = design.chiplet_of(node)
            entry = {'model': str(models[node.class_key()] / 'node'),
                     'class': node.class_key(), 'x': node.x0, 'y': node.y0,
                     'width': node.width, 'height': node.height,
                     **spill_placement(design, node, transport)}
            if design.is_partitioned_chiplet():
                entry['chiplet'] = chip.id
                entry['chiplet_origin'] = [chip.x0, chip.y0]
            config['nodes'].append(entry)
        config['links'] = design_links(design, config.get('transport_mode', 'legacy'))
        if partitioned_hier:
            upper_model = models['\0upper']
            for chip in design.chiplets():
                config['nodes'].append({'model': str(upper_model / 'node'),
                                        'class': 'upper',
                                        'x': chip.x0, 'y': chip.y0,
                                        'width': 1, 'height': 1,
                                        'chiplet': chip.id,
                                        'chiplet_origin': [chip.x0, chip.y0]})
            config['links'] += [list(link) for link in design.upper_links(transport, config['cache_memory'])]
        if config.get('cache_memory'):
            # The chip's one L2 lives in a node of its own, appended after every
            # fabric node so fabric indices -- which the program's absolute
            # coordinates depend on -- are unchanged. Its seam links are added
            # to the mesh links; the driver routes both from the same flat list.
            l2_model = models['\0l2']   # built above, alongside the fabric classes
            assert len(config['nodes']) == design.l2_node_index()
            config['nodes'].append({'model': str(l2_model / 'node'),
                                    'class': 'l2', 'x': 0, 'y': 0,
                                    'width': 1, 'height': 1})
            config['links'] += [list(link) for link in design.cache_links(transport)]
        config['design'], config['design_mode'] = design.name, design.mode
        config.pop('model', None)
        if design.mode == 'non-chiplet':
            # Node seams are cuts through on-chip wiring, not package boundaries:
            # throttling them would charge chiplet bandwidth for an ordinary wire.
            if config.get('bypass') is False:
                raise ValueError('non-chiplet seams are on-chip wires and are never throttled; '
                                 'use a chiplet design to study boundary bandwidth')
            config['bypass'] = True
        if design.uses_external_offchip_pool():
            # Each multi-node chip(let) has one off-chip interface: the driver
            # arbitrates one token bucket per chip(let) (GH #49).
            offchip = design.offchip_memory or {}
            if offchip.get('backend', 'credits') == 'credits':
                for src_key, dst_key in (('read_refill', 'offchip_read_refill'),
                                         ('write_refill', 'offchip_write_refill'),
                                         ('refill_period', 'offchip_refill_period')):
                    if src_key in offchip and dst_key not in config:
                        config[dst_key] = offchip[src_key]
            for key, name in (('offchip_read_refill', 'DAM_OFFCHIP_READ_REFILL'),
                              ('offchip_write_refill', 'DAM_OFFCHIP_WRITE_REFILL'),
                              ('offchip_refill_period', 'DAM_OFFCHIP_REFILL_PERIOD')):
                value = os.environ.get(name)
                if value is None:
                    continue
                if not value.isdigit() or (key.endswith('period') and int(value) < 1):
                    raise ValueError(f'{name} must be a non-negative integer'
                                     + (' >= 1' if key.endswith('period') else ''))
                config[key] = int(value)
        model_dirs = sorted({Path(entry['model']).parent for entry in config['nodes']})
    for directory in model_dirs:
        validate_io_memory_metadata(json.loads((directory / 'model.json').read_text()))
    driver = ensure_driver(root)
    run_dir = Path(config['run_dir'])
    run_dir.mkdir(parents=True, exist_ok=True)
    output = log_path.resolve() if log_path else run_dir / 'simulation.log'
    output.parent.mkdir(parents=True, exist_ok=True)
    resolved_config = run_dir / 'runtime-config.json'
    resolved_config.write_text(json.dumps(config, indent=2) + '\n')
    shape = f'design {design.name} ({design.mode})' if design else f'GRID_N={n}'
    print(f'  [dam] {nx}x{ny} {shape}; artifacts {run_dir}', flush=True)
    error = None
    try:
        rc = run_process([str(driver), 'fabric', str(resolved_config)], Path(config['data_dir']),
                         run_dir / 'driver.log', timeout_secs)
        if rc:
            error = f'DAM driver exited {rc}'
    except subprocess.TimeoutExpired:
        error = f'DAM simulation exceeded {timeout_secs:g} seconds; workers terminated'
    errors = merge_logs(run_dir, output, len(config['nodes']) if 'nodes' in config else nx*ny)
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
        for model_dir in model_dirs:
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
