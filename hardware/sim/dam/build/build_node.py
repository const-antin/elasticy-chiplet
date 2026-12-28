#!/usr/bin/env python3
"""Build a runtime-positioned Bluesim node with a checked v7 descriptor."""
import argparse
import hashlib
import json
import os
import re
from pathlib import Path
import platform
import shutil
import shlex
import socket
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1] / 'node'
ELASTICY = ROOT.parents[2]
DESIGNS = ELASTICY.parent / 'designs'
# 5 was claimed independently by the hybrid-transport hello descriptor and by
# the off-chip grants word (GH #49); 6 is the first number that names exactly
# one frame layout, so a pre-merge model is rejected at the handshake. 7 adds
# the PMU spill slice to the hello and the location frame.
PROTOCOL = 9
HELLO_WORDS = 18
sys.path.insert(0, str(DESIGNS))


def system_source_slots(design):
    """Four physical source ports per instantiated resource; Rsv has none."""
    return 4 * sum(sum(node.counts().values()) for node in design.nodes())


def memory_endpoints(node, *, io_pmu: bool = False) -> int:
    """Memory endpoints: standalone PMUs, three per MMU, and one per chiplet IO."""
    return sum(1 if t == 'PMU' or (t == 'IO' and io_pmu) else 3 if t == 'MMU' else 0 for row in node.tiles for t in row)


# On-chip sets per endpoint that a build provisions (SETS_C in Parameters.bsv).
# DAM_PMU_SETS limits it at run time; the cache is built for the largest split.
BUILT_PMU_SETS = 128


def cache_flags(design, *, l2_bypass: bool = False):
    """Cache geometry of a build, sized for every run-time configuration.

    At run time each endpoint's capacity is 8 tiles per DAM_PMU_SETS set;
    DAM_CACHE_L1_PERCENT keeps 25/50/75/100% of it in the private L1 and pools
    the rest of the chip's total in the shared L2, and DAM_CACHE_HINTS turns
    deallocation hints on or off. The L1 is therefore built at 100% of the
    provisioned sets and the banked L2 at the largest pooled remainder (the
    25% split); both index only the sets the run uses. The 100% split has no
    L2 at all, which is a separate bypass model of the L2 node only.
    Write-validate allocation is feat/cache-banked's validated policy.
    """
    endpoints = sum(memory_endpoints(n, io_pmu=design.mode == 'chiplet') for n in design.nodes())
    per_endpoint = 8 * BUILT_PMU_SETS
    flags = ['-D', 'CACHE_NO_FETCH_WA', '-D', f'CACHE_CHIP_ENDPOINTS={endpoints}',
             '-D', f'CACHE_L1_TILES={per_endpoint}']
    if l2_bypass:
        flags += ['-D', 'L2_BYPASS']
    else:
        flags += ['-D', f'CACHE_L2_TILES={endpoints * per_endpoint * 3 // 4}']
    return flags


def descriptor(build, helper):
    """Read compiled widths, rather than guessing BSV type packing in Python."""
    with tempfile.TemporaryDirectory(prefix='dam-abi-', dir='/tmp') as temporary:
        path = Path(temporary) / 's'
        # The production decoder opens its memory image at simulator startup,
        # before the host sends any configuration. The ABI-only run has zero
        # instructions and must not depend on the build directory's contents.
        (Path(temporary)/'instructions.hex').write_text('00000000\n')
        with socket.socket(socket.AF_UNIX) as server:
            server.bind(str(path))
            server.listen(1)
            server.settimeout(1.0)
            preload = 'DYLD_INSERT_LIBRARIES' if platform.system() == 'Darwin' else 'LD_PRELOAD'
            env = dict(os.environ, DAM_NODE_SOCKET=str(path))
            env[preload] = str(helper) + (':' + env[preload] if env.get(preload) else '')
            with (build/'abi-probe.log').open('w') as log:
                process = subprocess.Popen([str(build/'node')], cwd=temporary, env=env, stdout=log, stderr=subprocess.STDOUT)
                try:
                    conn = None
                    for _ in range(600):
                        try:
                            conn, _ = server.accept()
                            break
                        except socket.timeout:
                            if process.poll() is not None:
                                log.flush()
                                raise RuntimeError(
                                    f'ABI probe exited {process.returncode} before connecting: '
                                    + (build/'abi-probe.log').read_text()
                                )
                    if conn is None:
                        log.flush()
                        raise TimeoutError(
                            'ABI probe did not connect within 600s: '
                            + (build/'abi-probe.log').read_text()
                        )
                    with conn:
                        conn.settimeout(60)
                        data = bytearray()
                        while len(data) < 4*HELLO_WORDS:
                            chunk = conn.recv(4*HELLO_WORDS-len(data))
                            if not chunk:
                                raise RuntimeError('worker closed before the hello')
                            data.extend(chunk)
                        hello = struct.unpack(f'<{HELLO_WORDS}I', data)
                        if hello[:2] != (0x43484c54, PROTOCOL):
                            raise RuntimeError('compiled worker protocol mismatch')
                        nm = (hello[2]+31)//32
                        # v6 request headers carry the off-chip grants word,
                        # shutdown included; without it the node blocks here.
                        conn.sendall(struct.pack(f'<{5+nm}I',3,0,0,nm,0,*([0]*nm)))
                        if process.wait(timeout=30):
                            raise RuntimeError('compiled ABI probe failed')
                finally:
                    if process.poll() is None:
                        process.kill()
                        process.wait()
    probe_log = (build/'abi-probe.log').read_text()
    if any(marker in probe_log for marker in ('Error:', 'ERROR:', 'FATAL', 'FAIL:')):
        raise RuntimeError('compiled ABI probe reported a hardware error: ' + probe_log)
    keys = ('lanes','data_words','config_words','width','height','transport_mode',
            'data_bits','control_bits','data_vcs','data_depth','control_depth','skid_slots','grid_x','grid_y',
            'spill_width','spill_height')
    return dict(zip(keys, hello[2:]))


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument('--grid-n', type=int,
                        help='legacy GRID_N-derived layout: every node is one (2n+1)x(2n+2) tile')
    source.add_argument('--design', type=Path,
                        help='design file whose tile map defines the layout (designs/README.md)')
    parser.add_argument('--pmu-scan', action='store_true', default=True,
                        help='Deprecated compatibility option: all PMU groups use the scan-capable pipeline.')
    parser.add_argument('--cache-memory', action='store_true',
                        help='Build PMU tiles with the cache memory backend (CachePMU plus the '
                             'chip-wide L2) instead of the linked-storage PMU.')
    parser.add_argument('--l2-node', action='store_true',
                        help="Build the shared L2 node for --design instead of a fabric node. "
                             "It holds one mkL2Subsystem and no tiles, and answers one seam per "
                             "fabric node. Requires --cache-memory.")
    parser.add_argument('--l2-bypass', action='store_true',
                        help='Build the shared L2 node without an L2 (all capacity in the '
                             'L1s: DAM_CACHE_L1_PERCENT=100). Requires --l2-node.')
    parser.add_argument('--node-class', help='which node class of --design to compile; '
                                             'required when the design has more than one')
    parser.add_argument('--grid-x', type=int, default=2)
    parser.add_argument('--grid-y', type=int, default=2)
    parser.add_argument('--transport-mode', choices=('legacy', 'hybrid'), default='legacy')
    parser.add_argument('--boundary-pipeline-latency', type=int, choices=range(1,129), default=1,
                        help='Provision boundary hop credits and storage for this one-way latency')
    parser.add_argument('--build-dir', type=Path, required=True)
    parser.add_argument('--opt-level', type=int, choices=range(4), default=2)
    parser.add_argument('--scalar-bits', type=int, choices=(1, 4), default=1)
    parser.add_argument('--link-mode', choices=('ordinary', 'symbolic'), default='ordinary')
    parser.add_argument('--jobs', type=int, default=os.cpu_count() or 1)
    parser.add_argument('--composed-lower', type=Path, help='checked layout.json plus adjacent NodeLayout.bsv')
    parser.add_argument('--composed-service', choices=('upper','memory'))
    parser.add_argument('--physical-grid-n', type=int, default=6)
    parser.add_argument('--memory-clients', type=int, default=18)
    args = parser.parse_args()
    lower=None
    psg_raw = os.environ.get('DAM_PSG_TILES')
    if psg_raw is not None and psg_raw not in ('0', '1'):
        parser.error('DAM_PSG_TILES must be 0 or 1')
    if args.composed_lower:
        if args.design or args.cache_memory or args.l2_node or args.composed_service or args.transport_mode!='hybrid':
            parser.error('composed lower needs regular-PMU hybrid transport and its own layout')
        if psg_raw == '0' or os.environ.get('DAM_IO_RAMULATOR')=='1':
            parser.error('composed lower requires PSG tiles and the separate memory service')
        lower=json.loads(args.composed_lower.read_text())
        if not 0<lower['credit_clients']<=256 or lower['lanes']>1024:
            parser.error('lower layout exceeds protocol limits')
    if args.composed_service:
        if args.cache_memory or args.l2_node or args.transport_mode != 'hybrid':
            parser.error('composed service requires hybrid transport without cache/L2')
        if args.design and args.composed_service != 'upper':
            parser.error('only --composed-service upper may be combined with --design')
        if not 1 <= args.memory_clients <= 64 or not 1 <= args.physical_grid_n <= 31:
            parser.error('invalid composed service geometry')
    if args.grid_n is not None and not 1 <= args.grid_n <= 31:
        parser.error('--grid-n must be 1..31 (local geometry must fit 64x64)')
    if args.node_class and not args.design:
        parser.error('--node-class only applies to --design')
    if args.l2_node and not (args.design and args.cache_memory):
        parser.error('--l2-node requires --design and --cache-memory')
    if args.l2_bypass and not args.l2_node:
        parser.error('--l2-bypass only applies to --l2-node')
    if args.l2_node and args.node_class:
        parser.error('--l2-node builds the shared L2, not a fabric node class')
    if args.jobs < 1:
        parser.error('--jobs must be positive')
    design = node = None
    if args.design:
        import design as design_lib
        try:
            design = design_lib.Design.load(args.design)
        except design_lib.DesignError as error:
            parser.error(str(error))
        classes = design.node_classes()
        if args.l2_node or args.composed_service == 'upper':
            # The L2 and upper COMM nodes have no fabric tile map, so they have
            # no node class and stay off the NODE_LAYOUT path.
            pass
        elif args.node_class:
            if args.node_class not in classes:
                parser.error(f'{args.design}: no node class {args.node_class!r}; '
                             f'it has {", ".join(classes)}')
            node = classes[args.node_class][0]
        elif len(classes) == 1:
            node = next(iter(classes.values()))[0]
        else:
            parser.error(f'{args.design} has {len(classes)} node classes '
                         f'({", ".join(classes)}); pass --node-class')
        args.grid_x, args.grid_y = design.grid_x, design.grid_y
        if args.transport_mode == 'hybrid' and system_source_slots(design) == 0:
            parser.error('hybrid designs require at least one resource unit (source ports)')
    elif args.grid_x < 1 or args.grid_y < 1 or args.grid_x*(2*args.grid_n+1) > 128 or args.grid_y*(2*args.grid_n+2) > 128:
        parser.error('compiled global topology must fit 128x128')
    if lower:
        width,height=lower['width'],lower['height']
    elif args.composed_service:
        width, height = 1, 1
    elif args.l2_node:
        # Nominal 1x1, matching damL2Begin. The L2 has no tiles, no mesh links
        # and no spill slice; the seams sit above the reserved mesh lanes.
        width, height = 1, 1
    elif node:
        width, height = node.width, node.height
    else:
        width, height = 2*args.grid_n+1, 2*args.grid_n+2
    hierarchical=bool(lower or args.composed_service or (design and design.is_hierarchical()))
    psg_tiles = (psg_raw == '1') if psg_raw is not None else (
        args.transport_mode == 'hybrid' and not args.cache_memory and not args.l2_node
        and not args.composed_service and hierarchical and bool(lower or (design and design.uses_io_pmu()))
    )
    if design and design.mode == 'chiplet' and not args.l2_node and not hierarchical:
        parser.error('chiplet designs require hierarchical routing with a COMM node; '
                     'use non-chiplet (monolithic) mode for fabrics without COMM')
    if hierarchical and not (args.composed_service or lower) and (args.transport_mode != 'hybrid' or design.mode != 'chiplet' or args.l2_node):
        parser.error('hierarchical routing requires a hybrid chiplet fabric')
    partitioned_hier = bool(design and node and not args.l2_node and design.is_partitioned_chiplet() and hierarchical)
    is_gateway = bool(partitioned_hier and design.is_gateway_node(node))
    # Spill lanes join a chip(let)'s node slices, after either transport's planes.
    spill = design.spill_size(node) if design and node else (0, 0)
    if lower: spill=(lower['spill_width'],lower['spill_height'])
    uses_ext_pool = bool(design and node and not args.l2_node and design.uses_external_offchip_pool(node))
    design_credit_clients = (
        len(node.units('IO')) + len(node.units('PMU')) + len(node.units('MMU')) + (1 if args.cache_memory else 0)
        if uses_ext_pool else 0
    )
    use_wide_credit = uses_ext_pool and design_credit_clients > 8
    lane_total = (10 if args.transport_mode == 'hybrid' else 4)*(width+height) + 14*sum(spill)
    if args.l2_node:
        lane_total = design.l2_node_lanes()
    elif args.composed_service == 'upper':
        lane_total = 25
    else:
        if args.cache_memory and design is not None and len(design.nodes()) > 1:
            lane_total += design.cache_lanes_per_node()
        if is_gateway:
            lane_total += 5
        if use_wide_credit:
            lane_total += 1
    if lower: lane_total+=lower['extra_lanes']
    if lane_total > 1024:
        parser.error('node exceeds 1024 boundary lanes')
    bsc = os.environ.get('BSC') or shutil.which('bsc')
    if not bsc:
        parser.error('Put bsc on PATH or set BSC')
    os.environ['LC_ALL'] = 'C'
    build = args.build_dir.resolve()
    build.mkdir(parents=True, exist_ok=True)
    compiler = os.environ.get('CXX') or shutil.which('clang++') or 'c++'
    # Unified IO includes its ragged table: AnyGroupConfig exceeds 4096 bits.
    # The bridge and runtime negotiate this separate programming envelope.
    config_bits = 8192
    # The design fingerprint and node class are part of the cache key: a changed
    # tile map produces different hardware, and reusing a model across classes
    # would silently place the wrong units at the wrong coordinates.
    local_read_tiles = int(os.environ.get('DAM_LOCAL_MEMORY_READ_TILES', '2'))
    if not 1 <= local_read_tiles <= 64:
        raise ValueError('DAM_LOCAL_MEMORY_READ_TILES must be between 1 and 64')
    inputs = {'boundary_pipeline_latency': args.boundary_pipeline_latency, 'local_memory_read_tiles_per_cycle': local_read_tiles, 'scalar_bits': args.scalar_bits, 'link_mode': args.link_mode, 'cxx': compiler, 'jobs': args.jobs, 'grid_n': args.grid_n, 'opt_level': args.opt_level,
              'protocol_version': PROTOCOL, 'config_bits': config_bits, 'bsc': str(Path(bsc).resolve()),
              'architecture': platform.machine(),
              'psg_tile_boundaries': psg_tiles,
              'native_tail_o0': os.environ.get('DAM_CXX_TAIL_O0') == '1',
              'transport_mode': int(args.transport_mode == 'hybrid'),
              'grid_x': args.grid_x, 'grid_y': args.grid_y,
              'cache_memory': bool(args.cache_memory),
              'pmu_scan': True,
              'pmu_scan_layout': 'pipeline15-v2',
              'io_pmu': design.uses_io_pmu() if design else True,
              'cache_pmu_trace': bool(os.environ.get('CACHE_PMU_TRACE')),
              'cache_cfg': os.environ.get('CACHE_CFG'),
              'l2_node': bool(args.l2_node),
              'l2_bypass': bool(args.l2_bypass),
              'design': design.name if design else None,
              'design_fingerprint': design.fingerprint() if design else None,
              'design_mode': design.mode if design else None,
              # 'l2' rather than None: fabric.rs checks each node's reported
              # class against the one the config names, and the config has to
              # name something for the L2 node.
              'node_class': ('l2' if args.l2_node
                             else 'upper' if args.composed_service == 'upper'
                             else (node.class_key() if node else None))}
    if (lower or args.composed_service == 'upper') and os.environ.get('DAM_PHASED_READS') == '1':
        inputs['phased_program'] = True
        if lower:
            inputs['phased_read_clients'] = lower['counts']['IO']
    if use_wide_credit:
        inputs.update(credit_lane=lane_total - 1, credit_clients=design_credit_clients)
    if lower:
        inputs.update(composition_abi=1,composed_service='lower',physical_grid_n=args.physical_grid_n,
            node_class=f"lower-{lower['id']}",credit_lane=lower['lanes']-1,credit_clients=lower['credit_clients'],
            layout_sha256=hashlib.sha256(args.composed_lower.with_name('NodeLayout.bsv').read_bytes()).hexdigest())
    if args.composed_service:
        inputs.update(composition_abi=1, composed_service=args.composed_service,
            physical_grid_n=args.physical_grid_n,memory_clients=args.memory_clients)
    streaming_setup = os.environ.get('DAM_HYBRID_STREAMING_SETUP', '0')
    if streaming_setup not in ('0', '1'):
        parser.error('DAM_HYBRID_STREAMING_SETUP must be 0 or 1')
    if streaming_setup == '1':
        if args.transport_mode != 'hybrid' or not hierarchical:
            parser.error('Streaming setup currently requires hierarchical hybrid transport')
        inputs['streaming_setup'] = True
    pipeline_alus = os.environ.get('DAM_PIPELINE_ALUS', '0')
    if pipeline_alus not in ('0', '1'):
        parser.error('DAM_PIPELINE_ALUS must be 0 or 1')
    if pipeline_alus == '1':
        inputs['pipeline_alus'] = True
    ramulator_root = None
    if os.environ.get('DAM_IO_RAMULATOR') == '1':
        if args.cache_memory or args.l2_node or (
            design and design.mode != 'chiplet' and len(design.nodes()) != 1
        ):
            parser.error('IO Ramulator currently requires whole-chiplet or single-node monolithic regular-PMU nodes')
        if design and len({(n.width,n.height) for n in design.nodes()}) != 1:
            parser.error('IO Ramulator requires uniform whole-chiplet geometry')
        ramulator_root = Path(os.environ['RAMULATOR_ROOT']).resolve()
        pinned = (ELASTICY/'sim/ramulator_io/UPSTREAM_REVISION').read_text().strip()
        actual = subprocess.check_output(['git','-C',str(ramulator_root),'rev-parse','HEAD'],text=True).strip()
        if actual != pinned: parser.error('Ramulator revision does not match the pinned HBM3 backend')
        period = int(os.environ.get('RAMULATOR_FABRIC_PERIOD_FS','1000000'))
        if period <= 0: parser.error('fabric period must be positive')
        inputs['io_ramulator'] = {'revision': pinned, 'fabric_period_fs':period,
            'bridge_sha256':hashlib.sha256((ELASTICY/'sim/ramulator_io/ramulator_io.cpp').read_bytes()).hexdigest()}
    async_diagnostics = os.environ.get('DAM_IO_ASYNC_DIAGNOSTICS', '0')
    if async_diagnostics not in ('0', '1'):
        parser.error('DAM_IO_ASYNC_DIAGNOSTICS must be 0 or 1')
    inputs['io_async_diagnostics'] = async_diagnostics == '1'
    stamp = build / 'build_inputs.json'
    if stamp.exists() and json.loads(stamp.read_text()) != inputs:
        parser.error('build directory belongs to a different hardware/compiler configuration')
    stamp.write_text(json.dumps(inputs, indent=2) + '\n')
    # A failed rebuild must never leave a success manifest for stale binaries.
    (build / 'model.json').unlink(missing_ok=True)
    bsv = build / 'bsv'
    cxx = build / 'cxx'
    bsv.mkdir(exist_ok=True)
    cxx.mkdir(exist_ok=True)
    darwin = platform.system() == 'Darwin'
    helper = build / ('stackfix.dylib' if darwin else 'stackfix.so')
    flags = ['-shared'] if darwin else ['-shared', '-fPIC']
    if darwin and platform.machine() in ('arm64', 'aarch64'):
        flags += ['-arch', 'arm64e', '-arch', 'arm64']
    subprocess.run([os.environ.get('CC', 'cc'), *flags, '-o', str(helper),
                    str(ROOT / 'native/stackfix.c'), '-lpthread',
                    *([] if darwin else ['-ldl'])], check=True)
    source_roots = [ELASTICY / tree for tree in ['src', 'res', 'bsc-contrib/Libraries']]
    layout_flags = []
    if lower:
        layout_dir=build/'layout';layout_dir.mkdir(exist_ok=True)
        shutil.copy2(args.composed_lower.with_name('NodeLayout.bsv'),layout_dir/'NodeLayout.bsv')
        source_roots.append(layout_dir)
        layout_flags=['-D','NODE_LAYOUT','-D','CHIPLET_IO_PMU','-D','DAM_SPLIT_LOWER',
            '-D','OFFCHIP_EXTERNAL_POOL','-D','RAMULATOR_IO']
        if 'phased_read_clients' in inputs:
            layout_flags += ['-D', 'DAM_PHASED_READS']
        if lower['gateway']: layout_flags+=['-D','DAM_SPLIT_GATEWAY']
    # The L2 node is deliberately excluded: it has no tile map to emit, and
    # NODE_LAYOUT would make Parameters.bsv import a NodeLayout it has no use
    # for. Its sizing comes from CACHE_* defines added further down instead.
    if design is not None and not args.l2_node and args.composed_service != 'upper':
        import emit_bsv
        layout_dir = build / 'layout'
        layout_dir.mkdir(exist_ok=True)
        layout_file = layout_dir / 'NodeLayout.bsv'
        layout_source = emit_bsv.emit(design, node)
        if not layout_file.exists() or layout_file.read_text() != layout_source:
            layout_file.write_text(layout_source)
        source_roots.append(layout_dir)
        layout_flags = ['-D', 'NODE_LAYOUT']
        if design.uses_io_pmu():
            layout_flags += ['-D', 'CHIPLET_IO_PMU']
        if args.cache_memory:
            # The seam carries a GLOBAL PMU id so PMUs in different nodes cannot
            # alias each other in the shared L2. It is derived from the PMU's
            # absolute tile coordinates as ax*height + ay, which needs the chip
            # height -- known here from the design, unknown inside a node. A
            # build define, not a protocol field.
            # The L2's port count and the seam's id folding are chip
            # properties. A node's own LAYOUT_* constants describe only its
            # slice, so both come from the design instead.
            # The L2 is addressed as channel * pmus_per_node + local index, so
            # its port vector is sized by that product rather than by the PMU
            # count. Some ports go unused when nodes hold different numbers of
            # PMUs; a dense map would need chip geometry inside the seam, which
            # is what this arrangement exists to avoid.
            per_node = max(memory_endpoints(n, io_pmu=design.uses_io_pmu()) for n in design.nodes())
            chip_pmus = len(design.nodes()) * per_node
            layout_flags += ['-D', f'CACHE_CHIP_HEIGHT={len(design.grid)}',
                             '-D', f'CACHE_CHIP_WIDTH={len(design.grid[0])}',
                             '-D', f'CACHE_CHIP_NUM_PMU={chip_pmus}',
                             '-D', f'CACHE_PMUS_PER_NODE={per_node}']
        if args.cache_memory and len(design.nodes()) == 1:
            # This node IS the chip, so it owns the chip's L2: NUM_PMUS_X/Y
            # already describe the whole fabric and L2MUX_NUM_PMU is the real
            # PMU count. With several nodes each sees only its own tiles, so
            # none may own it and the L2 needs a node of its own.
            layout_flags += ['-D', 'CACHE_LOCAL_L2']
        if uses_ext_pool:
            # Each multi-node chip(let) has one off-chip interface: the driver
            # arbitrates one credit pool per chip(let) instead of every node
            # owning a bucket (GH #49). Whole-chiplet nodes keep the in-node arbiter.
            layout_flags += ['-D', 'OFFCHIP_EXTERNAL_POOL']
            if use_wide_credit:
                layout_flags += ['-D', 'DAM_WIDE_CREDIT']
        if partitioned_hier:
            layout_flags += ['-D', 'DAM_PARTITION_LOCAL']
            if is_gateway:
                layout_flags += ['-D', 'DAM_PARTITION_GATEWAY']
    # Never add old chiplet build directories to the import path: their .bo
    # artifacts may have been compiled for a different GRID_N.
    paths = sorted({str(p.parent) for tree in source_roots for p in tree.rglob('*.bsv')})
    # Larger GRID_N multiplies per-unit elaboration (12 IO units at GRID_N=4 vs 3
    # at GRID_N=1), and the id->filename table in PathForId elaborates at every
    # use site, so the default 1M unfolding budget is not enough past GRID_N=1.
    common = ['+RTS', '-K3G', '-RTS', '-sim', '-bdir', str(bsv), '-simdir', str(cxx),
              '-steps', '20000000', '-steps-warn-interval', '5000000',
              '-info-dir', str(bsv), '-cpp', '-Xcpp', '-Wno-invalid-pp-token',
              # A rule BSC has scheduled so that it can never fire is almost
              # always a bug, and it is the one bug that leaves no trace at
              # runtime: the hardware just silently omits that behaviour. One
              # of the L2 node's sixteen identical seam channels was dead this
              # way for the length of a debugging session -- the beat reached
              # the driver's channel, the rule could not take it, and the
              # fabric deadlocked a few thousand cycles later with nothing in
              # any log to say why. BSC had reported it as G0021 and nothing
              # was reading warnings.
              #
              # Only on the cache backend, because the legacy PMU path has
              # eight pre-existing ones that are artifacts rather than bugs:
              # BSC splits BSV_PMU's phase7_store into 80 per-flag variants and
              # the 8 suffixed _OOB are out-of-bounds arms unreachable by
              # construction. Every live variant fires, and the PMU drains
              # correctly -- it is the reference the cache reproduces exactly
              # -- so promoting there would only break the baseline. Making it
              # global means bounding that rule's dynamic index so the arms are
              # never generated, which is shared PMU code and a separate job.
              #
              # (G0015, always_enabled methods that cannot be proven always
              # called, is the same kind of warning and belongs here too once
              # the existing ones are cleared.)
              *(['-promote-warnings', 'G0021']
                if args.cache_memory or args.l2_node else []),
              '-D', f'LOCAL_MEMORY_READ_TILES_PER_CYCLE={local_read_tiles}',
              '-D', f'SIM_SCALAR_BITS={args.scalar_bits}', '-D', f'DAM_CONFIG_BITS={config_bits}',
              '-D', 'CHIPLET_SYSTEM', '-D', f'CHIPLET_GRID_N={args.grid_n or 1}',
              '-D', f'CHIPLET_GRID_X={args.grid_x}', '-D', f'CHIPLET_GRID_Y={args.grid_y}', *layout_flags,
              *(['-D', 'USE_CACHE_MEMORY'] if args.cache_memory else []),
              # Opt-in CachePMU tracing. Part of the cache key below: the source
              # digest does not change when only the define is flipped, so
              # without it a cached untraced model answers for a traced build.
              *(['-D', 'CACHE_PMU_TRACE'] if os.environ.get('CACHE_PMU_TRACE') else []),
              # Cache build options: a whitespace- or comma-separated LIST, so
              # one run can select a geometry preset and a policy switch
              # together -- "CACHE_CFG_1536L1 CACHE_NO_DEALLOC" is the sweep
              # this exists for. A single name still works. Keyed into the
              # identity below, because these change the hardware without
              # changing any source file's digest.
              *[flag for name in re.split(r'[\s,]+', os.environ.get('CACHE_CFG', '').strip())
                     if name for flag in ('-D', name)],
              '-p', ':'.join(['+', str(ROOT), *paths])]
    if inputs['io_async_diagnostics']:
        common += ['-D', 'IO_ASYNC_DIAGNOSTICS', '-D', 'IO_PMU_TRACE']
    # PMUs read DAM_MEMORY_VARIANT and DAM_PMU_SETS at reset, and caches the
    if ramulator_root:
        common += ['-D','RAMULATOR_IO','-D',f'RAMULATOR_FABRIC_PERIOD_FS={period}']
    # DAM_CACHE_* limits (node_bridge.cpp), so one model covers every setting.
    common += ['-D', 'DAM_RUNTIME_KNOBS']
    if (args.cache_memory or args.l2_node) and design is not None and not os.environ.get('CACHE_CFG'):
        common += cache_flags(design, l2_bypass=args.l2_bypass)
    if args.cache_memory or args.l2_node:
        # The banked L2's per-bank rules (MSHR x way dynamic selects over line
        # vectors) outgrow the PMU fabric's unfolding budget. Every cache build
        # elaborates mkL2Subsystem, a synthesis boundary, whether or not the
        # node instantiates it. The last occurrence of each flag wins.
        common += ['-steps', '400000000', '-steps-max-intervals', '80']
    if inputs.get('phased_program'):
        common += ['-D', 'DAM_PHASED_CONFIG']
    if hierarchical:
        if design is not None and (partitioned_hier or args.composed_service == 'upper'):
            chip0 = design.chiplets()[0]
            physical_width, physical_height = chip0.width, chip0.height
        elif args.composed_service or lower:
            physical_width, physical_height = 2*args.physical_grid_n+1, 2*args.physical_grid_n+2
        else:
            physical_width, physical_height = width, height
        common += ['-D','HYBRID_HIERARCHICAL','-D',f'HYBRID_LOCAL_WIDTH={physical_width}',
                   '-D',f'HYBRID_LOCAL_HEIGHT={physical_height}']
    if args.composed_service:
        common += ['-D',f'DAM_MEMORY_CLIENTS={args.memory_clients}']
        if args.composed_service == 'memory':
            common += ['-D', 'RAMULATOR_IO', '-D', 'DAM_CREDIT_ONLY_MEMORY']
    if streaming_setup == '1':
        common += ['-D', 'HYBRID_STREAMING_SETUP']
    if pipeline_alus == '1':
        common += ['-D', 'PIPELINE_ALUS']
    if args.transport_mode == 'hybrid':
        common += ['-D', 'HYBRID_VC']
        if args.boundary_pipeline_latency > 1:
            extra_slots = (2 * args.boundary_pipeline_latency if streaming_setup == '1'
                           else 2 * args.boundary_pipeline_latency + 1)
            common += ['-D', f'HYBRID_BOUNDARY_EXTRA_SLOTS={extra_slots}']
    if args.composed_service:
        name='DamUpperNode' if args.composed_service=='upper' else 'DamMemoryNode'
        source=ROOT/(name+'.bsv');top='mk'+name
    elif args.l2_node:
        # No NODE_LAYOUT: the L2 derives nothing from a local tile map, and
        # asking for one would require a generated NodeLayout it has no use
        # for. L2MUX_NUM_PMU comes from CACHE_CHIP_NUM_PMU instead.
        per_node = max(memory_endpoints(n, io_pmu=design.mode == 'chiplet') for n in design.nodes())
        common += ['-D', 'USE_CACHE_MEMORY',
                   '-D', f'CACHE_CHIP_NUM_PMU={len(design.nodes()) * per_node}',
                   '-D', f'CACHE_PMUS_PER_NODE={per_node}',
                   '-D', f'CACHE_L2_CHANNELS={len(design.nodes())}',
                   '-D', f'CACHE_CHIP_HEIGHT={len(design.grid)}',
                   '-D', f'CACHE_CHIP_WIDTH={len(design.grid[0])}']
        if design.mode == 'non-chiplet':
            # The fabric nodes of one chip carry spill payloads, which size the
            # legacy envelope; every node of a run must share it.
            common += ['-D', 'OFFCHIP_EXTERNAL_POOL', '-D', 'DAM_L2_SPILL_ENVELOPE']
        source = ROOT / 'L2Node.bsv'
        top = 'mkDamL2Node'
    else:
        source = ROOT / 'NodeWorker.bsv'
        top = 'mkDamNode'
    if psg_tiles:
        common += ['-D', 'HYBRID_PSG_TILES']
    if os.environ.get('DAM_BSC_PROFILE'):
        common += ['-verbose', '-show-stats']
    par_bsv_raw = os.environ.get('DAM_PARALLEL_BSV')
    if par_bsv_raw is not None and par_bsv_raw not in ('0', '1'):
        parser.error('DAM_PARALLEL_BSV must be 0 or 1')
    parallel_bsv = (par_bsv_raw == '1') if par_bsv_raw is not None else (args.jobs > 1)
    if parallel_bsv:
        # Reuse make lightning's preprocessor-aware package dependency graph.
        # Each package owns its .bo and synthesized .ba outputs; dependencies
        # finish before consumers start. Keep the DAM hardware/compiler flags.
        dep_env = dict(os.environ,
                       PATH=str(Path(bsc).parent) + os.pathsep + os.environ.get('PATH', ''),
                       BSC_DEFS=shlex.join(common),
                       BSC_PATHS=shlex.join(['-p', common[common.index('-p') + 1]]))
        graph = build / 'bsv_deps.mk'
        with graph.open('w') as output:
            subprocess.run([sys.executable, str(ELASTICY / 'res/gen_bsv_deps.py'),
                            str(bsv), str(source), str(ROOT),
                            *map(str, source_roots), '--top', top],
                           cwd=build, env=dep_env, stdout=output, check=True)
        subprocess.run(['make', f'-j{args.jobs}', '-f', str(graph),
                        'BSC_CMD=' + shlex.join([bsc, *common, '-aggressive-conditions']),
                        'all'], cwd=build, env=dep_env, check=True)
    # Final freshness pass also repairs a missing synthesis artifact after an
    # interrupted package compile before entering simExpand/link.
    subprocess.run([bsc, *common, '-u', '-aggressive-conditions', '-g', top, str(source)],
                   cwd=build, check=True)
    obj = build / 'node_bridge.o'
    subprocess.run([compiler, '-std=c++17', '-O2', '-fPIC', '-DDAM_BLUESIM_FILE_PATHS', '-c',
                    str(ROOT / 'native/node_bridge.cpp'), '-o', str(obj)], check=True)
    memory_link = []
    if ramulator_root:
        memory_obj=build/'ramulator_io.o'
        subprocess.run([compiler,'-std=c++20','-O2','-fPIC','-DFMT_CONSTEVAL=',f'-DRAMIO_PAYLOAD_BITS={256*args.scalar_bits}',
            '-I'+str(ramulator_root/'src'),'-I'+str(ramulator_root/'ext/fmt/include'),
            '-c',str(ELASTICY/'sim/ramulator_io/ramulator_io.cpp'),'-o',str(memory_obj)],check=True)
        memory_link=['-L',str(ramulator_root),'-l','ramulator','-Xl','-Wl,-rpath,'+str(ramulator_root),str(memory_obj)]
    wrapper_dir = str(ELASTICY / 'sim/dam/build')
    env = dict(os.environ,
               PATH=wrapper_dir + os.pathsep + os.environ.get('PATH', ''),
               CXX='cxx_wrapper.py',
               DAM_CXX=compiler, DAM_BUILD_JOBS=str(args.jobs), DAM_LINK_MODE=args.link_mode)
    subprocess.run([bsc, *common, '-e', top, '-o', 'node',
                    '-parallel-sim-link', str(args.jobs), '-Xc++', f'-O{args.opt_level}', *memory_link, 'node_bridge.o'],
                   cwd=build, env=env, check=True)
    # BSC's generated shell launcher leaves $0.so and `basename $0` unquoted,
    # which breaks when the repository path contains spaces.
    launcher = build / 'node'
    launcher_text = launcher.read_text(errors='replace')
    launcher_text = (launcher_text
                     .replace('$BLUESPECDIR/tcllib/bluespec/bluesim.tcl', '"$BLUESPECDIR/tcllib/bluespec/bluesim.tcl"')
                     .replace(' $0.so ', ' "$0.so" ')
                     .replace('`basename $0`', '"$(basename "$0")"'))
    launcher.write_text(launcher_text)
    if darwin and launcher.is_file():
        # Replace bsc's #!/bin/sh wrapper with a native Mach-O launcher so macOS SIP
        # does not strip DYLD_INSERT_LIBRARIES=stackfix.dylib on /bin/sh exec.
        script_txt = launcher_text
        m_ct = re.search(r'--creation_time\s+(\d+)', script_txt)
        ct = m_ct.group(1) if m_ct else '0'
        bluedir = subprocess.check_output([bsc, '-print-flags'], text=True, stderr=subprocess.DEVNULL)
        m_bd = re.search(r'BLUESPECDIR\s*=\s*(\S+)', bluedir)
        bd = m_bd.group(1) if m_bd else str(Path(bsc).resolve().parent.parent / 'lib')
        core_bt = Path(bd).parent / 'bin' / 'core' / 'bluetcl'
        if not core_bt.is_file():
            for cand in [
                Path(bsc).resolve().parent / 'core' / 'bluetcl',
                Path(shutil.which('bluetcl') or '').resolve().parent / 'core' / 'bluetcl',
            ]:
                if cand.is_file():
                    core_bt = cand
                    if (cand.parent.parent.parent / 'lib' / 'tcllib' / 'bluespec' / 'bluesim.tcl').is_file():
                        bd = str(cand.parent.parent.parent / 'lib')
                    break
        tcl_script = f'{bd}/tcllib/bluespec/bluesim.tcl'
        dyld_path = f'{bd}/SAT:{bd}/VPI:{bd}/Bluesim:{bd}/bin/Darwin'
        launcher_c = build / 'node_launcher.c'
        launcher_c.write_text(
            '#include <stdio.h>\n#include <stdlib.h>\n#include <string.h>\n#include <unistd.h>\n'
            'int main(int argc, char **argv) {\n'
            f'    setenv("BLUESPECDIR", "{bd}", 0);\n'
            f'    setenv("DYLD_LIBRARY_PATH", "{dyld_path}", 0);\n'
            '    char so_path[4096];\n'
            '    snprintf(so_path, sizeof(so_path), "%s.so", argv[0]);\n'
            '    char **args = (char **)calloc((size_t)(argc + 10), sizeof(char *));\n'
            '    int k = 0;\n'
            f'    args[k++] = "{core_bt}";\n'
            f'    args[k++] = "{tcl_script}";\n'
            '    args[k++] = so_path;\n'
            f'    args[k++] = "{top}";\n'
            '    args[k++] = "--script_name";\n'
            '    args[k++] = "node";\n'
            '    args[k++] = "--creation_time";\n'
            f'    args[k++] = "{ct}";\n'
            '    for (int i = 1; i < argc; i++) args[k++] = argv[i];\n'
            '    args[k] = NULL;\n'
            f'    execv("{core_bt}", args);\n'
            '    perror("execv bluetcl");\n'
            '    return 127;\n}\n'
        )
        subprocess.run([compiler, '-O2', str(launcher_c), '-o', str(build / 'node.bin')], check=True)
        (build / 'node.sh').write_text(script_txt)
        (build / 'node.bin').replace(launcher)
    # Verify selection against compiled packages, before accepting the model.
    # A misspelled/ignored flag must never qualify a PMU as a cache model.
    if args.l2_node:
        required, forbidden = 'L2Banked.bo', 'BSV_PMU.bo'
    elif args.cache_memory:
        required, forbidden = 'CachePMU.bo', 'BSV_PMU.bo'
    else:
        required, forbidden = 'BSV_PMU.bo', 'CachePMU.bo'
    if not args.composed_service and (not (bsv / required).exists() or (bsv / forbidden).exists()):
        raise RuntimeError(f'compiled memory backend mismatch: require {required}, exclude {forbidden}')
    compiled = descriptor(build, helper)
    if (compiled['width'], compiled['height'], compiled['transport_mode'], compiled['grid_x'], compiled['grid_y'],
            compiled['spill_width'], compiled['spill_height']) != (
            width, height, inputs['transport_mode'], args.grid_x, args.grid_y, *spill):
        raise RuntimeError('compiled descriptor differs from requested hardware')
    if lower and compiled['lanes'] != lower['lanes']:
        raise RuntimeError('compiled lower lane count differs from checked layout')
    artifacts = [build / 'node', build / 'node.so', helper]
    for artifact in artifacts:
        if not artifact.is_file():
            raise SystemExit(f'build did not produce {artifact}')
    model = {**inputs, **compiled, 'config_bits': config_bits,
             'artifact_sha256': {p.name: sha256(p) for p in artifacts}}
    model['native_optimization_overrides'] = {p.name: json.loads(p.read_text())
        for p in build.rglob('*.native-overrides.json')}
    (build / 'model.json').write_text(json.dumps(model, indent=2) + '\n')
    print(json.dumps(model, indent=2))


if __name__ == '__main__':
    main()
