import Vector::*;
import StmtFSM::*;
import GetPut::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import BSV_PMU::*;
import TestBase::*;

// Adapted from https://github.com/const-antin/elasticy/pull/34.
// Uses the verified integration's normal Bluesim harness and tile geometry.
// Remote stores for independent chains can arrive on consecutive cycles.
// Each terminal's NEXT_NONE must survive publication of the other chain.
module mkPMURemoteChainTerminationCore#(Bool reuseUnderBackpressure)(Test);
    let pmu <- mkBSV_PMU(0, 0, replicate(False), 0);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) count <- mkReg(0);
    Reg#(VPReference) a <- mkRegU;
    Reg#(VPReference) b <- mkRegU;
    Reg#(Bool) checking <- mkReg(False);
    rule tick; cycle <= cycle + 1; endrule
    rule watchdog (cycle > 20000); $fatal(1, "TIMEOUT remote output count=%0d", count); endrule
    rule credits;
        pmu.offchip_read_credit_grant(True);
        pmu.offchip_write_credit_grant(True);
    endrule
    function Action store(VPReference refid, PMUFrameId idx, Tile value, Bool last) = action
        PMUTaggedTile tile = unpack(0);
        tile.t = value;
        tile.st = 0;
        tile.t_st = 4;
        pmu.noc_in.put(pack(msgStore(1, 0, vpRefToLoc(refid, idx),
            tile, tagged Invalid,
            0, 0, last, 4)));
    endaction;
    rule consume (checking && (!reuseUnderBackpressure || cycle % 5 == 0));
        let bits <- pmu.noc_out.get;
        PMUNocMsg m = unpack(bits);
        if (m.is_load) begin
            Tile expected = zeroExtend(pack(count < 2 ? 10 + count :
                (count < 4 ? 18 + count : (count == 4 ? 30 : 40))));
            Bool terminal = count % 2 == 1 || count >= 4;
            if (count >= (reuseUnderBackpressure ? 6 : 4) || m.body.data.t != expected
                || m.body.data.st != 0 || m.body.data.t_st != 4
                || (terminal && isValid(m.body.next)))
                $fatal(1, "FAIL remote tail: index=%0d data=%0d has_next=%0d", count, m.body.data.t, isValid(m.body.next));
            count <= count + 1;
            if (count == 1)
                pmu.in_req_data[0].put(pack(msgReqLoad(1, 0, vpRefToLoc(b, 0), 0, 0)));
            if (count == 4)
                pmu.in_req_data[0].put(pack(msgReqLoad(1, 0, vpRefToLoc(b, 0), 0, 0)));
            if (count == (reuseUnderBackpressure ? 5 : 3)) begin
                $display("PASS: remote chain terminals, outputs=%0d reuse/backpressure=%0d", count + 1, reuseUnderBackpressure);
                $finish(0);
            end
        end
    endrule
    mkAutoFSM(seq
        await(cycle > 1000);
        pmu.in_req_space[0].put(pack(msgReqSpace(1, 0)));
        action
            let bits <- pmu.out_rsp_space[0].get;
            PMURspSpaceMsg r = unpack(bits);
            if (r.body matches tagged Valid .s) a <= s.loc;
            else $fatal(1, "No first allocation");
        endaction
        delay(10);
        pmu.in_req_space[0].put(pack(msgReqSpace(1, 0)));
        action
            let bits <- pmu.out_rsp_space[0].get;
            PMURspSpaceMsg r = unpack(bits);
            if (r.body matches tagged Valid .s) b <= s.loc;
            else $fatal(1, "No second allocation");
        endaction
        store(a, 0, 10, False);
        store(b, 0, 20, False);
        store(a, 1, 11, True);
        store(b, 1, 21, True);
        delay(20);
        action
            checking <= True;
            pmu.in_req_data[0].put(pack(msgReqLoad(1, 0, vpRefToLoc(a, 0), 0, 0)));
        endaction
        if (reuseUnderBackpressure) seq
            await(count == 4);
            // Reuse both hosted pages as singleton chains. Their head links
            // previously pointed at frame 1; exercise the separate head bank.
            store(a, 0, 30, True);
            store(b, 0, 40, True);
            delay(20);
            pmu.in_req_data[0].put(pack(msgReqLoad(1, 0, vpRefToLoc(a, 0), 0, 0)));
        endseq
        await(False);
    endseq);
endmodule

module mkPMURemoteChainTerminationTest(Test);
    let t <- mkPMURemoteChainTerminationCore(False);
    return t;
endmodule

module mkPMURemoteChainReuseTest(Test);
    let t <- mkPMURemoteChainTerminationCore(True);
    return t;
endmodule
