package CommHandshakeProbe;
import Vector::*;
import FIFOF::*;
import Parameters::*;
import Types::*;
import Configs::*;
import Reconfigurable_Any::*;
import CommPSGDatapath::*;
import HandshakeInput::*;

(* synthesize *)
module mkCommHandshakeProbe(Empty);
`ifdef FIXED
    Vector#(12,FIFOF#(ChannelMessageBits)) inputs <- replicateM(mkCommPortFIFO);
    Vector#(12,FIFOF#(ChannelMessageBits)) outputs <- replicateM(mkCommPortFIFO);
`else
    Vector#(12,FIFOF#(ChannelMessageBits)) inputs <- replicateM(mkSizedFIFOF(20));
    Vector#(12,FIFOF#(ChannelMessageBits)) outputs <- replicateM(mkSizedFIFOF(20));
`endif
    Vector#(12,FIFOF#(ChannelMessageBits)) ingress <- replicateM(mkSizedFIFOF(2));
    Vector#(12,FIFOF#(ChannelMessageBits)) fabric_ingress <- replicateM(mkSizedFIFOF(2));
    Vector#(12,InputHandshake_IFC) handshakes=newVector;
    for(Integer i=0;i<12;i=i+1)
        handshakes[i] <- mkInputHandshake(ingress[i],inputs[i],Location{x:9,y:0});
    let sid=StreamID{id:0,compute_type:ComputeType_COMM};
    Reg#(Maybe#(GlobalPortID)) own <- mkReg(tagged Valid GlobalPortID{sid:sid,pid:0});
    let dut <- mkCommPSGDatapath(inputs,outputs,own);
    Reg#(Bool) configuring <- mkReg(True);
    Reg#(Bool) second <- mkReg(False);
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Vector#(12,Reg#(UInt#(8))) tx <- replicateM(mkReg(0));
    Vector#(12,Reg#(UInt#(8))) rx <- replicateM(mkReg(0));
    rule tick;
        cycle<=cycle+1;
        if(cycle==3000) begin $display("FAIL COMM timeout"); $finish(1); end
    endrule
    rule configure(configuring);
        ReconfigurableCOMM_Config c=unpack(0);
        c.id=sid;
        c.metadata=replicate(tagged Invalid); c.arithmetic=replicate(tagged Invalid);
        c.routes=replicate(tagged Invalid); c.targets=replicate(tagged Invalid);
        c.placement=tagged Invalid; c.ready=False; c.order_index=0;
        for(Integer i=0;i<10;i=i+1) begin
            Vector#(4,Maybe#(LocalPortID)) out=replicate(tagged Invalid); out[0]=tagged Valid 0;
            c.metadata[i]=tagged Valid tagged Tag_Broadcast BroadcastConfig{input_idx:0,output_idx:out};
        end
        for(Integer i=0;i<2;i=i+1)
            c.arithmetic[i]=tagged Valid tagged Tag_UnaryMap UnaryMapConfig{opc:MUL_CONST_U64,input_idx:0,output_idx:0,constant:1};
        for(Integer i=0;i<12;i=i+1) begin
            // Reverse the operator assignment on reconfiguration; external
            // output lane still identifies the original input stream.
            Integer slot=11-i;
            if(second) begin
                c.routes[12+4*i]=tagged Valid fromInteger(slot);
                c.routes[slot]=tagged Valid fromInteger(12+4*i);
            end else begin
                c.routes[12+4*i]=tagged Valid fromInteger(i);
                c.routes[i]=tagged Valid fromInteger(12+4*i);
            end
            tx[i]<=0; rx[i]<=0; handshakes[i].set_always_active(True);
        end
        dut.configure(c); configuring<=False;
    endrule
    for(Integer i=0;i<12;i=i+1) begin
        // Match the real group's ingress staging, including the explicit
        // full-FIFO guard that prevents a producer no-op starving its consumer.
        rule merge_port_input(fabric_ingress[i].notEmpty && ingress[i].notFull);
            ingress[i].enq(fabric_ingress[i].first);
            fabric_ingress[i].deq;
        endrule
        rule feed(!configuring && tx[i]<33 && cycle>fromInteger(4*i));
            UInt#(64) value=fromInteger(i*100)+zeroExtend(tx[i]);
            ChannelMessageBody body=tx[i]==32 ? tagged Tag_EndToken : tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(value)),tx[i]%4==3 ? 2 : 1,1);
            fabric_ingress[i].enq(pack(ChannelMessage{id:GlobalPortID{sid:sid,pid:fromInteger(i)},body:body}));
            tx[i]<=tx[i]+1;
        endrule
        rule drain(!configuring && (i!=11 || cycle>100) && cycle%fromInteger(i+2)!=0);
            let msg=unpack(outputs[i].first);
            UInt#(64) value=fromInteger(i*100)+zeroExtend(rx[i]);
            ChannelMessageBody expected=rx[i]==32 ? tagged Tag_EndToken : tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(value)),rx[i]%4==3 ? 2 : 1,1);
            if(msg.body!=expected || rx[i]>=33) begin $display("FAIL COMM lane=%0d index=%0d",i,rx[i]); $finish(1); end
            outputs[i].deq; rx[i]<=rx[i]+1;
        endrule
    end
    rule complete(!configuring && dut.finished);
        Bool done=True;
        for(Integer i=0;i<12;i=i+1) done=done && rx[i]==33;
        if(!done) begin $display("FAIL COMM premature finished"); $finish(1); end
        if(second) begin $display("COMM_PSG_DATAPATH_PASS cycles=%0d",cycle); $finish(0); end
        else begin second<=True; configuring<=True; end
    endrule
endmodule
endpackage
