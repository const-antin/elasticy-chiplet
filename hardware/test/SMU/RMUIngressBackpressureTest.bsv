import MemoryBackendIfc::*;
import Vector::*; import FIFOF::*; import SpecialFIFOs::*;
import Types::*; import Parameters::*; import Configs::*;
import ReconfigurableMemoryUnit::*;
// Concurrent old accumulation and future FIFO writes must retire only the
// source whose beat was actually presented on the shared data port.
(* synthesize *)
module mkRMUIngressBackpressureTest(Empty);
 Vector#(NUM_INPUTS,FIFOF#(ChannelMessageBits)) ins<-replicateM(mkPipelineFIFOF);
 Vector#(NUM_OUTPUTS,FIFOF#(ChannelMessageBits)) outs<-replicateM(mkPipelineFIFOF);
 GlobalPortID old=GlobalPortID{sid:StreamID{id:4,compute_type:ComputeType_IO},pid:0};
 GlobalPortID future=GlobalPortID{sid:StreamID{id:1,compute_type:ComputeType_IO},pid:1};
 Reg#(Maybe#(GlobalPortID)) id<-mkReg(tagged Valid old);
 let dut<-mkMemoryUnitWithPoolPolicy(ins,outs,id,0,0,0,replicate(False),False);
 Reg#(UInt#(32)) cc<-mkReg(0);
 Reg#(Bool) gapped<-mkReg(False);
 Reg#(Bool) init<-mkReg(False);Reg#(Bool) fifoCfg<-mkReg(False);
 Reg#(UInt#(16)) sentOld<-mkReg(0);Reg#(UInt#(16)) sentNew<-mkReg(0);Reg#(UInt#(16)) reserved<-mkReg(0);
 Reg#(UInt#(16)) received<-mkReg(0);Reg#(Bool) ended<-mkReg(False);
 rule tick;cc<=cc+1;endrule
 rule timeout(cc==20000);$fatal(1,"concurrent ingress timeout old=%0d new=%0d received=%0d",sentOld,sentNew,received);endrule
 rule credits;dut.offchip_read_credit_grant(True);dut.offchip_write_credit_grant(True);dut.fifo_context.reservation_demand(sentNew<2049);endrule
 rule modes(cc==0);let gaps<-$test$plusargs("gapped");gapped<=gaps;endrule
 rule configure(!init && cc==10);
  dut.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig{data_input_idx:0,data_output_idx:0,rank:2,storage_limit:5,size_hint:4,token_input_idx:tagged Invalid,token_output_idx:tagged Invalid,evict_priority:tagged Valid 2,accum_rank:tagged Valid 4,repeat_cfg:RepeatConfig{count:1,rank:2,promotes:False},parallel:tagged Invalid,accum_reduces_t_st_level:True,token_promotes_t_st_level:False,passthrough:False});
  dut.fifo_context.enable_reservations;init<=True;
 endrule
 rule fifo_config(init && !fifoCfg);dut.fifo_context.configure_input(future);fifoCfg<=True;endrule
 rule reserve(fifoCfg && reserved<2048);dut.fifo_context.reserve;reserved<=reserved+1;endrule
 rule feed_old(cc>=5000 && sentOld<=64);
  ChannelMessage m=ChannelMessage{id:old,body:tagged Tag_EndToken};
  if(sentOld<64)m.body=tagged Tag_Data tuple3(tagged Tag_Tile scalar_to_tile(1),sentOld%8==7 ? 5 : (sentOld%4==3 ? 2 : 0),sentOld%4==3 ? 1 : 0);
  ins[0].enq(pack(m));sentOld<=sentOld+1;
 endrule
 rule feed_new(cc>=2000 && sentNew<=2048 && (!gapped || cc%4==0));
  ChannelMessage m=ChannelMessage{id:future,body:tagged Tag_EndToken};
  if(sentNew<2048)m.body=tagged Tag_Data tuple3(tagged Tag_Tile scalar_to_tile(7),1,0);
  ins[1].enq(pack(m));sentNew<=sentNew+1;
 endrule
 rule consume(outs[0].notEmpty);
  ChannelMessage m=unpack(outs[0].first);outs[0].deq;
  case(m.body) matches
   tagged Tag_Data {.d,.st,.tst}:begin
    if(d!=tagged Tag_Tile scalar_to_tile(2) || received>=32)$fatal(1,"concurrent accumulator mismatch i=%0d",received);
    received<=received+1;
   end
   tagged Tag_EndToken:begin if(received!=32)$fatal(1,"concurrent accumulator truncated received=%0d",received);ended<=True;end
   default:$fatal(1,"unexpected output");
  endcase
 endrule
 rule finish(ended);
  if(sentNew>=2049 || dut.fifo_context.occupied_and_reserved>1024)$fatal(1,"missing capacity backpressure");
  $display("PASS BACKPRESSURED_INGRESS old_tiles=64 accumulated_tiles=32 future_sent=%0d occupied=%0d",sentNew,dut.fifo_context.occupied_and_reserved);$finish(0);
 endrule
endmodule
