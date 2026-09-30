import Vector::*;
import StmtFSM::*;
import GetPut::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import SynthBSV_PMU::*;

// An unmapped remote release must not alias on-chip set zero. Fill the physical
// pool, release an unallocated VP, then require no extra lease and intact data.
module mkPMUUnmappedRemoteDeallocTest(Empty);
    let pmu <- mkSynthBSV_PMU(0, 0, 0, 0);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) allocated <- mkReg(0);
    Reg#(UInt#(32)) denials <- mkReg(0);
    Reg#(VPReference) page <- mkRegU;
    Reg#(VPReference) first_page <- mkRegU;
    Reg#(Bool) have_page <- mkReg(False);
    Reg#(Bool) checking <- mkReg(False);
    Reg#(UInt#(2)) received <- mkReg(0);
    rule tick; cycle <= cycle + 1; endrule
    rule watchdog(cycle > 20000);
        $fatal(1, "FAIL unmapped remote release watchdog");
    endrule
    rule credits;
        pmu.offchip_read_credit_grant(True);
        pmu.offchip_write_credit_grant(True);
    endrule
    function Action store(PMUFrameId idx, Tile value, Bool last) = action
        PMUTaggedTile tile = unpack(0);
        tile.t = value; tile.st = 0; tile.t_st = 4;
        pmu.noc_in.put(pack(msgStore(1, 0, vpRefToLoc(page, idx),
            tile, tagged Invalid, 0, 0, last, 4)));
    endaction;
    rule consume(checking);
        let bits <- pmu.noc_out.get;
        PMUNocMsg m = unpack(bits);
        if (!m.is_load || received > 1 || m.body.data.t != 10 + zeroExtend(pack(received))
            || m.body.data.st != 0 || m.body.data.t_st != 4)
            $fatal(1, "FAIL original page payload/metadata corrupted");
        if ((received == 0) != isValid(m.body.next))
            $fatal(1, "FAIL original page chain corrupted");
        received <= received + 1;
        if (received == 1) begin
            $display("PASS: unmapped remote release preserves capacity and live page data");
            $finish(0);
        end
    endrule
    mkAutoFSM(seq
        await(cycle > 1500);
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
                    denials <= 0; have_page <= True;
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
                $fatal(1, "FAIL insufficient hosted page pressure");
            $display("HOSTED_POOL allocated=%0d", allocated);
            // VP 1000 is in range but has never been granted in this test.
            pmu.in_dealloc[0].put(pack(msgDealloc(1, 0, makeVPRef(0, 0, 1000), 0, 0)));
        endaction
        delay(30);
        pmu.in_req_space[0].put(pack(msgReqSpace(1, 0)));
        action
            let bits <- pmu.out_rsp_space[0].get;
            PMURspSpaceMsg reply = unpack(bits);
            if (reply.body matches tagged Valid .s) begin
                $display("BAD EXTRA GRANT vp=%0d", s.loc.vp);
                $fatal(1, "FAIL unmapped release freed a live physical page");
            end else begin
                checking <= True;
                pmu.in_req_data[0].put(pack(msgReqLoad(1, 0, vpRefToLoc(first_page, 0), 0, 0)));
            end
        endaction
        await(False);
    endseq);
endmodule
