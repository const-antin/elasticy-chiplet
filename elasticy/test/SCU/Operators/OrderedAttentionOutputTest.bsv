import Vector::*;
import FIFOF::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import StepParallelize::*;

// Two batches, four physical tiles/head, depth-20 links and stalled sinks.
(* synthesize *)
module mkOrderedAttentionOutputTest(Empty);
    Reg#(Bool) configuring <- mkReg(True);
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(UInt#(8)) tx <- mkReg(0);
    Reg#(Bool) inputEnded <- mkReg(False);
    Reg#(UInt#(8)) grace <- mkReg(0);
    Vector#(8, Reg#(UInt#(8))) received <- replicateM(mkReg(0));
    Vector#(8, Reg#(Bool)) ended <- replicateM(mkReg(False));
    let source = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    rule tick;
        cycle <= cycle+1;
        if (cycle>3000) begin $display("FAIL timeout"); $finish(1); end
    endrule
    let p0 <- mkStepParallelize(0);
    FIFOF#(Bit#(SizeOf#(ChannelMessage))) q0 <- mkSizedFIFOF(20);
    let p1 <- mkStepParallelize(1);
    FIFOF#(Bit#(SizeOf#(ChannelMessage))) q1 <- mkSizedFIFOF(20);
    let p2 <- mkStepParallelize(2);
    FIFOF#(Bit#(SizeOf#(ChannelMessage))) q2 <- mkSizedFIFOF(20);
    let p3 <- mkStepParallelize(3);
    let p4 <- mkStepParallelize(4);
    FIFOF#(Bit#(SizeOf#(ChannelMessage))) q4 <- mkSizedFIFOF(20);
    let p5 <- mkStepParallelize(5);
    FIFOF#(Bit#(SizeOf#(ChannelMessage))) q5 <- mkSizedFIFOF(20);
    let p6 <- mkStepParallelize(6);
    FIFOF#(Bit#(SizeOf#(ChannelMessage))) q6 <- mkSizedFIFOF(20);
    let p7 <- mkStepParallelize(7);
    FIFOF#(Bit#(SizeOf#(ChannelMessage))) q7 <- mkSizedFIFOF(20);
    rule configure(configuring);
        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) outputs0=replicate(tagged Invalid);
        Vector#(NUM_PORTS, UInt#(8)) counts0=replicate(1);
        outputs0[0]=tagged Valid 0; counts0[0]=1;
        p0.set_new_config(tagged Valid tagged Tag_StepParallelize StepParallelizeConfig {input_idx:0,output_idx:outputs0,par_factor:1,rank:3,switch_cycles:counts0});
        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) outputs1=replicate(tagged Invalid);
        Vector#(NUM_PORTS, UInt#(8)) counts1=replicate(1);
        outputs1[0]=tagged Valid 0; counts1[0]=1;
        outputs1[1]=tagged Valid 1; counts1[1]=1;
        p1.set_new_config(tagged Valid tagged Tag_StepParallelize StepParallelizeConfig {input_idx:0,output_idx:outputs1,par_factor:2,rank:3,switch_cycles:counts1});
        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) outputs2=replicate(tagged Invalid);
        Vector#(NUM_PORTS, UInt#(8)) counts2=replicate(1);
        outputs2[0]=tagged Valid 0; counts2[0]=1;
        outputs2[1]=tagged Valid 1; counts2[1]=2;
        p2.set_new_config(tagged Valid tagged Tag_StepParallelize StepParallelizeConfig {input_idx:0,output_idx:outputs2,par_factor:2,rank:3,switch_cycles:counts2});
        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) outputs3=replicate(tagged Invalid);
        Vector#(NUM_PORTS, UInt#(8)) counts3=replicate(1);
        outputs3[0]=tagged Valid 0; counts3[0]=1;
        outputs3[1]=tagged Valid 1; counts3[1]=4;
        outputs3[2]=tagged Valid 2; counts3[2]=3;
        p3.set_new_config(tagged Valid tagged Tag_StepParallelize StepParallelizeConfig {input_idx:0,output_idx:outputs3,par_factor:3,rank:3,switch_cycles:counts3});
        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) outputs4=replicate(tagged Invalid);
        Vector#(NUM_PORTS, UInt#(8)) counts4=replicate(1);
        outputs4[0]=tagged Valid 0; counts4[0]=1;
        outputs4[1]=tagged Valid 1; counts4[1]=3;
        p4.set_new_config(tagged Valid tagged Tag_StepParallelize StepParallelizeConfig {input_idx:0,output_idx:outputs4,par_factor:2,rank:3,switch_cycles:counts4});
        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) outputs5=replicate(tagged Invalid);
        Vector#(NUM_PORTS, UInt#(8)) counts5=replicate(1);
        outputs5[0]=tagged Valid 0; counts5[0]=1;
        outputs5[1]=tagged Valid 1; counts5[1]=2;
        p5.set_new_config(tagged Valid tagged Tag_StepParallelize StepParallelizeConfig {input_idx:0,output_idx:outputs5,par_factor:2,rank:3,switch_cycles:counts5});
        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) outputs6=replicate(tagged Invalid);
        Vector#(NUM_PORTS, UInt#(8)) counts6=replicate(1);
        outputs6[0]=tagged Valid 0; counts6[0]=1;
        outputs6[1]=tagged Valid 1; counts6[1]=1;
        p6.set_new_config(tagged Valid tagged Tag_StepParallelize StepParallelizeConfig {input_idx:0,output_idx:outputs6,par_factor:2,rank:3,switch_cycles:counts6});
        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) outputs7=replicate(tagged Invalid);
        Vector#(NUM_PORTS, UInt#(8)) counts7=replicate(1);
        outputs7[0]=tagged Valid 0; counts7[0]=1;
        p7.set_new_config(tagged Valid tagged Tag_StepParallelize StepParallelizeConfig {input_idx:0,output_idx:outputs7,par_factor:1,rank:3,switch_cycles:counts7});
        configuring <= False;
    endrule
    rule drive(!configuring && !inputEnded);
        UInt#(8) ordinal=(tx%32)/4;
        UInt#(8) head=ordinal==0 ? 3 : (ordinal<5 ? ordinal+3 : 7-ordinal);
        UInt#(8) value=(tx/32)*32+head*4+tx%4;
        StopToken st=tx%4==3 ? 3 : 2;
        ChannelMessageBody body=tx<64 ? tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(value)),st,2) : tagged Tag_EndToken;
        p3.recv.datain(pack(ChannelMessage {body:body,id:source}));
    endrule
    rule advance(!configuring && !inputEnded && p3.recv.accept());
        if (tx==64) inputEnded<=True;
        else tx<=tx+1;
    endrule
    rule feed0(!configuring);
        p0.recv.datain(q0.first());
    endrule
    rule dequeue0(!configuring && p0.recv.accept());
        q0.deq();
    endrule
    rule consume0(!configuring);
        if (p0.send[0].dataout() matches tagged Valid .bits) begin
            ChannelMessage msg=unpack(bits);
            UInt#(8) value=(received[0]/4)*32+0+received[0]%4;
            StopToken st=received[0]%4==3 ? 3 : 2;
            if (ended[0]) begin $display("FAIL duplicate End head 0"); $finish(1); end
            if (received[0]<8) begin
                if (msg.body != tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(value)),st,2)) begin
                    $display("FAIL payload/stop head 0 index %0d",received[0]); $finish(1);
                end
            end else if (msg.body != tagged Tag_EndToken) begin $display("FAIL End head 0"); $finish(1); end
            if (cycle%2!=0) begin
                p0.send[0].ack();
                if (received[0]==8) ended[0]<=True;
                else received[0]<=received[0]+1;
            end
        end
    endrule
    rule feed1(!configuring);
        p1.recv.datain(q1.first());
    endrule
    rule dequeue1(!configuring && p1.recv.accept());
        q1.deq();
    endrule
    rule forward1_0(!configuring);
        if (p1.send[1].dataout() matches tagged Valid .bits) begin
            q0.enq(bits); p1.send[1].ack();
        end
    endrule
    rule consume1(!configuring);
        if (p1.send[0].dataout() matches tagged Valid .bits) begin
            ChannelMessage msg=unpack(bits);
            UInt#(8) value=(received[1]/4)*32+4+received[1]%4;
            StopToken st=received[1]%4==3 ? 3 : 2;
            if (ended[1]) begin $display("FAIL duplicate End head 1"); $finish(1); end
            if (received[1]<8) begin
                if (msg.body != tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(value)),st,2)) begin
                    $display("FAIL payload/stop head 1 index %0d",received[1]); $finish(1);
                end
            end else if (msg.body != tagged Tag_EndToken) begin $display("FAIL End head 1"); $finish(1); end
            if (cycle%3!=0) begin
                p1.send[0].ack();
                if (received[1]==8) ended[1]<=True;
                else received[1]<=received[1]+1;
            end
        end
    endrule
    rule feed2(!configuring);
        p2.recv.datain(q2.first());
    endrule
    rule dequeue2(!configuring && p2.recv.accept());
        q2.deq();
    endrule
    rule forward2_1(!configuring);
        if (p2.send[1].dataout() matches tagged Valid .bits) begin
            q1.enq(bits); p2.send[1].ack();
        end
    endrule
    rule consume2(!configuring);
        if (p2.send[0].dataout() matches tagged Valid .bits) begin
            ChannelMessage msg=unpack(bits);
            UInt#(8) value=(received[2]/4)*32+8+received[2]%4;
            StopToken st=received[2]%4==3 ? 3 : 2;
            if (ended[2]) begin $display("FAIL duplicate End head 2"); $finish(1); end
            if (received[2]<8) begin
                if (msg.body != tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(value)),st,2)) begin
                    $display("FAIL payload/stop head 2 index %0d",received[2]); $finish(1);
                end
            end else if (msg.body != tagged Tag_EndToken) begin $display("FAIL End head 2"); $finish(1); end
            if (cycle%4!=0) begin
                p2.send[0].ack();
                if (received[2]==8) ended[2]<=True;
                else received[2]<=received[2]+1;
            end
        end
    endrule
    rule forward3_4(!configuring);
        if (p3.send[1].dataout() matches tagged Valid .bits) begin
            q4.enq(bits); p3.send[1].ack();
        end
    endrule
    rule forward3_2(!configuring);
        if (p3.send[2].dataout() matches tagged Valid .bits) begin
            q2.enq(bits); p3.send[2].ack();
        end
    endrule
    rule consume3(!configuring);
        if (p3.send[0].dataout() matches tagged Valid .bits) begin
            ChannelMessage msg=unpack(bits);
            UInt#(8) value=(received[3]/4)*32+12+received[3]%4;
            StopToken st=received[3]%4==3 ? 3 : 2;
            if (ended[3]) begin $display("FAIL duplicate End head 3"); $finish(1); end
            if (received[3]<8) begin
                if (msg.body != tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(value)),st,2)) begin
                    $display("FAIL payload/stop head 3 index %0d",received[3]); $finish(1);
                end
            end else if (msg.body != tagged Tag_EndToken) begin $display("FAIL End head 3"); $finish(1); end
            if (cycle%5!=0) begin
                p3.send[0].ack();
                if (received[3]==8) ended[3]<=True;
                else received[3]<=received[3]+1;
            end
        end
    endrule
    rule feed4(!configuring);
        p4.recv.datain(q4.first());
    endrule
    rule dequeue4(!configuring && p4.recv.accept());
        q4.deq();
    endrule
    rule forward4_5(!configuring);
        if (p4.send[1].dataout() matches tagged Valid .bits) begin
            q5.enq(bits); p4.send[1].ack();
        end
    endrule
    rule consume4(!configuring);
        if (p4.send[0].dataout() matches tagged Valid .bits) begin
            ChannelMessage msg=unpack(bits);
            UInt#(8) value=(received[4]/4)*32+16+received[4]%4;
            StopToken st=received[4]%4==3 ? 3 : 2;
            if (ended[4]) begin $display("FAIL duplicate End head 4"); $finish(1); end
            if (received[4]<8) begin
                if (msg.body != tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(value)),st,2)) begin
                    $display("FAIL payload/stop head 4 index %0d",received[4]); $finish(1);
                end
            end else if (msg.body != tagged Tag_EndToken) begin $display("FAIL End head 4"); $finish(1); end
            if (cycle%6!=0) begin
                p4.send[0].ack();
                if (received[4]==8) ended[4]<=True;
                else received[4]<=received[4]+1;
            end
        end
    endrule
    rule feed5(!configuring);
        p5.recv.datain(q5.first());
    endrule
    rule dequeue5(!configuring && p5.recv.accept());
        q5.deq();
    endrule
    rule forward5_6(!configuring);
        if (p5.send[1].dataout() matches tagged Valid .bits) begin
            q6.enq(bits); p5.send[1].ack();
        end
    endrule
    rule consume5(!configuring);
        if (p5.send[0].dataout() matches tagged Valid .bits) begin
            ChannelMessage msg=unpack(bits);
            UInt#(8) value=(received[5]/4)*32+20+received[5]%4;
            StopToken st=received[5]%4==3 ? 3 : 2;
            if (ended[5]) begin $display("FAIL duplicate End head 5"); $finish(1); end
            if (received[5]<8) begin
                if (msg.body != tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(value)),st,2)) begin
                    $display("FAIL payload/stop head 5 index %0d",received[5]); $finish(1);
                end
            end else if (msg.body != tagged Tag_EndToken) begin $display("FAIL End head 5"); $finish(1); end
            if (cycle%7!=0) begin
                p5.send[0].ack();
                if (received[5]==8) ended[5]<=True;
                else received[5]<=received[5]+1;
            end
        end
    endrule
    rule feed6(!configuring);
        p6.recv.datain(q6.first());
    endrule
    rule dequeue6(!configuring && p6.recv.accept());
        q6.deq();
    endrule
    rule forward6_7(!configuring);
        if (p6.send[1].dataout() matches tagged Valid .bits) begin
            q7.enq(bits); p6.send[1].ack();
        end
    endrule
    rule consume6(!configuring);
        if (p6.send[0].dataout() matches tagged Valid .bits) begin
            ChannelMessage msg=unpack(bits);
            UInt#(8) value=(received[6]/4)*32+24+received[6]%4;
            StopToken st=received[6]%4==3 ? 3 : 2;
            if (ended[6]) begin $display("FAIL duplicate End head 6"); $finish(1); end
            if (received[6]<8) begin
                if (msg.body != tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(value)),st,2)) begin
                    $display("FAIL payload/stop head 6 index %0d",received[6]); $finish(1);
                end
            end else if (msg.body != tagged Tag_EndToken) begin $display("FAIL End head 6"); $finish(1); end
            if (cycle%8!=0) begin
                p6.send[0].ack();
                if (received[6]==8) ended[6]<=True;
                else received[6]<=received[6]+1;
            end
        end
    endrule
    rule feed7(!configuring);
        p7.recv.datain(q7.first());
    endrule
    rule dequeue7(!configuring && p7.recv.accept());
        q7.deq();
    endrule
    rule consume7(!configuring);
        if (p7.send[0].dataout() matches tagged Valid .bits) begin
            ChannelMessage msg=unpack(bits);
            UInt#(8) value=(received[7]/4)*32+28+received[7]%4;
            StopToken st=received[7]%4==3 ? 3 : 2;
            if (ended[7]) begin $display("FAIL duplicate End head 7"); $finish(1); end
            if (received[7]<8) begin
                if (msg.body != tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(value)),st,2)) begin
                    $display("FAIL payload/stop head 7 index %0d",received[7]); $finish(1);
                end
            end else if (msg.body != tagged Tag_EndToken) begin $display("FAIL End head 7"); $finish(1); end
            if (cycle%9!=0) begin
                p7.send[0].ack();
                if (received[7]==8) ended[7]<=True;
                else received[7]<=received[7]+1;
            end
        end
    endrule
    rule finish_test(ended[0] && ended[1] && ended[2] && ended[3] && ended[4] && ended[5] && ended[6] && ended[7]);
        grace<=grace+1;
        if (grace==5) begin
            $display("ORDERED_ATTENTION_OUTPUT_PASS cycles=%0d: two batches, four tiles/head, depth20, stalls, End",cycle);
            $finish(0);
        end
    endrule
endmodule
