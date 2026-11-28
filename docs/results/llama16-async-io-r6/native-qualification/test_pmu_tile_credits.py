import json, unittest
from audit_pmu_tile_credits import audit

def log(events,grants,reads):
    return '\n'.join('ASYNC_PMU_READ cc=%d x=0 y=2 grant=%d load=%d accum=%d'%e for e in events)+'\nMEMORY_TRAFFIC '+json.dumps(dict(x=0,y=2,offchip_reads=reads,offchip_read_grants=grants))+'\n'

class TestCredits(unittest.TestCase):
    def test_delayed_physical_read(self):
        self.assertTrue(audit(log([(1,1,0,0),(5,0,1,0)],1,1))['passed'])
    def test_accumulator_same_cycle(self):
        self.assertTrue(audit(log([(1,1,0,1)],1,1))['passed'])
    def test_page_amplification_rejected(self):
        with self.assertRaises(AssertionError):audit(log([(1,1,0,0)]+[(i,0,1,0) for i in range(5,13)],1,8))
    def test_future_credit_rejected(self):
        with self.assertRaises(AssertionError):audit(log([(1,0,1,0),(2,1,0,0)],1,1))
    def test_duplicate_cycle_rejected(self):
        with self.assertRaises(AssertionError):audit(log([(1,1,0,0),(1,1,0,0)],2,0))
    def test_double_port_issue_rejected(self):
        with self.assertRaises(AssertionError):audit(log([(1,1,1,1)],1,2))
    def test_missing_event_rejected(self):
        with self.assertRaises(AssertionError):audit(log([],1,1))
    def test_zero_traffic(self):
        self.assertEqual(audit(log([],0,0))['pmus'][0]['physical_reads'],0)

if __name__=='__main__':unittest.main()
