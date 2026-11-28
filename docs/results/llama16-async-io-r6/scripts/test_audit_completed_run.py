import unittest,copy
from audit_completed_run import validate_completion
class Completion(unittest.TestCase):
 def setUp(self):
  self.c=dict(grid_x=4,grid_y=4,grid_n=5,fifo_latency_cycles=10,offchip_read_refill=1,offchip_write_refill=1,credits=1,period=1,bypass=False,quiet_cycles=256,max_cycles=10000,nodes=[{},{}])
  self.r=dict(grid=[4,4],grid_n=5,fifo_latency_cycles=10,offchip_read_refill=1,offchip_write_refill=1,credits=1,period=1,bypass=False,observed_quiet_cycles=256,simulated_cycles=456,global_done_cycle=200,start_cycle=100,execution_cycles=100,wall_seconds=1.5,instructions=20,nodes=[dict(index=i,location_acknowledged=True,configs_written=20,start_cycle=100,last_status=3,simulated_cycles=456) for i in range(2)])
 def test_complete_models_and_distinct_wall_clock(self):self.assertEqual(validate_completion(self.c,self.r)['simulator_wall_seconds'],1.5)
 def test_missing_model(self):
  self.r['nodes'].pop()
  with self.assertRaisesRegex(AssertionError,'missing physical'):validate_completion(self.c,self.r)
 def test_duplicate_model(self):
  self.r['nodes'][1]['index']=0
  with self.assertRaisesRegex(AssertionError,'duplicate'):validate_completion(self.c,self.r)
 def test_nonidle_model(self):
  self.r['nodes'][0]['last_status']=7
  with self.assertRaisesRegex(AssertionError,'not finished'):validate_completion(self.c,self.r)
 def test_incomplete_program(self):
  self.r['nodes'][0]['configs_written']=19
  with self.assertRaisesRegex(AssertionError,'programming'):validate_completion(self.c,self.r)
 def test_missing_quiet_suffix(self):
  self.r['observed_quiet_cycles']=255
  with self.assertRaisesRegex(AssertionError,'quiet'):validate_completion(self.c,self.r)
 def test_credit_configuration_drift(self):
  self.r['offchip_read_refill']=2
  with self.assertRaises(AssertionError):validate_completion(self.c,self.r)
if __name__=='__main__':unittest.main()
