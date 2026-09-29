import Vector::*;
import StmtFSM::*;
import GetPut::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import SynthBSV_PMU::*;

// NEXT_SET can precede or follow its predecessor's final payload. A full
// non-EOS page must wait for both and preserve its link under backpressure.
module mkPMURemoteLinkCommitTest(Empty);
    let pmu <- mkSynthBSV_PMU(0, 0, 0, 0);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(VPReference) a <- mkRegU;
    Reg#(VPReference) b <- mkRegU;
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(Bool) checking <- mkReg(False);
    Reg#(Bool) final_stored <- mkReg(False);
    Reg#(Bool) late_link <- mkReg(False);
    UInt#(32) frames = fromInteger(valueOf(FRAMES_PER_SET));
    rule tick; cycle <= cycle + 1; endrule
    rule options(cycle == 0);
        let late <- $test$plusargs("late_link");
        late_link <= late;
    endrule
    rule watchdog(cycle > 20000);
        $fatal(1, "FAIL remote link commit timed out, received=%0d", received);
    endrule
    rule credits;
        pmu.offchip_read_credit_grant(True);
        pmu.offchip_write_credit_grant(True);
    endrule
    function Action store(VPReference page, PMUFrameId idx, Tile value, Bool last) = action
        PMUTaggedTile tile = unpack(0);
        tile.t = value;
        tile.st = 0;
        tile.t_st = 4;
        pmu.noc_in.put(pack(msgStore(1, 0, vpRefToLoc(page, idx),
            tile, tagged Invalid, 0, 0, last, 4)));
    endaction;
    rule consume(checking && cycle % 5 == 0);
        let bits <- pmu.noc_out.get;
        PMUNocMsg m = unpack(bits);
        Tile expected = received == frames ? 200 : zeroExtend(pack(100 + received));
        if (!m.is_load || received > frames || m.body.data.t != expected
            || m.body.data.st != 0 || m.body.data.t_st != 4)
            $fatal(1, "FAIL remote link payload/metadata, received=%0d", received);
        if (received < frames) begin
            VPStorageLoc next_loc = received + 1 == frames
                ? vpRefToLoc(b, 0) : vpRefToLoc(a, unpack(truncate(pack(received + 1))));
            if (m.body.next != tagged Valid next_loc)
                $fatal(1, "FAIL remote link successor, received=%0d", received);
            if (received + 1 == frames) begin
                if (!final_stored) $fatal(1, "FAIL final payload not committed");
                pmu.in_req_data[0].put(pack(msgReqLoad(1, 0, vpRefToLoc(b, 0), 0, 0)));
            end
        end else begin
            if (isValid(m.body.next)) $fatal(1, "FAIL successor chain did not terminate");
            $display("PASS: remote link commit, tiles=%0d late_link=%0d", received + 1, late_link);
            $finish(0);
        end
        received <= received + 1;
    endrule
    mkAutoFSM(seq
        await(cycle > 1500);
        pmu.in_req_space[0].put(pack(msgReqSpace(1, 0)));
        action
            let bits <- pmu.out_rsp_space[0].get;
            PMURspSpaceMsg reply = unpack(bits);
            if (reply.body matches tagged Valid .s) a <= s.loc;
            else $fatal(1, "FAIL no first lease");
        endaction
        delay(10);
        pmu.in_req_space[0].put(pack(msgReqSpace(1, 0)));
        action
            let bits <- pmu.out_rsp_space[0].get;
            PMURspSpaceMsg reply = unpack(bits);
            if (reply.body matches tagged Valid .s) b <= s.loc;
            else $fatal(1, "FAIL no second lease");
        endaction
        store(b, 0, 200, True);
        while (sent + 1 < frames) action
            store(a, unpack(truncate(pack(sent))), zeroExtend(pack(100 + sent)), False);
            sent <= sent + 1;
        endaction
        if (!late_link)
            pmu.in_upd[0].put(pack(msgUpdNext(1, 0,
                vpRefToLoc(a, fromInteger(valueOf(FRAMES_PER_SET) - 1)), b, 0, 0)));
        action
            checking <= True;
            pmu.in_req_data[0].put(pack(msgReqLoad(1, 0, vpRefToLoc(a, 0), 0, 0)));
        endaction
        delay(80);
        action
            store(a, fromInteger(valueOf(FRAMES_PER_SET) - 1), zeroExtend(pack(99 + frames)), False);
            final_stored <= True;
        endaction
        if (late_link) seq
            delay(80);
            pmu.in_upd[0].put(pack(msgUpdNext(1, 0,
                vpRefToLoc(a, fromInteger(valueOf(FRAMES_PER_SET) - 1)), b, 0, 0)));
        endseq
        await(False);
    endseq);
endmodule
