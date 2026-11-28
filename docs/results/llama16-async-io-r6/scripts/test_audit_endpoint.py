import unittest,tempfile,copy
from pathlib import Path
from audit_endpoint import audit
class EndpointAudit(unittest.TestCase):
 def setUp(self):
  self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup);self.path=Path(self.tmp.name)/'chip_0.log'
  self.contract=dict(readers=[dict(file_id=1,node=0,chiplet=0,phase_id=1,read_tiles=2)],writers=[dict(file_id=2,node=0,final_output=True,expected_data_events=1,expected_end_events=1)],final_output_files=[2],phases=[dict(id=1,name='qkv')])
  self.report=dict(start_cycle=10,global_done_cycle=105,observed_quiet_cycles=256)
  self.lines=['[AR_TRACE CC:12 file_path_id:1 address:0 bits:256]','[AR_TRACE CC:13 file_path_id:1 address:32 bits:256]','[AW_TRACE CC:100 file_path_id:2 tensor_shape:1,0,0,0,0,0,0,0 st:1 end:0]','[AW_END CC:101 file_path_id:2 tensor_shape:1,0,0,0,0,0,0,0 st:0 end:1]']
 def run_audit(self,lines=None,node=0,offset=1):
  self.path.write_text('\n'.join(self.lines if lines is None else lines)+'\n');return audit(self.contract,self.report,{node:self.path},offset,32)
 def test_end_not_global_idle_or_quiet(self):
  r=self.run_audit();self.assertEqual(r['start_to_final_output_end_cycles'],90);self.assertEqual(r['post_output_idle_cycles'],5);self.assertAlmostEqual(r['aggregate_read_mbu_percent'],100*2/(16*90));self.assertEqual(r['phase_bins'][2]['cycles'],26);self.assertEqual(sum(sum(x['reads_by_phase'].values()) for x in r['phase_bins']),2)
 def test_missing_end(self):
  with self.assertRaisesRegex(AssertionError,'End coverage'):self.run_audit(self.lines[:-1])
 def test_duplicate_end(self):
  with self.assertRaisesRegex(AssertionError,'End coverage'):self.run_audit(self.lines+[self.lines[-1]])
 def test_wrong_node(self):
  with self.assertRaisesRegex(AssertionError,'wrong physical node'):self.run_audit(node=1)
 def test_credit_burst(self):
  lines=self.lines.copy();lines[1]=lines[1].replace('CC:13','CC:12')
  with self.assertRaisesRegex(AssertionError,'more than one read credit'):self.run_audit(lines)
 def test_missing_read(self):
  with self.assertRaisesRegex(AssertionError,'read count'):self.run_audit(self.lines[1:])
 def test_wrong_clock_offset(self):
  with self.assertRaisesRegex(AssertionError,'read before start'):self.run_audit(offset=20)
 def test_incomplete_final_selection(self):
  self.contract['writers'].append(dict(file_id=3,node=0,final_output=True,expected_data_events=1,expected_end_events=1))
  with self.assertRaises(AssertionError):self.run_audit(self.lines+[self.lines[-2].replace('file_path_id:2','file_path_id:3'),self.lines[-1].replace('file_path_id:2','file_path_id:3')])
if __name__=='__main__':unittest.main()
