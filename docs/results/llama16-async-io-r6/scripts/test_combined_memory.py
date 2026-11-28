import copy, hashlib, json, tempfile, unittest
from pathlib import Path
from audit_combined_memory import audit

class CombinedMemoryTest(unittest.TestCase):
    def make_case(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup)
        path=Path(self.tmp.name)/'chip_0.log'
        stats=dict(x=0,y=2,offchip_read_grants=1,offchip_reads=1,storage_reload_read_tiles=1)
        text='[AR_TRACE CC:11 file_path_id:7 address:0 bits:4096]\nASYNC_PMU_READ cc=12 x=0 y=2 grant=1 load=0 accum=0\nASYNC_PMU_READ cc=16 x=0 y=2 grant=0 load=1 accum=0\nMEMORY_TRAFFIC '+json.dumps(stats)+'\n'
        path.write_text(text)
        comp=dict(chiplets=1,members=[dict(chiplet=0,credit_client=True)])
        cfg=dict(offchip_read_refill=1,offchip_refill_period=1,read_phase_priority=True,composition=comp,nodes=[{}])
        cr=dict(composition=copy.deepcopy(comp),credit_pools=[dict(chiplet=0,members=[0],read_grants=2,cycles=25)])
        report=dict(start_cycle=10,offchip_read_grants=2,offchip_pool_cycles=25)
        contract=dict(readers=[dict(file_id=7,node=0,chiplet=0,read_tiles=1)])
        memory=dict(endpoints=[dict(node=0,x=0,y=2,chiplet=0)],expected_records=1)
        endpoint=dict(start_cycle=10,final_output_end_cycle=20,start_to_final_output_end_cycles=10,read_tiles=1,log_sha256={str(path):hashlib.sha256(path.read_bytes()).hexdigest()})
        return [cfg,cr,report,contract,memory,endpoint,{0:path},1]
    def test_useful_and_additional_traffic_separate(self):
        r=audit(*self.make_case());self.assertEqual(r['useful_read_mbu_percent'],10);self.assertEqual(r['traffic_including_pmu_reads_percent'],20)
        self.assertFalse(r['per_cycle_shared_admission_proven'])
    def test_budget_config_rejected(self):
        args=self.make_case();args[0]['offchip_read_refill']=2
        with self.assertRaises(AssertionError):audit(*args)
    def test_missing_pmu_coverage_rejected(self):
        args=self.make_case();args[4]['endpoints'].append(dict(node=0,x=1,y=2,chiplet=0));args[4]['expected_records']=2
        with self.assertRaises(AssertionError):audit(*args)
    def test_grant_amplification_rejected(self):
        args=self.make_case();path=args[6][0];path.write_text(path.read_text().replace('grant=1','grant=0'))
        with self.assertRaises(AssertionError):audit(*args)
    def test_wrong_credit_domain_rejected(self):
        args=self.make_case();args[1]['credit_pools'][0]['members']=[]
        with self.assertRaises(AssertionError):audit(*args)
    def test_component_traffic_exceeds_pool_rejected(self):
        args=self.make_case();args[1]['credit_pools'][0]['read_grants']=1;args[2]['offchip_read_grants']=1
        with self.assertRaises(AssertionError):audit(*args)

if __name__=='__main__':unittest.main()
