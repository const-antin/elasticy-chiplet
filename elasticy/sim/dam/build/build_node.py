#!/usr/bin/env python3
"""Build a runtime-positioned Bluesim node with a checked v7 descriptor."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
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
PROTOCOL = 7
HELLO_WORDS = 18
sys.path.insert(0, str(DESIGNS))


def system_source_slots(design):
    """Four physical source ports per instantiated resource; Rsv has none."""
    return 4 * sum(sum(node.counts().values()) for node in design.nodes())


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
            server.settimeout(60)
            preload = 'DYLD_INSERT_LIBRARIES' if platform.system() == 'Darwin' else 'LD_PRELOAD'
            env = dict(os.environ, DAM_NODE_SOCKET=str(path))
            env[preload] = str(helper) + (':' + env[preload] if env.get(preload) else '')
            with (build/'abi-probe.log').open('w') as log:
                process = subprocess.Popen([str(build/'node')], cwd=temporary, env=env, stdout=log, stderr=subprocess.STDOUT)
                try:
                    conn, _ = server.accept()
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
    parser.add_argument('--node-class', help='which node class of --design to compile; '
                                             'required when the design has more than one')
    parser.add_argument('--grid-x', type=int, default=2)
    parser.add_argument('--grid-y', type=int, default=2)
    parser.add_argument('--transport-mode', choices=('legacy', 'hybrid'), default='legacy')
    parser.add_argument('--build-dir', type=Path, required=True)
    parser.add_argument('--opt-level', type=int, choices=range(4), default=2)
    parser.add_argument('--scalar-bits', type=int, choices=(1, 4), default=1)
    parser.add_argument('--link-mode', choices=('ordinary', 'symbolic'), default='ordinary')
    parser.add_argument('--jobs', type=int, default=os.cpu_count() or 1)
    args = parser.parse_args()
    if args.grid_n is not None and not 1 <= args.grid_n <= 31:
        parser.error('--grid-n must be 1..31 (local geometry must fit 64x64)')
    if args.node_class and not args.design:
        parser.error('--node-class only applies to --design')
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
        if args.node_class:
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
    elif args.grid_x < 1 or args.grid_y < 1 or args.grid_x*(2*args.grid_n+1) > 64 or args.grid_y*(2*args.grid_n+2) > 64:
        parser.error('compiled global topology must fit 64x64')
    width, height = (node.width, node.height) if node else (2*args.grid_n+1, 2*args.grid_n+2)
    # Spill lanes join one chip's node slices; hybrid transport does not carry them.
    spill = design.spill_size(node) if design and args.transport_mode == 'legacy' else (0, 0)
    if (10 if args.transport_mode == 'hybrid' else 4)*(width+height) + 12*sum(spill) > 1024:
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
    inputs = {'scalar_bits': args.scalar_bits, 'link_mode': args.link_mode, 'cxx': compiler, 'jobs': args.jobs, 'grid_n': args.grid_n, 'opt_level': args.opt_level,
              'protocol_version': PROTOCOL, 'config_bits': config_bits, 'bsc': str(Path(bsc).resolve()),
              'architecture': platform.machine(),
              'transport_mode': int(args.transport_mode == 'hybrid'),
              'grid_x': args.grid_x, 'grid_y': args.grid_y,
              'design': design.name if design else None,
              'design_fingerprint': design.fingerprint() if design else None,
              'design_mode': design.mode if design else None,
              'node_class': node.class_key() if node else None}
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
    if design is not None:
        import emit_bsv
        layout_dir = build / 'layout'
        layout_dir.mkdir(exist_ok=True)
        (layout_dir / 'NodeLayout.bsv').write_text(emit_bsv.emit(design, node))
        source_roots.append(layout_dir)
        layout_flags = ['-D', 'NODE_LAYOUT']
        if design.mode == 'non-chiplet':
            # One chip has one off-chip interface: the driver arbitrates a
            # single credit pool instead of every node owning a bucket (GH #49).
            # Separate chiplets legitimately have one pool each, so they keep
            # the in-node arbiter.
            layout_flags += ['-D', 'OFFCHIP_EXTERNAL_POOL']
    # Never add old chiplet build directories to the import path: their .bo
    # artifacts may have been compiled for a different GRID_N.
    paths = sorted({str(p.parent) for tree in source_roots for p in tree.rglob('*.bsv')})
    # Larger GRID_N multiplies per-unit elaboration (12 IO units at GRID_N=4 vs 3
    # at GRID_N=1), and the id->filename table in PathForId elaborates at every
    # use site, so the default 1M unfolding budget is not enough past GRID_N=1.
    common = ['+RTS', '-K3G', '-RTS', '-sim', '-bdir', str(bsv), '-simdir', str(cxx),
              '-steps', '20000000', '-steps-warn-interval', '5000000',
              '-info-dir', str(bsv), '-cpp', '-Xcpp', '-Wno-invalid-pp-token',
              '-D', f'SIM_SCALAR_BITS={args.scalar_bits}', '-D', f'DAM_CONFIG_BITS={config_bits}',
              '-D', 'CHIPLET_SYSTEM', '-D', f'CHIPLET_GRID_N={args.grid_n or 1}',
              '-D', f'CHIPLET_GRID_X={args.grid_x}', '-D', f'CHIPLET_GRID_Y={args.grid_y}', *layout_flags,
              '-p', ':'.join(['+', str(ROOT), *paths])]
    if args.transport_mode == 'hybrid':
        common += ['-D', 'HYBRID_VC']
        if design is not None:
            common += ['-D', f'HYBRID_SYSTEM_SOURCE_SLOTS={system_source_slots(design)}']
    source = ROOT / 'NodeWorker.bsv'
    top = 'mkDamNode'
    # Let BSC follow preprocessed imports. The regex dependency generator also
    # follows inactive HYBRID_VC branches and compiles unnecessary modules.
    subprocess.run([bsc, *common, '-u', '-aggressive-conditions', '-g', top, str(source)],
                   cwd=build, check=True)
    obj = build / 'node_bridge.o'
    subprocess.run([compiler, '-std=c++17', '-O2', '-fPIC', '-c',
                    str(ROOT / 'native/node_bridge.cpp'), '-o', str(obj)], check=True)
    env = dict(os.environ, CXX=str(ELASTICY / 'sim/dam/build/cxx_wrapper.py'),
               DAM_CXX=compiler, DAM_BUILD_JOBS=str(args.jobs), DAM_LINK_MODE=args.link_mode)
    subprocess.run([bsc, *common, '-e', top, '-o', str(build / 'node'),
                    '-parallel-sim-link', str(args.jobs), '-Xc++', f'-O{args.opt_level}', str(obj)],
                   cwd=build, env=env, check=True)
    compiled = descriptor(build, helper)
    if (compiled['width'], compiled['height'], compiled['transport_mode'], compiled['grid_x'], compiled['grid_y'],
            compiled['spill_width'], compiled['spill_height']) != (
            width, height, inputs['transport_mode'], args.grid_x, args.grid_y, *spill):
        raise RuntimeError('compiled descriptor differs from requested hardware')
    artifacts = [build / 'node', build / 'node.so', helper]
    for artifact in artifacts:
        if not artifact.is_file():
            raise SystemExit(f'build did not produce {artifact}')
    model = {**inputs, **compiled, 'config_bits': config_bits,
             'artifact_sha256': {p.name: sha256(p) for p in artifacts}}
    (build / 'model.json').write_text(json.dumps(model, indent=2) + '\n')
    print(json.dumps(model, indent=2))


if __name__ == '__main__':
    main()
