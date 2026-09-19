package Issue64HOLProbe;
import FIFOF::*;
import Vector::*;
import Types::*;
import InterconnectTypes::*;
import VCInterconnect::*;
import CommitIfc::*;

function VCDataFlit flit(Bool control, VCID vc);
    ChannelMessage m = unpack(0);
    m.body = control ? tagged Tag_Response unpack(0) : tagged Tag_EndToken;
    return VCDataFlit{vc: vc, eject_port: 0, src_x: 1, src_y: 1, x: 2, y: 2, data: pack(m)};
endfunction

(* synthesize *)
module mkIssue64HOLProbe(Empty);
    let r <- mkVCChannelMessageRouter(2, 2);
    let ou <- mkVCOutputUnit(2, 2, 14, 0, 0, 9, 10, 0, 0);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) filled <- mkReg(0);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) controls <- mkReg(0);
    Reg#(Bool) released <- mkReg(False);

    rule tick;
        cycle <= cycle + 1;
    endrule
    rule check_before (cycle == 100);
            $display("BEFORE RELEASE: filled=%0d queued=%0d responses=%0d (only separate-VC response should pass)", filled, sent, controls);
            if (filled != 24 || sent != 3 || controls != 1) begin
                $display("FAIL expected same-VC head-of-line block"); $finish(0);
            end
    endrule
    rule check_after (cycle == 130);
            $display("AFTER RELEASE: responses=%0d", controls);
            if (controls == 2) $display("PASS reproduced shared-VC deadlock; independent VC and one-slot release unblock control");
            else $display("FAIL response still missing");
            $finish(0);
    endrule
    // Preload the actual output FIFO. Consumer waits for the vc=0 response.
    rule fill (filled < 24);
        ou.put_data(flit(False, 0)); filled <= filled + 1;
    endrule
    rule inject (filled == 24 && sent < 2);
        // Data then response enter the same physical direction/VC FIFO.
        // Third flit is a response in another VC: a positive bypass control.
        r.put_top_a(flit(sent != 0, 0));
        sent <= sent + 1;
    endrule
    rule inject_other_vc (sent == 2);
        r.ext_in[1].enq(flit(True, 1));
        sent <= 3;
    endrule
    rule route_data (filled == 24 && !vc_data_is_privileged(r.out_ext_0.dataout.data));
        let f = r.out_ext_0.dataout; r.out_ext_0.ack; ou.put_data(f);
    endrule
    rule route_ctrl (vc_data_is_privileged(r.out_ext_0.dataout.data));
        let f = r.out_ext_0.dataout; r.out_ext_0.ack; ou.put_ctrl(f);
    endrule
    rule consume_ctrl;
        let d = ou.send_ctrl.dataout; ou.send_ctrl.ack;
        $display("CONTROL delivered cycle=%0d payload=%h", cycle, d);
        controls <= controls + 1;
    endrule
    // External intervention breaks the wait cycle; no spontaneous drain before it.
    rule release_one (cycle > 100 && !released);
        let d = ou.send.dataout; ou.send.ack;
        $display("EXTERNAL RELEASE cycle=%0d payload=%h", cycle, d);
        released <= True;
    endrule
endmodule
endpackage
