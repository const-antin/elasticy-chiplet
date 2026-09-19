package VCCornerTest;
import VCInterconnect::*;
import InterconnectTypes::*;
import Types::*;
import Vector::*;
import CommitIfc::*;
(* synthesize *)
module mkVCCornerTest(Empty);
    Vector#(3,VCInterconnectIfc#(1,1,4)) ic <- replicateM(mkVCInterconnect(14,0,0));
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Vector#(3,Reg#(UInt#(32))) received <- replicateM(mkReg(0));
    rule tick;
        cycle <= cycle+1;
        if(cycle == 100) begin
            if(received[0] == 14 && received[1] == 14 && received[2] == 88) $display("PASS global/offset chip slices spend credits; legacy scheduler remains exempt");
            else $display("FAIL origin counts %0d %0d %0d, expected 14 14 88",received[0],received[1],received[2]);
            $finish(0);
        end
    endrule
    rule locate(cycle == 0);
        ic[0].set_topology(3,3,0,0);
        ic[1].set_topology(3,3,2,2);
        ic[2].set_location(3,3);
    endrule
    for(Integer i=0;i<3;i=i+1) begin
    rule send_data(cycle > 1 && cycle < 90);
        ChannelMessage m = unpack(0);
        m.body = tagged Tag_EndToken;
        ic[i].recv[0][0][0].datain(DataWithTarget{x:4,y:3,data:pack(m)});
    endrule
    rule drain;
        let f = ic[i].data_edge_right[0].out_0.dataout;
        ic[i].data_edge_right[0].out_0.ack;
        if(f.x == 4 && f.y == 3) received[i] <= received[i]+1;
        else begin $display("FAIL wrong destination"); $finish(1); end
    endrule
    end
endmodule
endpackage
