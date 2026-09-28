"""Route audit must follow barrier identity when packing renumbers groups."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'performance/packing/audit_routes.py'

class BarrierIdentityTest(unittest.TestCase):
    def test_renumbered_barrier_preserves_exact_input_volume(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            place, trace = root/'place', root/'trace'
            (place/'graph').mkdir(parents=True)
            trace.mkdir()
            def write(path, data):
                path.write_text(json.dumps(data))
            write(place/'placement_phases.json', ['phase.json'])
            write(place/'phase.json', {'final': {'groups': [
                {'id': 0, 'row': 0, 'col': 0},
                {'id': 5, 'row': 0, 'col': 1},
                {'id': 8, 'row': 0, 'col': 2}]}})
            write(place/'graph/bluesim_channel_map.json', {'edges': [
                {'src_gid':0,'dst_gid':5,'dst_pid':0,'channel_id':'ChannelID { id: 10 }'},
                {'src_gid':5,'dst_gid':8,'dst_pid':0,'channel_id':'ChannelID { id: 20 }'}]})
            (place/'graph_groups_by_phase.dot').write_text('g5 [label="g5\\nPM [Bufferize]"];\n')
            write(trace/'channel-counts.json', {'counts': {'1': {'Tile':7, 'End':1}}})
            write(trace/'df-graph.json', {'edges': [{'graph_edge':'ChannelID { id: 10 }','dam_ch':1}]})
            # Old packing called the same barrier group99, now it is group5.
            write(trace/'emitted-barrier-audit.json', [
                {'group':99,'graph_channel':10,'counts':{'Tile':7,'End':1}}])
            out = root/'result.json'
            subprocess.run([sys.executable,str(SCRIPT),str(place),str(trace),'--output',str(out)],check=True)
            result=json.loads(out.read_text())
            self.assertEqual(result['unmapped_channels'], [])
            self.assertEqual([r['tiles'] for r in result['phases'][0]['worst_directed_links']], [7,7])

if __name__ == '__main__': unittest.main()
