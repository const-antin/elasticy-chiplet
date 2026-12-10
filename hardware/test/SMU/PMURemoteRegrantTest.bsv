import Vector::*;
import StmtFSM::*;
import GetPut::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import SynthBSV_PMU::*;

// Released and regranted hosted storage must not expose a previous terminal.
// Fill the physical page pool with short chains, return a lease, and read a new
// longer chain while its final NoC store is delayed. All traffic uses public
// interfaces; no completed virtual-page lease is overwritten in place.
module mkPMURemoteRegrantTest(Empty);
    let pmu <- mkSynthBSV_PMU(0, 0, 0, 0);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(VPReference) page <- mkRegU;
    Reg#(UInt#(4)) count <- mkReg(0);
    Reg#(Bool) checking <- mkReg(False);
    Reg#(Bool) final_stored <- mkReg(False);
    Reg#(Bool) bounded <- mkReg(False);
    Reg#(Bool) singleton <- mkReg(False);
    rule init_options(cycle == 0);
        let b <- $test$plusargs("bounded");
        let one <- $test$plusargs("singleton");
        bounded <= b || one;
        singleton <= one;
    endrule
    Reg#(VPReference) first_page <- mkRegU;
    Reg#(UInt#(16)) allocated <- mkReg(0);
    Reg#(UInt#(16)) denials <- mkReg(0);
    Reg#(Bool) have_page <- mkReg(False);
    rule tick; cycle <= cycle + 1; endrule
    rule watchdog(cycle > 40000);
        $fatal(1, "FAIL remote open tail timed out, received=%0d", count);
    endrule
    rule credits;
        pmu.offchip_read_credit_grant(True);
        pmu.offchip_write_credit_grant(True);
    endrule
    function Action store(PMUFrameId idx, Tile value, Bool last) = action
        PMUTaggedTile tile = unpack(0);
        tile.t = value;
        tile.st = 0;
        tile.t_st = 4;
        pmu.noc_in.put(pack(msgStore(1, 0, vpRefToLoc(page, idx),
            tile, tagged Invalid, 0, 0, last, 4)));
    endaction;
    rule consume(checking);
        let bits <- pmu.noc_out.get;
        PMUNocMsg m = unpack(bits);
        UInt#(4) final_index = singleton ? 0 : 2;
        if (!m.is_load || count > final_index || m.body.data.t != 20 + zeroExtend(pack(count)))
            $fatal(1, "FAIL remote response payload, count=%0d value=%0d", count, m.body.data.t);
        if (m.body.data.st != 0 || m.body.data.t_st != 4)
            $fatal(1, "FAIL remote response token metadata, count=%0d", count);
        if (count < final_index && !isValid(m.body.next))
            $fatal(1, "FAIL stale terminal on an open remote frame, count=%0d final_stored=%0d", count, final_stored);
        if (count < final_index &&& m.body.next matches tagged Valid .n)
            if (n.x != page.x || n.y != page.y || n.vp != page.vp
                || n.idx != truncate(count + 1))
                $fatal(1, "FAIL remote response successor, count=%0d", count);
        if (count == final_index && isValid(m.body.next))
            $fatal(1, "FAIL remote final frame has a successor");
        count <= count + 1;
        if (count == final_index) begin
            if (!final_stored) $fatal(1, "FAIL response precedes final store");
            $display("PASS: regranted remote page, tiles=%0d bounded=%0d singleton=%0d",
                     count + 1, bounded, singleton);
            $finish(0);
        end
    endrule
    mkAutoFSM(seq
        await(cycle > 1500);
        // Hold enough completed leases to exhaust the physical pool. A No
        // response may be transient while a prior grant/store finishes.
        while (allocated < fromInteger(valueOf(SETS)) && denials < 256) seq
            have_page <= False;
            pmu.in_req_space[0].put(pack(msgReqSpace(1, 0)));
            action
                let bits <- pmu.out_rsp_space[0].get;
                PMURspSpaceMsg reply = unpack(bits);
                if (reply.body matches tagged Valid .s) begin
                    page <= s.loc;
                    if (allocated == 0) first_page <= s.loc;
                    allocated <= allocated + 1;
                    denials <= 0;
                    have_page <= True;
                end else denials <= denials + 1;
            endaction
            if (have_page) seq
                store(0, 10, False);
                store(1, 11, True);
            endseq
            delay(8);
        endseq
        delay(30);
        action
            if (allocated != fromInteger(valueOf(SETS)))
                $fatal(1, "FAIL insufficient hosted-page pressure, allocated=%0d", allocated);
            $display("HOSTED_POOL allocated=%0d denials=%0d returning_vp=%0d", allocated, denials, first_page.vp);
            pmu.in_dealloc[0].put(pack(msgDealloc(1, 0, first_page, 0, 0)));
            have_page <= False;
            denials <= 0;
        endaction
        delay(30);
        while (!have_page && denials < 256) seq
            pmu.in_req_space[0].put(pack(msgReqSpace(1, 0)));
            action
                let bits <- pmu.out_rsp_space[0].get;
                PMURspSpaceMsg reply = unpack(bits);
                if (reply.body matches tagged Valid .s) begin
                    page <= s.loc;
                    have_page <= True;
                    $display("REGRANTED vp=%0d", s.loc.vp);
                end else denials <= denials + 1;
            endaction
            delay(8);
        endseq
        action
            if (!have_page) $fatal(1, "FAIL no regrant after returning a hosted page");
        endaction
        if (!singleton) seq
            store(0, 20, False);
            store(1, 21, False);
            delay(20);
        endseq
        action
            checking <= True;
            PMUReqDataMsg req = msgReqLoad(1, 0, vpRefToLoc(page, 0), 0, 0);
            req.body.frame_limit = bounded ? (singleton ? 1 : 3) : 0;
            req.body.discard_successor = bounded;
            pmu.in_req_data[0].put(pack(req));
        endaction
        // Final bounded reads must wait for the payload, then complete without
        // a successor even when the producer has not sent an EOS store.
        delay(80);
        action
            store(singleton ? 0 : 2, singleton ? 20 : 22, !bounded);
            final_stored <= True;
        endaction
        await(False);
    endseq);
endmodule
