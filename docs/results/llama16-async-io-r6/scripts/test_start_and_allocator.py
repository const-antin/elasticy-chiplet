import unittest,tempfile
from pathlib import Path
from audit_prefetch_gaps import audit
class ObservedStart(unittest.TestCase):
 def run_case(self,start_record='',allocator_record=''):
  c={'io_units':[dict(node=0,chiplet=0,x=1,y=0,sram_x=0,sram_y=2)],'readers':[dict(file_id=37,node=0,chiplet=0,x=1,y=0,sid=4,read_tiles=200)]}
  lines=start_record+'\n'+allocator_record+'\n'+'''ASYNC_GROUP cc=102 x=1 y=0 load_sid=4 out_sid=0 active=1 pending=1 started=1 occupied=1008 closed=0 out_active=1 out_prefetched=0 want=0 grant=0
ASYNC_SRAM cc=102 x=0 y=2 write=1008 issue=0 released=0 mapped=3fffffffffffffffffffffffffffffff free_sets=0 sets=128 setup=0 closed=0
ASYNC_ISSUE cc=102 file=37 sid=4 phase=9 active=1 pending=1 metadata=1 occupied=256 window=256 pre_request_ready=0 permitted=0 grant_phase=255
'''
  with tempfile.TemporaryDirectory() as d:
   p=Path(d)/'log';p.write_text(lines);return audit(c,{0:p},100,103,1)['units'][0]
 def start(self,**changes):
  d=dict(cc=101,file=37,sid=4,phase=9,pending=1,running=0,request_ready=0,permitted=0,grant_phase=255);d.update(changes)
  return 'ASYNC_ISSUE_START '+' '.join(f'{k}={v}' for k,v in d.items())
 def test_explicit_start_without_grant_only_accounts_one_cycle(self):
  u=self.run_case(self.start());self.assertEqual(u['cycles']['no_read_credit'],1);self.assertEqual(u['cycles']['unexplained'],2)
 def test_no_record_is_not_inferred_from_next_cycle(self):
  self.assertEqual(self.run_case()['cycles']['unexplained'],3)
 def test_start_with_matching_grant_is_not_no_credit(self):
  self.assertEqual(self.run_case(self.start(permitted=1))['cycles']['no_read_credit'],0)
 def test_wrong_start_cycle_cannot_fill_missing_observation(self):
  self.assertEqual(self.run_case(self.start(cc=102))['cycles']['no_read_credit'],0)
 def test_not_pending_or_ready_is_not_accepted_as_start_state(self):
  for changes in [dict(pending=0),dict(running=1),dict(request_ready=1)]:
   self.assertEqual(self.run_case(self.start(**changes))['cycles']['no_read_credit'],0)
 def test_wrong_identity_is_rejected(self):
  with self.assertRaises(AssertionError):self.run_case(self.start(sid=3))
 def test_allocator_reservation_is_evidence_not_full_payload(self):
  a='ASYNC_ALLOC cc=102 x=0 y=2 configured=1 small_requested=1 small_ready=1 small_releasing=0 small_reserved_sets=2 small_target_sets=2 small_length=8 small_store_index=0 next_reserved=0 next_index=0 prefetch_reserved=0'
  u=self.run_case(self.start(),a);self.assertEqual(u['cycles']['pmu_full'],0)
  x=[r for r in u['unexplained_intervals'] if r['reason']=='reader_request_window_full'][0]
  self.assertEqual(x['evidence']['allocation']['small_reserved_sets'],2)
if __name__=='__main__':unittest.main()
