import UnifiedMeta::*;
import Vector::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import Configs::*;
import FIFOF::*;
import CommPSGDatapath::*;

// Two launches, stalled output, interleaved state, and final feedback drain.
(* synthesize *)
module mkAutonomousSelectTest(Empty);
    let sel <- mkUnifiedMeta(0);
    Vector#(8,Reg#(ChannelMessageBits)) feedback_storage <- replicateM(mkRegU);
    FIFOF#(ChannelMessageBits) feedback <- mkCommFIFOWithStorage(feedback_storage);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) ends <- mkReg(0);
    Reg#(UInt#(32)) fb_ends <- mkReg(0);
    Reg#(UInt#(32)) launch <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    StreamID sid=StreamID {id:17,compute_type:ComputeType_PMU};
    rule tick;
        cycle<=cycle+1;

    endrule
    rule timeout(cycle>3000); $display("FAIL timeout received=%0d ends=%0d fbends=%0d launch=%0d",received,ends,fb_ends,launch); $finish(1); endrule
    rule setup(!configured);
        // Launch 1 covers N=1, launch 2 a nontrivial recurrence.
        sel.set_new_config(tagged Valid tagged Tag_Select SelectConfig {
            autonomous:True,invocation_count:8,trip_count:launch==0 ? 1 : 3,
            trigger_input_idx:0,ctr_max_input_idx:2,feedback_input_idx:1,output_idx:0,
            init_data:0,init_st:0,init_t_st:0,num_contexts:2,index_output_idx:tagged Invalid,emit_final:False, ragged_tile_fold: 0},sid);
        configured<=True;
    endrule
    rule feed(feedback.notEmpty); sel.recv[1].datain(feedback.first); endrule
    rule retire(feedback.notEmpty && sel.recv[1].accept);
        ChannelMessage m=unpack(feedback.first);
        if(m.body matches tagged Tag_EndToken) fb_ends<=fb_ends+1;
        feedback.deq;
    endrule
    rule receive(configured && ends==launch && cycle%5!=0 && feedback.notFull &&& sel.send[0].dataout matches tagged Valid .bits);
        ChannelMessage m=unpack(bits);
        if(m.body matches tagged Tag_Data {.data,.st,.tst}) begin
            UInt#(32) trip=launch==0 ? 1 : 3;
            UInt#(32) step=(received/2)%trip;
            if(data != tagged Tag_Tile scalar_to_tile(unpack(truncate(pack(step)))) ||
                tst != (step+1==trip ? 1 : 0)) begin
                $display("FAIL select payload/framing index=%0d step=%0d data=",received,step,fshow(data)," tst=%0d",tst);$finish(1);
            end
            m.body=tagged Tag_Data tuple3(tagged Tag_Tile scalar_to_tile(unpack(truncate(pack(step+1)))),st,0);
            received<=received+1;
        end else if(m.body matches tagged Tag_EndToken) begin
            if(received!=(launch==0 ? 8 : 24)) begin $display("FAIL wrong output count %0d",received);$finish(1);end
            ends<=ends+1;
        end
        feedback.enq(pack(m));sel.send[0].ack;
    endrule
    rule finish(configured && ends==launch+1 && fb_ends==ends && sel.all_outputs_end_token_dequeued);
        if(feedback.notEmpty || fb_ends!=ends || ends!=launch+1) begin $display("FAIL premature completion");$finish(1);end
        if(launch==0) begin launch<=1;configured<=False;received<=0;end
        else begin $display("PASS autonomous Select N=1/N=3 C=2 K=8 stalls, feedback drain, reconfiguration");$finish(0);end
    endrule
endmodule
