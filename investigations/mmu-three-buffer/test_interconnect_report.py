import json
from pathlib import Path
import tempfile
import unittest

from interconnect_report import summarize


class InterconnectReportTest(unittest.TestCase):
    def test_fifo_matching_and_denominator(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)
            (path/'report.json').write_text(json.dumps(dict(execution_cycles=5, nodes=[dict(
                index=0, simulated_cycles=11, full_port_cycles=5, sent=4, received=4)])))
            (path/'runtime-config.json').write_text(json.dumps(dict(links=[[0,0,1,0],[0,1,1,1]])))
            (path/'design.json').write_text(json.dumps(dict(partition=dict(col_widths=[2,2], row_heights=[2]))))
            lines = []
            for cc, direction, port in [(2,'CU -> VC Interconnect',0), (3,'CU -> VC Interconnect',0),
                                        (5,'VC Interconnect -> CU',2),(8,'VC Interconnect -> CU',2)]:
                lines.append(f'[CC: {cc}] {direction} [Port {port}] (1, 1) to (2, 1): Flit: Tag_Tile 5')
            lines.append('[IC_STATS CC:256] OUTPUT 1 1 2 STARVED:5 DELIVERED:2 CONS_STALL:7 CRED_STALL:9')
            (path/'chip_0.log').write_text('\n'.join(lines))
            result = summarize(path, path/'design.json')
            self.assertEqual(result['seam'][0]['denominator_port_cycles'], 20)
            self.assertEqual(result['seam'][0]['unavailable_fraction'], .25)
            stream = result['endpoint_streams'][0]
            self.assertEqual(stream['matched'], 2)
            self.assertEqual(stream['latency_mean'], 4)
            self.assertEqual(stream['latency_min'], 3)
            self.assertEqual(stream['latency_max'], 5)
            self.assertTrue(stream['crosses_seam'])
            self.assertEqual(result['ic_output_snapshots'][0]['consumer_stall'], 7)
            self.assertEqual(result['ic_output_snapshots'][0]['credit_stall'], 9)

    def test_missing_telemetry_is_unknown(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)
            (path/'report.json').write_text(json.dumps(dict(nodes=[dict(index=0, simulated_cycles=20, full_port_cycles=0)])))
            result = summarize(path)
            self.assertIsNone(result['seam'][0]['unavailable_fraction'])
            self.assertFalse(result['endpoint_trace_available'])
            self.assertEqual(result['ic_output_snapshots'], [])

    def test_truncated_trace_and_control(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)
            (path/'chip_0.log').write_text(
                '[CC: 2] VC Interconnect -> CU [Port 0] (1, 1) to (2, 1): Flit: Tag_EndToken\n'
                '[CC: 3] CU -> VC Interconnect [Port 0] (1, 1) to (2, 1)\n')
            result = summarize(path)
            self.assertEqual(result['endpoint_counts']['received_end_token'], 1)
            streams = {s['kind']: s for s in result['endpoint_streams']}
            self.assertEqual(streams['end_token']['unmatched_receives'], 1)
            self.assertIsNone(streams['unknown']['unmatched_sends'])
            self.assertIsNone(streams['unknown']['latency_mean'])


if __name__ == '__main__':
    unittest.main()
