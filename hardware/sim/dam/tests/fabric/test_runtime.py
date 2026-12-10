"""End-to-end DAM epoch tests with process-isolated protocol-v5 peers."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent


class RuntimeTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.target = Path(os.environ.get('CARGO_TARGET_DIR', ROOT / 'runtime/target')).resolve()
        subprocess.run(['cargo', 'build', '--offline', '--locked', '--manifest-path', str(ROOT / 'runtime/Cargo.toml')],
                       env=dict(os.environ, CARGO_TARGET_DIR=str(cls.target)),
                       check=True, capture_output=True, timeout=120)

    def run_case(self, mode, grid_n=1, nx=2, ny=2, credits=1, period=1, max_cycles=80,
                 design_mode=None, offchip=None, spill=None, hybrid=False):
        with tempfile.TemporaryDirectory(prefix='fabric-runtime-') as temporary:
            directory = Path(temporary)
            model = directory / 'node'
            shutil.copy2(HERE / 'fake_node.py', model)
            model.chmod(0o755)
            width, height = 2 * grid_n + 1, 2 * grid_n + 2
            # v7 spill slices widen the legacy envelope past the transport
            # payloads; the hybrid envelope stays minimal.
            sw, sh = spill or (0, 0)
            planes = 10 if hybrid else 4
            transport = dict(transport_mode=1, data_words=43, data_bits=1364, control_bits=472,
                             data_vcs=4, data_depth=2, control_depth=2, skid_slots=4) if hybrid else \
                dict(transport_mode=0, data_words=35 if spill else 34, data_bits=1086,
                     control_bits=1086, data_vcs=0, data_depth=0, control_depth=0, skid_slots=0)
            (directory / 'model.json').write_text(json.dumps(dict(grid_n=grid_n, width=width,
                height=height, lanes=planes*(width+height)+12*(sw+sh), config_words=64,
                protocol_version=7 if spill else 6, grid_x=nx, grid_y=ny,
                spill_width=sw, spill_height=sh, **transport)))
            instructions = directory / 'instructions.hex'
            instructions.write_text('00000000\n')
            run_dir = directory / 'run'
            config = dict(grid_n=grid_n, grid_x=nx, grid_y=ny, model=str(model),
                          instructions=str(instructions), data_dir=str(directory), run_dir=str(run_dir),
                          max_cycles=max_cycles, epoch_cycles=16, quiet_cycles=8, credits=credits, period=period)
            if design_mode:
                # Node origins deliberately differ from the chip corner. Nodes are
                # left unlinked: these cases exercise topology and the chip-wide
                # off-chip pool, neither of which carries mesh traffic.
                config.update(design_mode=design_mode, links=[], nodes=[
                    dict(model=str(model), x=3 + i * width, y=4, width=width, height=height)
                    for i in range(nx * ny)])
            if spill:
                # A row of nodes: each spill plane pairs right[p] with left[p].
                transport, plane = planes * (width + height), 2 * (sw + sh)
                for i, node in enumerate(config['nodes']):
                    node.update(spill_origin=[i * sw, 0],
                                spill_peers=(1 if i else 0) | (2 if i + 1 < nx else 0))
                for i in range(nx - 1):
                    for k in range(6):
                        base = transport + k * plane
                        for p in range(sh):
                            config['links'] += [[i, base + sh + p, i + 1, base + p],
                                                [i + 1, base + p, i, base + sh + p]]
            if offchip:
                config.update(offchip)
            config_path = directory / 'config.json'
            config_path.write_text(json.dumps(config))
            result = subprocess.run([self.target / 'debug/elasticy-dam', 'fabric', config_path],
                                    capture_output=True, text=True, timeout=15,
                                    env=dict(os.environ, FABRIC_FAKE_MODE=mode, DAM_NODE_TIMEOUT_SECS='3'))
            logs = [path.read_text() for path in run_dir.glob('chip_*.log')]
            if design_mode:
                expected = '(0, 0)' if design_mode == 'non-chiplet' else '(3, 4)'
                self.assertIn(f'TOPOLOGY node=(3, 4) corner={expected}', ''.join(logs))
            pids = [int(pid) for log in logs for pid in re.findall(r'FAKE_NODE_PID=(\d+)', log)]
            self.assertEqual(len(pids), nx*ny, result.stderr)
            for pid in pids:
                with self.assertRaises(ProcessLookupError, msg=f'leaked worker {pid}'):
                    os.kill(pid, 0)
            if mode in ('success', 'offchip_saturate', 'spill_traffic', 'spill_refuse') or \
                    (mode == 'traffic' and credits > 0):
                self.assertEqual(result.returncode, 0, result.stderr)
                report = json.loads((run_dir / 'report.json').read_text())
                self.assertEqual(report['grid_n'], grid_n)
                self.assertEqual(report['start_cycle'], max(9, 8*nx*ny+1))
                if mode in ('success', 'offchip_saturate'):
                    self.assertEqual(report['global_done_cycle'], report['start_cycle']+1)
                elif mode in ('spill_traffic', 'spill_refuse'):
                    # Spill lanes count as boundary traffic but are never throttled.
                    self.assertEqual(report['boundary_transfers'], 40)
                    self.assertEqual(report['spill_transfers'], 40)
                    self.assertEqual(report['nodes'][1]['received'], 40)
                    if mode == 'spill_traffic':
                        self.assertEqual(report['nodes'][0]['full_port_cycles'], 0)
                    self.assertIn('FAKE_NODE_RECEIVED=40', ''.join(logs))
                else:
                    self.assertEqual(report['boundary_transfers'], 40)
                    self.assertEqual(report['nodes'][1]['received'], 40)
                    self.assertGreater(report['nodes'][0]['full_port_cycles'], 0)
                    self.assertGreater(report['execution_cycles'], 40 * period)
                    self.assertIn('FAKE_NODE_RECEIVED=40', ''.join(logs))
                self.assertEqual(report['simulated_cycles'] % 16, 0)
                self.assertGreaterEqual(report['observed_quiet_cycles'], 8)
                self.assertEqual(len(report['nodes']), nx*ny)
                self.assertIn('Chiplet test complete', (run_dir / 'completion.log').read_text())
                return report, ''.join(logs)
            else:
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertFalse((run_dir / 'completion.log').exists())
                self.assertFalse((run_dir / 'report.json').exists())
                if mode == 'never_done' or (mode == 'traffic' and credits == 0):
                    self.assertIn(f'did not complete within {max_cycles} cycles', result.stderr)
                if mode == 'fail_one':
                    self.assertIn('FAKE_NODE_FAILURE', ''.join(logs))
                if mode == 'error_log':
                    self.assertIn('intentional hardware error', result.stderr)

    def test_offchip_pool_is_shared_and_saturates_at_the_configured_rate(self):
        # GH #49: two readers per node that ask in every round, so demand always
        # exceeds supply and the achieved rate is exactly the pool's rate. It
        # must stay there as nodes are added, rather than scaling with them.
        for nodes, refill, period in [(1, 1, 1), (2, 1, 1), (2, 2, 1), (4, 1, 4)]:
            with self.subTest(nodes=nodes, refill=refill, period=period):
                report, logs = self.run_case(
                    'offchip_saturate', nx=nodes, ny=1, max_cycles=400, design_mode='non-chiplet',
                    offchip=dict(offchip_read_refill=refill, offchip_write_refill=1,
                                 offchip_refill_period=period))
                counters = [tuple(map(int, line.split()))
                            for line in re.findall(r'FAKE_NODE_OFFCHIP=(.*)', logs)]
                self.assertEqual(len(counters), nodes)
                rounds = report['offchip_pool_cycles']
                self.assertGreater(rounds, 20, 'too few rounds to measure a rate')
                # Everyone asks in every round, so the bucket empties whenever
                # it refills: the chip hands out its whole budget and no more.
                budget = refill * -(-rounds // period)
                self.assertEqual(report['offchip_read_grants'], budget,
                                 'achieved read rate is not the configured rate')
                self.assertEqual(report['offchip_write_grants'], -(-rounds // period))
                delivered = sum(reads for reads, _, _ in counters)
                self.assertGreaterEqual(delivered, budget - nodes,
                                        'nodes did not receive the grants the pool issued')
                self.assertLessEqual(delivered, budget)
                self.assertTrue(all(reads > 0 for reads, _, _ in counters),
                                f'a node was starved: {counters}')

    def test_v7_spill_lanes_link_one_chip_nodes(self):
        report, logs = self.run_case('spill_traffic', nx=2, ny=1, max_cycles=200,
                                     design_mode='non-chiplet', credits=0, spill=(3, 2))
        self.assertIn('SPILL origin=(0, 0) peers=2', logs)
        self.assertIn('SPILL origin=(3, 0) peers=1', logs)

    def test_refused_spill_flits_stay_queued_under_both_transports(self):
        # Hybrid transport lanes are credit-backed and always accepted; spill
        # lanes are not, so a refused flit must be offered again, not dropped.
        for hybrid in (False, True):
            with self.subTest(hybrid=hybrid):
                _, logs = self.run_case('spill_refuse', nx=2, ny=1, max_cycles=400,
                                        design_mode='non-chiplet', credits=0, spill=(3, 2), hybrid=hybrid)
                self.assertIn('FAKE_NODE_REFUSED=40', logs)

    def test_planned_chip_corner_is_independent_of_node_origin(self):
        self.run_case('success', nx=1, ny=1, design_mode='non-chiplet')
        self.run_case('success', nx=1, ny=1, design_mode='chiplet')

    def test_stops_collectively_after_quiet_epoch(self):
        self.run_case('success')

    def test_more_than_64_lanes_in_actual_dam_contexts(self):
        self.run_case('success', grid_n=4, nx=2, ny=1)

    def test_bandwidth_drains_actual_depth20_channels_in_order(self):
        self.run_case('traffic', nx=2, ny=1, period=4, max_cycles=400)

    def test_zero_bandwidth_does_not_claim_queued_traffic_complete(self):
        self.run_case('traffic', nx=2, ny=1, credits=0)

    def test_cycle_cap_is_failure(self):
        self.run_case('never_done')

    def test_failed_peer_does_not_deadlock_epoch_or_leak_processes(self):
        self.run_case('fail_one')

    def test_successful_exit_does_not_hide_hardware_error(self):
        self.run_case('error_log')


if __name__ == '__main__':
    unittest.main()
