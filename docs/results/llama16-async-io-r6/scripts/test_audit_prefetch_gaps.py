import tempfile,unittest,json,subprocess,sys
from pathlib import Path
from audit_prefetch_gaps import classify,audit,chiplet_windows,unknown_evidence
class Gaps(unittest.TestCase):
 def test_loading_has_priority(self):self.assertEqual(classify([1],True,{'occupied':1024},None,None),'loading')
 def test_exhausted_not_idle_failure(self):self.assertEqual(classify([],False,None,None,None),'no_remaining_config')
 def test_full_needs_payload_count(self):
  self.assertEqual(classify([1],False,{'occupied':1024},None,None),'pmu_full')
  self.assertEqual(classify([1],False,{'occupied':24,'free_sets':0},None,None),'unexplained')
 def test_no_credit_needs_request_readiness(self):
  r=dict(active=1,remaining=1,pre_request_ready=1);c=dict(reading=1,permitted=0)
  self.assertEqual(classify([1],False,{},r,c),'no_read_credit')
  self.assertEqual(classify([1],False,{},dict(r,pre_request_ready=0),c),'unexplained')
  self.assertEqual(classify([1],False,{},r,dict(c,permitted=1)),'unexplained')
 def test_missing_state_not_assumed_full(self):self.assertEqual(classify([1],False,None,None,None),'unexplained')
 def test_intervals_cover_all_cycles_and_no_read_is_persisted(self):
  c=dict(io_units=[dict(node=0,x=1,y=0,chiplet=0)],readers=[dict(file_id=1,node=0,x=1,y=0,sid=2,read_tiles=1)])
  with tempfile.TemporaryDirectory() as d:
   p=Path(d)/'log';p.write_text('ASYNC_GROUP cc=10 x=1 y=0 load_sid=2 occupied=0\nASYNC_READER cc=10 file=1 sid=2 active=1 remaining=1 pre_request_ready=1\nASYNC_CREDIT cc=10 file=1 reading=1 permitted=0\n[AR_TRACE CC:12 file_path_id:1 address:0 bits:4096]\nASYNC_GROUP cc=13 x=1 y=0 load_sid=2 occupied=1 active=0 pending=0\n')
   r=audit(c,{0:p},10,20,0);self.assertTrue(r['four_state_proof_pass']);self.assertEqual(r['units'][0]['cycles'],dict(loading=1,no_read_credit=2,no_remaining_config=7,pmu_full=0,unexplained=0))
 def test_unconfigured_file_zero_cannot_overwrite_live_reader(self):
  c=dict(io_units=[dict(node=0,x=1,y=0,chiplet=0)],readers=[dict(file_id=0,node=0,x=1,y=0,sid=2,read_tiles=1)])
  with tempfile.TemporaryDirectory() as d:
   p=Path(d)/'log';p.write_text('ASYNC_GROUP cc=10 x=1 y=0 load_sid=2 occupied=0\nASYNC_READER cc=10 file=0 sid=2 active=1 remaining=1 pre_request_ready=1\nASYNC_CREDIT cc=10 file=0 reading=1 permitted=0\nASYNC_READER cc=10 file=0 sid=0 active=0 remaining=0 pre_request_ready=0\nASYNC_CREDIT cc=10 file=0 reading=0 permitted=1\n')
   r=audit(c,{0:p},10,20,0);self.assertEqual(r['units'][0]['cycles']['no_read_credit'],10)
 def test_chiplet_full_requires_all_pending_units_full(self):
  def unit(state):return dict(chiplet=0,state_intervals=[dict(start=0,end=10,state=state)])
  for other,expected in [('pmu_full','pmu_full'),('no_remaining_config','pmu_full'),('unexplained','unexplained'),('no_read_credit','no_read_credit'),('loading','loading')]:
   self.assertEqual(chiplet_windows([unit('pmu_full'),unit(other)],0,10)[0]['states'][expected],10)
 def test_chiplet_last_partial_window(self):
  u=dict(chiplet=0,state_intervals=[dict(start=10,end=140,state='pmu_full'),dict(start=140,end=150,state='loading')])
  r=chiplet_windows([u],10,150);self.assertEqual([x['cycles'] for x in r],[128,12]);self.assertEqual(r[1]['states']['loading'],10);self.assertEqual(r[1]['states']['pmu_full'],2)
 def test_counts_without_issue_exhaustion_or_retirement_are_insufficient(self):
  self.assertEqual(classify([],False,{'active':1,'pending':1},None,None,requests_exhausted=False),'unexplained')
 def test_multiple_reader_repetitions_still_require_credit(self):
  self.assertEqual(classify([1],False,{},dict(active=1,remaining=2,pre_request_ready=1),dict(reading=1,permitted=0)),'no_read_credit')
 def test_request_window_full_not_mislabeled_as_pmu_full(self):
  r=dict(active=1,remaining=1,pre_request_ready=0,occupied=256,window=256,metadata=1)
  g=dict(occupied=24);c=dict(reading=1,permitted=1)
  self.assertEqual(classify([1],False,g,r,c),'unexplained')
  reason,e=unknown_evidence([1],g,r,c,dict(free_sets=0,sets=128,mapped=0x81))
  self.assertEqual(reason,'reader_request_window_full');self.assertEqual(e['sram']['ring_mapped_pages'],2)
 def test_allocator_evidence_joins_physical_pmu_not_group_coordinates(self):
  c=dict(io_units=[dict(node=0,x=1,y=0,chiplet=0,sram_x=2,sram_y=3)],readers=[dict(file_id=1,node=0,x=1,y=0,sid=2,read_tiles=1)])
  with tempfile.TemporaryDirectory() as d:
   p=Path(d)/'log';p.write_text('ASYNC_GROUP cc=10 x=1 y=0 load_sid=2 occupied=24\nASYNC_READER cc=10 file=1 sid=2 active=1 remaining=1 pre_request_ready=0 occupied=256 window=256 metadata=1\nASYNC_CREDIT cc=10 file=1 reading=1 permitted=1\nASYNC_SRAM cc=10 x=2 y=3 write=24 issue=0 released=0 mapped=00000000000000a1 free_sets=0 sets=128 setup=0 closed=0\nASYNC_SRAM cc=10 x=5 y=6 write=1000 issue=0 released=0 mapped=ffff free_sets=0 sets=128 setup=0 closed=0\n')
   r=audit(c,{0:p},10,20,0);self.assertFalse(r['four_state_proof_pass']);u=r['units'][0]
   self.assertEqual(u['unexplained_reasons'],{'reader_request_window_full':10})
   self.assertEqual(u['unexplained_intervals'][0]['evidence']['sram']['write'],24)
   self.assertEqual(u['unexplained_intervals'][0]['evidence']['sram']['ring_mapped_pages'],3)
 def test_cli_unknown_writes_diagnostic_artifact_but_fails(self):
  c=dict(io_units=[dict(node=0,x=1,y=0,chiplet=0)],readers=[dict(file_id=1,node=0,x=1,y=0,sid=2,read_tiles=1)])
  with tempfile.TemporaryDirectory() as d:
   p=Path(d);(p/'chip_0.log').write_text('');(p/'c.json').write_text(json.dumps(c));(p/'e.json').write_text(json.dumps(dict(start_cycle=10,final_output_end_cycle=20,trace_cycle_offset=0)))
   result=subprocess.run([sys.executable,str(Path(__file__).with_name('audit_prefetch_gaps.py')),'--contract',str(p/'c.json'),'--endpoint-audit',str(p/'e.json'),'--run-dir',d,'--output',str(p/'g.json')],capture_output=True,text=True)
   self.assertEqual(result.returncode,2);self.assertFalse(json.loads((p/'g.json').read_text())['four_state_proof_pass'])
if __name__=='__main__':unittest.main()
