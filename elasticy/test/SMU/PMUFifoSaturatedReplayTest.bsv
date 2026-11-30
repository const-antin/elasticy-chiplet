import SynthBSV_PMU::*;
import CommitIfc::*;
import MemoryBackendIfc::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import Vector::*;
import GetPut::*;
import FIFOF::*;
// Replay prefetched FIFO storage through the ordinary linked pipeline, with
// a one-chunk logical limit. Internal acceptance must never ack an absent
// external producer, and all payloads must survive delayed token consumption.
(* synthesize *)
module mkPMUFifoSaturatedReplayTest(Empty);
    let dut<-mkSynthBSV_PMU(0,0,0,4);
    Reg#(UInt#(32)) cycle<-mkReg(0);
    Reg#(UInt#(16)) sent<-mkReg(0);
    Reg#(UInt#(16)) reserved<-mkReg(0);
    Reg#(UInt#(16)) received<-mkReg(0);
    Reg#(Bool) initialized<-mkReg(False);
    Reg#(Bool) inputConfigured<-mkReg(False);
    Reg#(Bool) requested<-mkReg(False);
    Reg#(Bool) applied<-mkReg(False);
    Reg#(Bool) outputConfigured<-mkReg(False);
    Reg#(Bool) inputEnded<-mkReg(False);
    Reg#(Bool) endSeen<-mkReg(False);
    FIFOF#(ChannelMessageBits) tokens<-mkSizedFIFOF(4);
    GlobalPortID owner=GlobalPortID{sid:StreamID{id:0,compute_type:ComputeType_IO},pid:0};
    rule tick;cycle<=cycle+1;if(cycle==30000)$fatal(1,"FIFO replay timeout");endrule
    rule progress(cycle%1000==999);$display("REPLAY_STATE cc=%0d reserved=%0d sent=%0d recv=%0d inEnd=%0d requested=%0d applied=%0d outcfg=%0d occupied=%0d",cycle,reserved,sent,received,pack(inputEnded),pack(requested),pack(applied),pack(outputConfigured),dut.fifo_context.occupied_and_reserved);endrule
    rule init(!initialized);dut.fifo_context.enable_reservations;initialized<=True;endrule
    rule credits;dut.offchip_read_credit_grant(True);dut.offchip_write_credit_grant(True);dut.fifo_context.reservation_demand(!inputEnded);endrule
    rule input_config(initialized && !inputConfigured);dut.fifo_context.configure_input(owner);inputConfigured<=True;endrule
    rule issue(inputConfigured && reserved<2048);dut.fifo_context.reserve;reserved<=reserved+1;endrule
    rule offer(inputConfigured && !inputEnded && sent<2048 && sent<reserved && dut.fifo_context.input_owner==tagged Valid owner.sid);
        dut.data_in.datain(pack(ChannelMessage{id:owner,body:tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(sent+17)),sent%4==3 ? 1 : 0,0)}));
    endrule
    rule accept(!inputEnded && sent<2048 && dut.data_in.accept);sent<=sent+1;endrule
    rule offer_end(sent==2048 && !inputEnded);dut.data_in.datain(pack(ChannelMessage{id:owner,body:tagged Tag_EndToken}));endrule
    rule accept_end(sent==2048 && !inputEnded && dut.data_in.accept);inputEnded<=True;endrule
    rule no_phantom_ack(inputEnded && dut.data_in.accept);$fatal(1,"Internal replay acknowledged absent external input");endrule
    rule configure(sent>=128 && !requested);
        SynthPMUConfig c=unpack(0);
        c.new_rank=tagged Valid 1;c.new_evict_priority=tagged Valid 4;c.internal_repeat=0;c.repeat_rank_in=1;
        c.capacity=SynthPMUCapacityConfig{limit:1,unit:1,tiles:False,rank:1,accum:False,exempt:False,refunds:True,pool:False};
        dut.configure(c);requested<=True;
    endrule
    rule configured(requested && !applied);dut.configuration_applied;applied<=True;endrule
    rule output_config(applied && !outputConfigured);dut.fifo_context.configure_output(owner,True);outputConfigured<=True;endrule
    rule token_capture(dut.token_out.dataout matches tagged Valid .bits);tokens.enq(bits);dut.token_out.ack;endrule
    rule token_offer(cycle>=4000);dut.token_in.datain(tokens.first);endrule
    rule token_accept(cycle>=4000 && dut.token_in.accept);tokens.deq;endrule
    rule output_data(cycle%7!=0 &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage m=unpack(raw);dut.data_out.ack;
        case(m.body) matches
            tagged Tag_Data {.d,.st,.lt}:begin
                if(d!=tagged Tag_Tile zeroExtend(pack(received+17)) || st!=(received%4==3 ? 1 : 0) || received>=2048)$fatal(1,"FIFO replay data mismatch");
                received<=received+1;
            end
            tagged Tag_EndToken:begin if(received!=2048 || endSeen)$fatal(1,"FIFO replay End mismatch");endSeen<=True;end
            default:$fatal(1,"FIFO replay unexpected output");
        endcase
    endrule
    rule finish(endSeen && dut.fifo_context.output_closed);
        if(dut.fifo_context.occupied_and_reserved!=0)$fatal(1,"FIFO replay leaked frames");
        $display("PASS FIFO_REPLAY tiles=2048 logical_limit=1 no_phantom_ack=1");$finish(0);
    endrule
endmodule
