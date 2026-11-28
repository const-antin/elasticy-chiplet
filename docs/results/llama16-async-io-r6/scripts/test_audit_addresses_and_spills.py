import json,tempfile,unittest
from pathlib import Path
from audit_addresses_and_spills import audit
class Addresses(unittest.TestCase):
 def setUp(self):
  self.t=tempfile.TemporaryDirectory();self.addCleanup(self.t.cleanup);self.p=Path(self.t.name)/'log'
  self.rc=dict(readers=[dict(file_id=1,node=0,chiplet=0,phase='attention_scan',shape=[2,2],byte_strides=[64,32],base=0,bits_per_beat=256,total_tiles=4)])
  self.mc=dict(expected_records=1,endpoints=[dict(node=0,chiplet=0,x=2,y=3)])
  self.stat=dict(x=2,y=3,counter_bits=64,storage_spill_write_tiles=2,storage_reload_read_tiles=4,neighbor_store_tiles=0,neighbor_hosted_tiles=0,local_store_tiles=0,evictions=0)
  self.lines=[f'[AR_TRACE CC:{i+1} file_path_id:1 address:{32*i} bits:256]' for i in range(4)]+['MEMORY_TRAFFIC '+json.dumps(self.stat)]
 def run_audit(self):self.p.write_text('\n'.join(self.lines)+'\n');return audit(self.rc,self.mc,{0:self.p})
 def test_exact_addresses_and_nonzero_spill_are_reported(self):
  r=self.run_audit();self.assertEqual(r['read_tiles'],4);self.assertEqual(r['simulator_read_bytes'],128);self.assertEqual(r['spill_write_tiles'],2);self.assertEqual(r['reload_read_tiles'],4)
 def test_duplicate_address_even_when_count_matches(self):
  self.lines[2]=self.lines[2].replace('address:64','address:32')
  with self.assertRaisesRegex(AssertionError,'ordered address'):self.run_audit()
 def test_missing_address(self):
  self.lines.pop(3)
  with self.assertRaisesRegex(AssertionError,'missing reads'):self.run_audit()
 def test_extra_address(self):
  self.lines.insert(4,self.lines[3])
  with self.assertRaisesRegex(AssertionError,'extra read'):self.run_audit()
 def test_wrong_width(self):
  self.lines[0]=self.lines[0].replace('bits:256','bits:64')
  with self.assertRaisesRegex(AssertionError,'wrong width'):self.run_audit()
 def test_missing_idle_pmu_counters(self):
  self.mc['endpoints'].append(dict(node=0,chiplet=0,x=4,y=3));self.mc['expected_records']=2
  with self.assertRaisesRegex(AssertionError,'missing PMU'):self.run_audit()
 def test_duplicate_counters(self):
  self.lines.append(self.lines[-1])
  with self.assertRaisesRegex(AssertionError,'duplicate PMU'):self.run_audit()
 def test_programmed_reuse_is_distinguished(self):
  self.rc['readers'][0]['byte_strides']=[0,32];self.lines[2]=self.lines[2].replace('address:64','address:0');self.lines[3]=self.lines[3].replace('address:96','address:32');r=self.run_audit();self.assertEqual(r['readers'][0]['planned_repeated_addresses'],2)
if __name__=='__main__':unittest.main()
