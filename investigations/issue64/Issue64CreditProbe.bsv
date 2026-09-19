package Issue64CreditProbe;
import FIFOF::*;
import Vector::*;
import Types::*;
import Parameters::*;
import InterconnectTypes::*;
import VCInterconnect::*;
import CommitIfc::*;

function ChannelMessageBits payload(UInt#(32) n);
    ChannelMessage m = unpack(0);
    m.body = tagged Tag_Data tuple3(tagged Tag_Tile unpack(zeroExtend(pack(n))), unpack(0), unpack(0));
    return pack(m);
endfunction

(* synthesize *)
module mkIssue64CreditProbe(Empty);
    let fixedDst <- mkVCInputUnit(14, 1, 1, 0, 0, 0, 0, 9, 10, 0, 0);
    let alternating <- mkVCInputUnit(14, 1, 1, 0, 0, 0, 0, 9, 10, 0, 0);
    Vector#(4, VCInputUnitIfc) senders <- replicateM(mkVCInputUnit(14, 1, 1, 0, 0, 0, 0, 9, 10, 0, 0));
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) fixedDrained <- mkReg(0);
    Reg#(UInt#(32)) alternateDrained <- mkReg(0);
    Vector#(4, Reg#(UInt#(32))) faninDrained <- replicateM(mkReg(0));
    rule tick;
        cycle <= cycle + 1;
        if (cycle == 220) begin
            UInt#(32) total = 0;
            for (Integer i = 0; i < 4; i = i + 1) total = total + faninDrained[i];
            $display("NO RETURN CREDITS: fixed=%0d alternating=%0d four_senders=%0d", fixedDrained, alternateDrained, total);
            if (fixedDrained == 14 && alternateDrained == 200 && total == 56)
                $display("PASS direct-IU bypass and independent allowances (not a legal-handshake workload)");
            else $display("FAIL unexpected counts");
            $finish(0);
        end
    endrule
    rule inject_fixed (cycle < 200);
        fixedDst.recv.datain(DataWithTarget{x: 2, y: 2, data: payload(cycle)});
    endrule
    rule inject_alternate (cycle < 200);
        XLoc targetX = (cycle % 2 == 0) ? 2 : 3;
        alternating.recv.datain(DataWithTarget{x: targetX, y: 2, data: payload(cycle)});
    endrule
    rule drain_fixed;
        let f <- fixedDst.get_next();
        fixedDrained <= fixedDrained + 1;
    endrule
    rule drain_alternate;
        let f <- alternating.get_next();
        alternateDrained <= alternateDrained + 1;
    endrule
    for (Integer i = 0; i < 4; i = i + 1) begin
        rule inject_sender (cycle < 200);
            senders[i].recv.datain(DataWithTarget{x: 2, y: 2, data: payload(cycle)});
        endrule
        rule drain_sender;
            let f <- senders[i].get_next();
            faninDrained[i] <= faninDrained[i] + 1;
        endrule
    end
endmodule
endpackage
