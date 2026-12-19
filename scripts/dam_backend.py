"""Prepare run_flow assets and call Elasticy's standalone DAM simulator."""
from functools import lru_cache
import importlib.util
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile


@lru_cache(maxsize=None)
def load_backend(elasticy_root: Path):
    path = elasticy_root / 'sim/dam/backend.py'
    spec = importlib.util.spec_from_file_location('elasticy_dam_backend', path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


@lru_cache(maxsize=None)
def load_ctx_demand(elasticy_root: Path):
    path = elasticy_root / 'res/hybrid_ctx_demand.py'
    spec = importlib.util.spec_from_file_location('elasticy_hybrid_ctx_demand', path)
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def emit_hybrid_ctx_demand(out_dir: Path, data_dir: Path, design, *,
                           elasticy_root: Path, hierarchical: bool,
                           grid_n: int) -> Path | None:
    """Emit hybrid_ctx_demand.hex beside instructions.hex when PackedConfigs.bsv exists."""
    dest = data_dir / 'hybrid_ctx_demand.hex'
    packed = out_dir / 'compiler' / 'graph' / 'PackedConfigs.bsv'
    if not packed.is_file():
        packed = out_dir / 'hwsim' / 'graph' / 'PackedConfigs.bsv'
    if not packed.is_file():
        if dest.exists():
            dest.unlink()
        return None
    if design is not None and design.chiplets():
        chip0 = design.chiplets()[0]
        local_w, local_h = chip0.width, chip0.height
    else:
        local_w, local_h = 2 * grid_n + 1, 2 * grid_n + 2
    ctx_mod = load_ctx_demand(elasticy_root)
    ctx_mod.emit_ctx_demand_hex_from_packed_configs(
        packed,
        dest,
        hierarchical=hierarchical,
        local_width=local_w,
        local_height=local_h,
    )
    return dest


def run(out_dir: Path, chiplets, *, repo_root: Path,
        max_cycles: int = 1_000_000, timeout_secs: float = 600,
        scalar_bits: int = 1, opt_level: int = 2, link_mode: str = 'ordinary',
        force_rebuild: bool = False, cache_memory: bool = False):
    elasticy = (repo_root / 'hardware').resolve()
    backend = load_backend(elasticy)
    data_dir = (out_dir / 'step').resolve()
    data_dir.mkdir(parents=True, exist_ok=True)
    # run_flow copies the encoder's output here under a lock; the tree-wide file
    # may already hold a parallel run's program.
    encoded = data_dir / 'instructions.hex.encoded'
    shutil.copy2(encoded if encoded.exists() else elasticy / 'instructions.hex', data_dir / 'instructions.hex')
    (data_dir / 'chiplet_bandwidth.hex').write_text(chiplets.bandwidth_hex())
    output = (out_dir / 'hwsim/elasticy_bluesim.log').resolve()
    runs = output.parent / 'dam'
    runs.mkdir(parents=True, exist_ok=True)
    run_dir = Path(tempfile.mkdtemp(prefix='run-', dir=runs))
    # The fabric must be the one the placer used, or the program's absolute
    # coordinates name units that do not exist in the compiled nodes. The
    # hybrid VC mesh is the standard fabric; DAM_TRANSPORT_MODE=legacy selects
    # the original end-to-end-credit VC interconnect.
    design, design_path = chiplets.resolved_design()
    hierarchical = bool(design.is_hierarchical() or os.environ.get('HWSIM_HIERARCHICAL') == '1')
    emit_hybrid_ctx_demand(out_dir, data_dir, design, elasticy_root=elasticy,
                           hierarchical=hierarchical, grid_n=chiplets.grid_n)
    config = {'transport_mode': os.environ.get('DAM_TRANSPORT_MODE', 'hybrid'), 'scalar_bits': scalar_bits, 'opt_level': opt_level, 'link_mode': link_mode, 'grid_x': design.grid_x, 'grid_y': design.grid_y, 'grid_n': chiplets.grid_n,
              'chiplet': chiplets.separate,
              'hierarchical': hierarchical,
              'instructions': str(data_dir / 'instructions.hex'), 'data_dir': str(data_dir),
              'run_dir': str(run_dir), 'credits': chiplets.credits, 'period': chiplets.period,
              'bypass': chiplets.bypass or not chiplets.separate,
              'max_cycles': max_cycles, 'epoch_cycles': 256,
              'quiet_cycles': int(os.environ.get('DAM_QUIET_CYCLES', '20')),
              'fifo_latency_cycles': int(os.environ.get('DAM_FIFO_LATENCY_CYCLES', str(chiplets.latency_cycles)))}
    config['memory_backend'] = 'cache' if cache_memory else 'pmu'
    config['cache_implementation'] = 'nonblocking-l1-banked-l2' if cache_memory else None
    config['cache_memory'] = cache_memory
    if cache_memory:
        # Keys the cached node model as well as selecting the backend: swapping
        # every PMU's storage changes the model, and node-cache reuse is keyed
        # on the identity dict.
        config['cache_memory'] = True
    if chiplets.design or design.is_partitioned_chiplet():
        config['design'] = str(design_path)
    path = run_dir / 'config.json'
    path.write_text(json.dumps(config, indent=2) + '\n')
    return backend.run_config(path, timeout_secs=timeout_secs, log_path=output,
                              elasticy_root=elasticy, force_rebuild=force_rebuild)
