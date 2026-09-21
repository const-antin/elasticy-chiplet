package SourcePortCreditProbe;
import VCInterconnect::*;
import InterconnectTypes::*;
import Types::*;
import CommitIfc::*;
import StmtFSM::*;

module mkSourcePortCreditProbe(Empty);
    VCOutputUnitIfc output_unit <- mkVCOutputUnit(2, 2, 14, 0, 0, 4, 4, 2, 2);
    Reg#(UInt#(32)) cc <- mkReg(0);
    rule tick;
        cc <= cc + 1;
        if (cc > 100) begin $display("FAIL source port credit timeout"); $finish(1); end
    endrule
    Stmt test = seq
        action
            ChannelMessage cm = unpack(0);
            cm.body = tagged Tag_EndToken;
            output_unit.put(VCDataFlit {
                vc: 1, source_port: 3, eject_port: 2,
                src_x: 1, src_y: 1, x: 2, y: 2, data: pack(cm)
            });
        endaction
        action
            let value = output_unit.send.dataout;
            output_unit.send.ack;
        endaction
        action
            let credit <- output_unit.get_credit;
            if (credit.eject_port != 3 || credit.x != 1 || credit.y != 1) begin
                $display("FAIL credit addressed by VC instead of source port"); $finish(1);
            end
            $display("PASS independent source port credit addressing");
            $finish(0);
        endaction
    endseq;
    mkAutoFSM(test);
endmodule
endpackage
