import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Types::*;
import Parameters::*;
import Configs::*;
import ReconfigurableMemoryUnit::*;

// No downstream reads until the upstream has delivered ALL tiles and its End.
// On a bounded stall, release reads after the observation deadline and verify
// recovery rather than confusing temporary input admission with full execution.
module mkPMUWholeStreamAbsorptionCase#(Integer chunks, Integer copies)(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkPipelineFIFOF);
    FIFOF#(ChannelMessageBits) ni <- mkFIFOF;
    FIFOF#(ChannelMessageBits) no <- mkFIFOF;
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0};
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Valid gid);
    let unit <- mkMemoryUnit(ins,outs,id,0,0,0,ni,no,replicate(False));
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(Bool) released <- mkReg(False);
    Reg#(Bool) absorbed <- mkReg(False);
    Reg#(Bool) ended <- mkReg(False);
    UInt#(32) total = fromInteger(chunks*40);
    rule tick;
        cycle <= cycle+1;
        if (cycle==40000) begin $display("FAIL: absorption recovery timeout");$finish(1);end
    endrule
    rule configure (!configured);
        unit.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {
            size_hint:40,passthrough:False,rank:2,data_input_idx:0,token_input_idx:1,
            token_output_idx:0,data_output_idx:1,storage_limit:fromInteger(chunks),
            evict_priority:tagged Invalid,accum_rank:tagged Invalid,
            repeat_cfg:RepeatConfig {count:fromInteger(copies),rank:2,promotes:False},
            parallel:tagged Invalid,accum_reduces_t_st_level:False,token_promotes_t_st_level:False});
        configured<=True;
    endrule
    rule send (configured && cycle>8 && sent<=total);
        ChannelMessage cm=ChannelMessage {id:gid,body:tagged Tag_EndToken};
        if (sent<total) cm.body=tagged Tag_Data tuple3(tagged Tag_Tile unpack('1),sent%40==39?2:0,7);
        ins[0].enq(pack(cm));sent<=sent+1;
    endrule
    rule admission_complete (!released && sent==total+1 && !ins[0].notEmpty);
        if (received!=0) begin $display("FAIL: consumed output before full admission");$finish(1);end
        $display("ABSORB chunks=%0d copies=%0d all_input_and_End=1 cycle=%0d",chunks,copies,cycle);
        absorbed<=True;released<=True;
    endrule
    rule admission_deadline (!released && cycle==10000 && !(sent==total+1 && !ins[0].notEmpty));
        UInt#(32) accepted=sent-(ins[0].notEmpty?1:0);
        $display("ABSORB chunks=%0d copies=%0d all_input_and_End=0 accepted=%0d",chunks,copies,accepted);
        released<=True;
    endrule
    rule no_ref_leak (outs[0].notEmpty);
        $display("FAIL: internal reference leaked");$finish(1);
    endrule
    rule drain (released && outs[1].notEmpty);
        ChannelMessage cm=unpack(outs[1].first);outs[1].deq;
        if (cm.body matches tagged Tag_Data {.d,.st,.tst} &&& d matches tagged Tag_Tile .tile) begin
            if (ended || tile!=unpack('1) || tst!=7) begin $display("FAIL: absorption data mismatch");$finish(1);end
            received<=received+1;
        end else if (channel_message_inner_stream_end(cm)) begin
            if (ended || received!=fromInteger(chunks*40*copies)) begin $display("FAIL: absorption End count=%0d",received);$finish(1);end
            ended<=True;
        end else begin $display("FAIL: unexpected output tag");$finish(1);end
    endrule
    rule done (ended && unit.all_outputs_end_token_dequeued);
        if (chunks==8 && !absorbed) begin $display("FAIL: eight-chunk absorption bound not met");$finish(1);end
        $display("PASS: whole-stream absorption chunks=%0d copies=%0d absorbed=%0d outputs=%0d",chunks,copies,absorbed,received);
        $finish(0);
    endrule
endmodule
module mkPMUAbsorbEightOnceTest(Empty);let m<-mkPMUWholeStreamAbsorptionCase(8,1);endmodule
module mkPMUAbsorbEightFourTest(Empty);let m<-mkPMUWholeStreamAbsorptionCase(8,4);endmodule
module mkPMUAbsorbNineOnceTest(Empty);let m<-mkPMUWholeStreamAbsorptionCase(9,1);endmodule
module mkPMUAbsorbNineFourTest(Empty);let m<-mkPMUWholeStreamAbsorptionCase(9,4);endmodule
