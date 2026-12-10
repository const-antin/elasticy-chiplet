"""Transport adapter for the production PMU's shared-SRAM FIFO interface."""
def source():
 return '''import Vector::*; import Types::*; import Parameters::*; import PMUTypes::*;
import BSV_PMU::*; import GetPut::*;
import "BDPI" function ActionValue#(Bit#(64)) operator_begin(Bit#(32) bits, Bit#(32) cfg_bits);
import "BDPI" function ActionValue#(Bit#(16384)) operator_config();
import "BDPI" function ActionValue#(Bit#(2048)) operator_input(Bit#(32) lane);
import "BDPI" function Action operator_output(Bit#(32) lane, Bit#(2048) data);
import "BDPI" function Action operator_end(Bit#(64) cycle, Bit#(32) accepted, Bit#(32) status);
(* synthesize *)
module mkOperator(Empty);
 let pmu <- mkBSV_PMU(0,0,replicate(False),0);
 Reg#(Bit#(64)) cycle <- mkReg(0);
 Reg#(Bool) configured <- mkReg(False);
 Reg#(Bool) closed <- mkReg(False);
 Reg#(Bool) done <- mkReg(False);
 Reg#(GlobalPortID) identity <- mkReg(unpack(0));
 RWire#(Bit#(64)) command <- mkRWire;
 Bit#(64) cmd = fromMaybe(0,command.wget);
 RWire#(Bool) done_snapshot <- mkRWire;
 rule snapshot_done; done_snapshot.wset(done); endrule
 PulseWire applied <- mkPulseWire;
 PulseWire accepted <- mkPulseWire;
 PulseWire sent <- mkPulseWire;
 Reg#(UInt#(64)) stores <- mkReg(0);
 Reg#(UInt#(64)) reads <- mkReg(0);
 Reg#(UInt#(32)) peak <- mkReg(0);
 Reg#(UInt#(64)) blocked <- mkReg(0);
 rule begin_cycle;
  let c <- operator_begin(fromInteger(valueOf(SizeOf#(ChannelMessageBits))),1);
  command.wset(c);
 endrule
 rule configure (isValid(command.wget) && cmd[7:0]==1 && !configured);
  let ignored <- operator_config;
  pmu.shared_stream.begin_stream; configured<=True; applied.send;
 endrule
 rule credit_defaults;
  pmu.offchip_read_credit_grant(False); pmu.offchip_write_credit_grant(False);
 endrule
 rule input_data (isValid(command.wget) && cmd[7:0]==0 && cmd[8]==1 && configured && !closed);
  let bits <- operator_input(0);
  ChannelMessage cm=unpack(truncate(bits));
  case(cm.body) matches
   tagged Tag_Data {.data,.st,.tst}: begin
    case(data) matches
     tagged Tag_Tile .tile: pmu.shared_stream.put_tile.put(PMUTaggedTile {t:tile,st:st,t_st:tst,et:0});
     default: $fatal(1,"IO prefetch requires AddressStream tile payloads");
    endcase
    stores<=stores+1;
   end
   tagged Tag_EndToken: begin pmu.shared_stream.close_stream; closed<=True; end
   default: $fatal(1,"Unexpected IO prefetch input");
  endcase
  identity<=cm.id; accepted.send;
 endrule
 rule output_data (isValid(command.wget) && cmd[7:0]==0 && cmd[16]==1 && configured && !done && !pmu.shared_stream.end_ready);
  let tile <- pmu.shared_stream.get_tile.get;
  ChannelMessage cm=ChannelMessage {id:identity,body:tagged Tag_Data tuple3(tagged Tag_Tile tile.t,tile.st,tile.t_st)};
  operator_output(0,zeroExtend(pack(cm)));sent.send;reads<=reads+1;
 endrule
 rule output_end (isValid(command.wget) && cmd[7:0]==0 && cmd[16]==1 && configured && !done && pmu.shared_stream.end_ready);
  pmu.shared_stream.retire_end;
  ChannelMessage cm=ChannelMessage {id:identity,body:tagged Tag_EndToken};
  operator_output(0,zeroExtend(pack(cm)));sent.send;done<=True;
 endrule
 rule account;
  peak<=max(peak,pmu.shared_stream.occupied);
  if (cmd[7:0]==0 && cmd[8]==1 && !accepted) blocked<=blocked+1;
 endrule
 rule print_stats (isValid(command.wget) && cmd[7:0]==2);
  $display("PREFETCH_STATS capacity=%0d peak=%0d stored=%0d read=%0d blocked=%0d occupied=%0d",valueOf(ON_TOTAL_ENTRIES),peak,stores,reads,blocked,pmu.shared_stream.occupied);
  pmu.print_stats;
 endrule
 (* fire_when_enabled, no_implicit_conditions *)
 rule end_cycle (isValid(command.wget));
  Bit#(32) status=0;status[0]=pack(applied);status[1]=pack(fromMaybe(False,done_snapshot.wget));status[2]=pack(sent);
  operator_end(cycle,zeroExtend(pack(accepted)),status);cycle<=cycle+1;
  if(cmd[7:0]==2) $finish(0);
 endrule
endmodule
'''
