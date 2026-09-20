#!/usr/bin/env python3
"""Compile and execute the synthesizable hybrid source/credit protocol probe."""
import os
import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    fixture_group = parser.add_mutually_exclusive_group()
    fixture_group.add_argument('--source-port', action='store_true')
    fixture_group.add_argument('--allocation', action='store_true')
    fixture_group.add_argument('--allocation-oversized', action='store_true')
    fixture_group.add_argument('--control', action='store_true')
    fixture_group.add_argument('--boundary', action='store_true')
    fixture_group.add_argument('--registered-boundary', action='store_true')
    fixture_group.add_argument('--source-endpoint', action='store_true')
    fixture_group.add_argument('--node', action='store_true')
    fixture_group.add_argument('--destination-endpoint', action='store_true')
    fixture_group.add_argument('--transport-node', action='store_true')
    fixture_group.add_argument('--transport-mesh', action='store_true')
    fixture_group.add_argument('--hybrid-bridge', action='store_true')
    parser.add_argument('--define', action='append', default=[])
    parser.add_argument('--bsc-contrib', type=Path)
    parser.add_argument('--build-dir', type=Path)
    parser.add_argument('--top', help='Select a module in HybridVCProtocolProbe.bsv')
    parser.add_argument('--compile-timeout', type=float, default=180)
    parser.add_argument('--sim-arg', action='append', default=[])
    parser.add_argument('--mesh-seeds', action='store_true', help='Run eight reproducible consumer-stall seeds after the transport-mesh check')
    parser.add_argument('--expect-diagnostic', help='Expected simulation rejection instead of a PASS verdict')
    args = parser.parse_args()
    if args.mesh_seeds and not args.transport_mesh:
        parser.error('--mesh-seeds requires --transport-mesh')
    root = Path(__file__).resolve().parents[1]
    bsc = shutil.which('bsc')
    if not bsc:
        raise SystemExit('bsc is required')

    def fail(message, output, log):
        tail = '\n'.join(output.splitlines()[-60:])[-12000:]
        raise SystemExit(f'{message}\nFull log: {log}\n{tail}')

    def run(out, selected_top=None, sim_args=(), diagnostic=None):
        out.mkdir(parents=True, exist_ok=True)
        directory = str(out)
        paths = {str(p.parent) for p in (root / 'elasticy/src').rglob('*.bsv')}
        if args.bsc_contrib:
            paths.update(str(p.parent) for p in args.bsc_contrib.rglob('*.bsv'))
        common = [bsc, '+RTS', '-K256M', '-RTS', '-sim', '-cpp', '-Xcpp', '-Wno-invalid-pp-token',
                  '-aggressive-conditions', '-show-schedule', '-show-elab-progress', '-bdir', directory,
                  '-simdir', directory, '-info-dir', directory,
                  '-p', '+:' + ':'.join(sorted(paths))]
        for define in args.define:
            common += ['-D', define]
        name = ('HybridHandshakeBridgeProbe' if args.hybrid_bridge else
                'HybridVCTransportMeshProbe' if args.transport_mesh else
                'HybridVCTransportNodeProbe' if args.transport_node else
                'HybridVCDestinationEndpointProbe' if args.destination_endpoint else
                'HybridVCNodeProbe' if args.node else
                'HybridVCSourceEndpointProbe' if args.source_endpoint else
                'HybridVCRegisteredBoundaryProbe' if args.registered_boundary else
                'HybridVCBoundaryProbe' if args.boundary else
                'HybridVCControlProbe' if args.control else
                'HybridVCAllocationProbe' if args.allocation else
                'SourcePortCreditProbe' if args.source_port else 'HybridVCProtocolProbe')
        verdict = ('PASS hybrid original handshake bridge' if args.hybrid_bridge else
                   'PASS hybrid routed fallback promotion and close' if args.transport_mesh else
                   'PASS hybrid four-port transport node' if args.transport_node else
                   'PASS hybrid destination endpoint lifecycle' if args.destination_endpoint else
                   'PASS hybrid node routed setup data cleanup' if args.node else
                   'PASS hybrid source endpoint lifecycle' if args.source_endpoint else
                   'PASS mkHybridVCRegisteredBoundaryProbe' if args.registered_boundary else
                   'PASS hybrid boundary reserved staging' if args.boundary else
                   'PASS hybrid isolated control classes and four endpoint ports' if args.control else
                   'PASS hybrid allocation ownership and local queue' if args.allocation else
                   'PASS independent source port credit addressing' if args.source_port else
                   'PASS hybrid source lifecycle and local credits')
        fixture = root / f'tests/fixtures/vc_transport/{name}.bsv'
        top = selected_top or 'mk' + name
        if selected_top and selected_top != 'mk' + name:
            verdict = 'PASS ' + selected_top
        def command(label, argv, timeout, expected=None):
            (out / (label + '.command')).write_text('\n'.join(argv) + '\n')
            log = out / (label + '.log')
            try:
                with log.open('w') as stream:
                    result = subprocess.run(argv, cwd=out, env=dict(os.environ, LC_ALL='C'),
                                            stdout=stream, stderr=subprocess.STDOUT,
                                            text=True, timeout=timeout)
            except subprocess.TimeoutExpired:
                with log.open('a') as stream:
                    stream.write(f'\nTIMEOUT {label} after {timeout}s\n')
                fail(f'{label} timed out', log.read_text(), log)
            output = log.read_text()
            if result.returncode:
                fail(f'{label} exited {result.returncode}', output, log)
            if expected:
                if (expected not in output or any(word in output for word in ('PASS', 'FAIL', 'TIMEOUT')) or
                    any('FATAL' in line and expected not in line for line in output.splitlines())):
                    fail('missing expected diagnostic', output, log)
            elif any(word in output for word in ('FAIL', 'FATAL', 'TIMEOUT')):
                fail(f'{label} reported failure', output, log)
            return output
        command('compile', common + ['-u', '-g', top, str(fixture)], args.compile_timeout)
        command('link', common + ['-e', top, '-o', str(out / 'probe')], args.compile_timeout)
        output = command('simulate', [str(out / 'probe'), *sim_args], 60, diagnostic)
        if not diagnostic and verdict not in output:
            fail('missing verdict', output, out / 'simulate.log')
        if diagnostic:
            print(f'PASS {top} rejected {" ".join(sim_args)}')
        else:
            print(output.strip())
        if args.mesh_seeds:
            for seed in range(8):
                seed_args = ['+random-stalls'] + [f'+seed-bit{bit}' for bit in range(3) if seed & (1 << bit)]
                seeded = command(f'simulate-seed{seed}', [str(out / 'probe'), *seed_args], 60)
                if verdict not in seeded or f'RANDOM_STALL_SEED {seed}' not in seeded:
                    fail('missing seeded mesh verdict', seeded, out / f'simulate-seed{seed}.log')
                print(seeded.strip())

    def reject_oversized_allocation(out):
        out.mkdir(parents=True, exist_ok=True)
        directory = str(out)
        paths = {str(p.parent) for p in (root / 'elasticy/src').rglob('*.bsv')}
        if args.bsc_contrib:
            paths.update(str(p.parent) for p in args.bsc_contrib.rglob('*.bsv'))
        command = [bsc, '-sim', '-cpp', '-Xcpp', '-Wno-invalid-pp-token',
                   '-aggressive-conditions', '-show-schedule', '-show-elab-progress',
                   '-bdir', directory, '-simdir', directory, '-info-dir', directory,
                   '-p', '+:' + ':'.join(sorted(paths))]
        for define in args.define:
            command += ['-D', define]
        fixture = root / 'tests/fixtures/vc_transport/HybridVCAllocationOversizedProbe.bsv'
        command += ['-u', '-g', 'mkHybridVCAllocationOversizedProbe', str(fixture)]
        (out / 'compile.command').write_text('\n'.join(command) + '\n')
        log = out / 'compile.log'
        try:
            with log.open('w') as stream:
                result = subprocess.run(command, cwd=out, env=dict(os.environ, LC_ALL='C'),
                                        stdout=stream, stderr=subprocess.STDOUT,
                                        text=True, timeout=args.compile_timeout)
        except subprocess.TimeoutExpired:
            with log.open('a') as stream:
                stream.write(f'\nTIMEOUT compile after {args.compile_timeout}s\n')
            fail('oversized allocation compilation timed out', log.read_text(), log)
        output = log.read_text()
        if result.returncode == 0:
            fail('oversized allocation unexpectedly compiled', output, log)
        if ('HybridVCAllocationOversizedProbe.bsv' not in output or
                'provisos for this expression could not be resolved' not in output):
            fail('oversized allocation failed for an unrelated reason', output, log)
        print('PASS oversized hybrid allocation rejected at elaboration')

    def run_selected(out):
        if args.allocation_oversized:
            reject_oversized_allocation(out)
            return
        run(out, args.top, args.sim_arg, args.expect_diagnostic)
        if args.source_endpoint and not args.top and not args.expect_diagnostic:
            for suffix in ('Race', 'Busy', 'Grant'):
                run(out / suffix, 'mkHybridVCSourceEndpoint' + suffix + 'Probe')
            return
        if args.top or args.source_port or args.allocation or args.control or args.boundary or args.registered_boundary or args.source_endpoint or args.node or args.destination_endpoint or args.transport_node or args.transport_mesh or args.hybrid_bridge or args.expect_diagnostic:
            return
        for suffix in ('Management', 'ArrivalManagement', 'EarlyGrant', 'SourceIdentity',
                       'DestinationIdentity', 'Throughput'):
            top = 'mkHybridVC' + suffix + 'Probe'
            run(out / suffix, top)
        for case, diagnostic in (('invalid-fence', 'FATAL inconsistent hybrid fence'),
                                 ('invalid-close', 'FATAL inconsistent hybrid close'),
                                 ('invalid-independent-fence', 'FATAL inconsistent hybrid fence'),
                                 ('invalid-independent-close', 'FATAL inconsistent hybrid close')):
            run(out / case, 'mkHybridVCArrivalManagementProbe', ['+' + case], diagnostic)
        for case in ('invalid-arrival', 'invalid-epoch', 'invalid-generation'):
            run(out / case, 'mkHybridVCDestinationIdentityProbe', ['+' + case],
                'FATAL hybrid stale, reordered or unadmitted arrival')

    if args.build_dir:
        run_selected(args.build_dir.resolve())
    else:
        with tempfile.TemporaryDirectory(prefix='hybrid-vc-protocol-') as directory:
            run_selected(Path(directory))


if __name__ == '__main__':
    main()
