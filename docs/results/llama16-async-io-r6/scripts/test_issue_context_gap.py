import tempfile,unittest
from pathlib import Path
from audit_prefetch_gaps import audit
class IssueContextTest(unittest.TestCase):
 def run_trace(self,permitted=0,sid=2):
  contract={'io_units':[{'node':0,'chiplet':0,'x':1,'y':0,'read_files':[10,20]}],
   'readers':[{'node':0,'x':1,'y':0,'file_id':10,'sid':1,'read_tiles':1}, {'node':0,'x':1,'y':0,'file_id':20,'sid':2,'read_tiles':1}]}
  trace='''[AR_TRACE CC:1 file_path_id:10 address:0 bits:64]
ASYNC_GROUP cc=2 x=1 y=0 load_sid=1 out_sid=0 active=1 pending=1 started=1 occupied=1 closed=0 out_active=1 out_prefetched=0 want=1 grant=1
'''+f'ASYNC_ISSUE cc=2 file=20 sid={sid} phase=9 active=1 pending=1 metadata=1 occupied=1 window=256 pre_request_ready=1 permitted={permitted} grant_phase=1\n'+'''ASYNC_ISSUE cc=4 file=20 sid=2 phase=9 active=1 pending=1 metadata=1 occupied=1 window=256 pre_request_ready=1 permitted=1 grant_phase=9
[AR_TRACE CC:4 file_path_id:20 address:8 bits:64]
'''
  with tempfile.TemporaryDirectory() as d:
   p=Path(d)/'chip_0.log';p.write_text(trace);return audit(contract,{0:p},2,5,0)
 def test_issue_owner_ahead_of_store_owner(self):
  r=self.run_trace();self.assertTrue(r['four_state_proof_pass']);self.assertEqual(r['units'][0]['cycles']['no_read_credit'],2)
 def test_ready_permitted_gap_remains_failure(self):
  r=self.run_trace(1);self.assertFalse(r['four_state_proof_pass']);self.assertEqual(r['units'][0]['cycles']['unexplained'],2)
 def test_sid_file_conflict_rejected(self):
  with self.assertRaisesRegex(AssertionError,'issue SID/file mismatch'):self.run_trace(sid=3)
if __name__=='__main__':unittest.main()
