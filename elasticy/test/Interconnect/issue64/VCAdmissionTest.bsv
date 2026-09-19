package VCAdmissionTest;
import VCInterconnect::*;
import InterconnectTypes::*;
import Types::*;
import CommitIfc::*;
import Vector::*;
(* synthesize *)
module mkVCAdmissionTest(Empty);
    Vector#(4,VCRouterIfc#(ChannelMessageBits,4)) routers <- replicateM(mkVCChannelMessageRouter(2,2));
    Vector#(4,Reg#(UInt#(4))) stage <- replicateM(mkReg(0));
    Vector#(4,Reg#(UInt#(4))) drained <- replicateM(mkReg(0));
    Vector#(4,Reg#(Bool)) response <- replicateM(mkReg(False));
    Reg#(UInt#(32)) cycle <- mkReg(0);
    function VCDataFlit flit(Bool control, UInt#(4) seqno);
        ChannelMessage m = unpack(0);
        m.body = control ? tagged Tag_Response unpack(0) : tagged Tag_EndToken;
        return VCDataFlit {vc:control ? 1 : 0, eject_port:control ? 1 : 0,
            src_x:zeroExtend(seqno), src_y:1, x:2, y:2, data:pack(m)};
    endfunction
    rule tick;
        cycle <= cycle+1;
        if(cycle == 100) begin $display("FAIL admission/drain timeout"); $finish(1); end
    endrule
    rule inject_top(stage[0] < 4);
        let accepted <- routers[0].try_put_top_a(flit(stage[0] == 3,stage[0]));
        if(accepted != (stage[0] != 2)) begin
            $display("FAIL top selected-VC acceptance at stage %0d",stage[0]); $finish(1);
        end
        stage[0] <= stage[0]+1;
    endrule
    rule response_top(!response[0]);
        let f = routers[0].out_ext_1.dataout;
        if(f.vc != 1 || !vc_data_is_privileged(f.data)) begin $display("FAIL wrong response"); $finish(1); end
        routers[0].out_ext_1.ack;
        response[0] <= True;
    endrule
    rule drain_top(response[0]);
        let f = routers[0].out_ext_0.dataout;
        if(f.vc != 0 || f.src_x != zeroExtend(drained[0]) || drained[0] >= 2) begin
            $display("FAIL lost, reordered or duplicated data on top"); $finish(1);
        end
        routers[0].out_ext_0.ack;
        drained[0] <= drained[0]+1;
    endrule
    rule inject_bottom(stage[1] < 4);
        let accepted <- routers[1].try_put_bottom_a(flit(stage[1] == 3,stage[1]));
        if(accepted != (stage[1] != 2)) begin
            $display("FAIL bottom selected-VC acceptance at stage %0d",stage[1]); $finish(1);
        end
        stage[1] <= stage[1]+1;
    endrule
    rule response_bottom(!response[1]);
        let f = routers[1].out_ext_1.dataout;
        if(f.vc != 1 || !vc_data_is_privileged(f.data)) begin $display("FAIL wrong response"); $finish(1); end
        routers[1].out_ext_1.ack;
        response[1] <= True;
    endrule
    rule drain_bottom(response[1]);
        let f = routers[1].out_ext_0.dataout;
        if(f.vc != 0 || f.src_x != zeroExtend(drained[1]) || drained[1] >= 2) begin
            $display("FAIL lost, reordered or duplicated data on bottom"); $finish(1);
        end
        routers[1].out_ext_0.ack;
        drained[1] <= drained[1]+1;
    endrule
    rule inject_left(stage[2] < 4);
        let accepted <- routers[2].try_put_left_a(flit(stage[2] == 3,stage[2]));
        if(accepted != (stage[2] != 2)) begin
            $display("FAIL left selected-VC acceptance at stage %0d",stage[2]); $finish(1);
        end
        stage[2] <= stage[2]+1;
    endrule
    rule response_left(!response[2]);
        let f = routers[2].out_ext_1.dataout;
        if(f.vc != 1 || !vc_data_is_privileged(f.data)) begin $display("FAIL wrong response"); $finish(1); end
        routers[2].out_ext_1.ack;
        response[2] <= True;
    endrule
    rule drain_left(response[2]);
        let f = routers[2].out_ext_0.dataout;
        if(f.vc != 0 || f.src_x != zeroExtend(drained[2]) || drained[2] >= 2) begin
            $display("FAIL lost, reordered or duplicated data on left"); $finish(1);
        end
        routers[2].out_ext_0.ack;
        drained[2] <= drained[2]+1;
    endrule
    rule inject_right(stage[3] < 4);
        let accepted <- routers[3].try_put_right_a(flit(stage[3] == 3,stage[3]));
        if(accepted != (stage[3] != 2)) begin
            $display("FAIL right selected-VC acceptance at stage %0d",stage[3]); $finish(1);
        end
        stage[3] <= stage[3]+1;
    endrule
    rule response_right(!response[3]);
        let f = routers[3].out_ext_1.dataout;
        if(f.vc != 1 || !vc_data_is_privileged(f.data)) begin $display("FAIL wrong response"); $finish(1); end
        routers[3].out_ext_1.ack;
        response[3] <= True;
    endrule
    rule drain_right(response[3]);
        let f = routers[3].out_ext_0.dataout;
        if(f.vc != 0 || f.src_x != zeroExtend(drained[3]) || drained[3] >= 2) begin
            $display("FAIL lost, reordered or duplicated data on right"); $finish(1);
        end
        routers[3].out_ext_0.ack;
        drained[3] <= drained[3]+1;
    endrule
    rule done(cycle == 50);
        for(Integer i=0;i<4;i=i+1)
            if(!response[i] || drained[i] != 2) begin $display("FAIL missing response/data direction=%0d response=%0d drained=%0d",i,response[i],drained[i]); $finish(1); end
        $display("PASS four ingress directions: full VC rejected, other VC delivered, data preserved in order");
        $finish(0);
    endrule
endmodule
endpackage
