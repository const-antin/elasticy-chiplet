import tempfile,unittest
from pathlib import Path
from audit_prefetch_gaps import audit
class RequestDrainTail(unittest.TestCase):
 def trace(self,expected=1,active=0,pending=0,include_issue=True):
  c={'io_units':[{'node':0,'chiplet':0,'x':1,'y':0}], 'readers':[{'node':0,'x':1,'y':0,'file_id':1,'sid':2,'read_tiles':expected}]}
  text='''ASYNC_GROUP cc=10 x=1 y=0 load_sid=2 occupied=0 active=1 pending=1
ASYNC_ISSUE cc=10 file=1 sid=2 phase=1 active=1 pending=1 metadata=1 occupied=0 window=256 pre_request_ready=1 permitted=0
ASYNC_ISSUE cc=12 file=1 sid=2 phase=1 active=1 pending=1 metadata=1 occupied=0 window=256 pre_request_ready=1 permitted=1
[AR_TRACE CC:12 file_path_id:1 address:0 bits:64]
'''
  if include_issue:text+=f'ASYNC_ISSUE cc=13 file=1 sid=2 phase=1 active={active} pending={pending} metadata=1 occupied=2 window=256 pre_request_ready=0 permitted=0\n'
  text+='ASYNC_GROUP cc=18 x=1 y=0 load_sid=2 occupied=1 active=0 pending=0\n'
  with tempfile.TemporaryDirectory() as d:
   p=Path(d)/'worker.log';p.write_text(text);return audit(c,{0:p},10,20,0)
 def test_no_unissued_reads_while_responses_drain(self):
  r=self.trace();self.assertTrue(r['four_state_proof_pass']);u=r['units'][0]
  self.assertEqual(u['cycles'],dict(loading=1,no_read_credit=2,no_remaining_config=7,pmu_full=0,unexplained=0))
  self.assertEqual(u['post_issue_drain_cycles'],5)
 def test_unissued_expected_read_still_fails(self):
  r=self.trace(expected=2);self.assertFalse(r['four_state_proof_pass']);self.assertEqual(r['units'][0]['cycles']['unexplained'],7)
 def test_active_issue_after_expected_count_still_fails(self):
  r=self.trace(active=1,pending=1);self.assertFalse(r['four_state_proof_pass']);self.assertEqual(r['units'][0]['cycles']['unexplained'],7)
 def test_inconsistent_pending_flag_still_fails(self):
  self.assertFalse(self.trace(active=0,pending=1)['four_state_proof_pass'])
 def test_missing_end_of_issue_evidence_still_fails(self):
  self.assertFalse(self.trace(include_issue=False)['four_state_proof_pass'])
if __name__=='__main__':unittest.main()
