package CacheSharedL2Test;

// ============================================================================
// Liveness under a CONTENDED shared L2.
//
// The missing rung between "one memory unit with a private L2 stub" (every
// parity test here) and "48 PMUs behind 4 L2 ports across a DAM seam" (the
// real chip). Several units share one service engine, so a unit's request
// queues sit full while the others are served.
//
// That pressure is the point. Raising a private stub's latency does NOT
// reproduce it -- the single client is never made to wait behind anyone else,
// so its queues never fill, so any rule that needs a read response and
// write-queue space AT THE SAME TIME always gets both. accum_drain_rsp and
// accum_rmw_rsp in CachePMU are exactly that shape.
//
// This is a liveness test, not a parity test: it cannot run on the PMU
// backend, which has no toL2 to share. A hang is a bug whichever backend it
// happens on, and the fabric and program are identical between them, so a hang
// here is the cache's.
//
// The configuration is the one the hung unit in flash decode C=1 was running
// (config_51): rank 2, accum_rank 4, accum_reduces_t_st_level.
// ============================================================================

import Vector::*;
import List::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Connectable::*;
import ClientServer::*;
import Configs::*;
import Types::*;
import Parameters::*;
import CacheTypes::*;
import CacheImports::*;
import L2Stub::*;
import ReconfigurableMemoryUnit::*;

typedef 3 NUNITS;

(* synthesize *)
module mkCacheSharedL2Test(Empty);
    Vector#(NUNITS, Server#(CacheLineReq#(L1_LINE_SIZE), CacheLineResp#(L1_LINE_SIZE)))
        l2 <- mkSharedL2Stub(valueOf(NUNITS), 40);

    Vector#(NUNITS, Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits))) ins  <- replicateM(replicateM(mkFIFOF));
    Vector#(NUNITS, Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits))) outs <- replicateM(replicateM(mkBypassFIFOF));
    Vector#(NUNITS, FIFOF#(ChannelMessageBits)) nbi <- replicateM(mkFIFOF);
    Vector#(NUNITS, FIFOF#(ChannelMessageBits)) nbo <- replicateM(mkFIFOF);
    Vector#(NUNITS, Reg#(Maybe#(GlobalPortID))) ids <- replicateM(mkReg(tagged Invalid));

    Reg#(UInt#(32)) cyc      <- mkReg(0);
    Reg#(UInt#(32)) produced <- mkReg(0);
    Reg#(UInt#(32)) last_out <- mkReg(0);
    // Inputs actually accepted, summed over units. A stall is "no output while
    // input remains unaccepted"; without this the detector also fires when the
    // test has simply finished, which it did on the first run.
    Vector#(NUNITS, Reg#(UInt#(16))) accepted <- replicateM(mkReg(0));

    (* no_implicit_conditions, fire_when_enabled *)
    rule tick; cyc <= cyc + 1; endrule

    ReconfigurableMemoryUnitConfig cfg = tagged Tag_Bufferize BufferizeConfig {
        size_hint: 0, passthrough: False, rank: 2,
        data_input_idx: 0, token_input_idx: 1,
        token_output_idx: 0, data_output_idx: 1,
        storage_limit: 5, evict_priority: tagged Valid 4,
        accum_rank: tagged Valid 4,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: True,
        token_promotes_t_st_level: False };

    for (Integer u = 0; u < valueOf(NUNITS); u = u + 1) begin
        let unit <- mkMemoryUnit(ins[u], outs[u], ids[u], fromInteger(u), 0, 0,
                                 nbi[u], nbo[u], replicate(False));
        mkConnection(unit.toL2, l2[u]);

        GlobalPortID gid = GlobalPortID {
            sid: StreamID { id: fromInteger(u), compute_type: ComputeType_PMU }, pid: 0 };

        // Refs loop straight back, dealloc set.
        FIFOF#(ChannelMessageBits) loop <- mkFIFOF;
        rule cap (outs[u][0].notEmpty); loop.enq(outs[u][0].first); outs[u][0].deq; endrule
        rule inj (loop.notEmpty && ins[u][1].notFull);
            let raw = loop.first; loop.deq;
            ChannelMessage m = unpack(raw);
            if (m.body matches tagged Tag_Data .t) begin
                let {inner, st, t_st} = t;
                if (inner matches tagged Tag_Ref .r) begin
                    ChannelMessage o = m;
                    o.body = tagged Tag_Data tuple3(tagged Tag_Ref tuple2(tpl_1(r), True), st, t_st);
                    ins[u][1].enq(pack(o));
                end
            end else
                ins[u][1].enq(raw);
        endrule

        rule drain (outs[u][1].notEmpty);
            outs[u][1].deq;
            produced <= produced + 1;
            last_out <= cyc;
        endrule

        // Fill tile then drain trigger, repeatedly: groups of one, exactly the
        // shape the fabric's accumulator runs.
        Reg#(UInt#(16)) sent = accepted[u];
        rule feed (isValid(ids[u]) && cyc > 20 && sent < 1200 && ins[u][0].notFull);
            Bool trigger = (sent % 2 == 1);
            ins[u][0].enq(pack(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile scalar_to_tile(1),
                                             trigger ? 4 : 2, trigger ? 3 : 0),
                id: gid }));
            sent <= sent + 1;
        endrule

        rule setid (cyc == 5); ids[u] <= tagged Valid gid; endrule
        rule setcfg (cyc == 10); let x <- unit.set_new_config(tagged Valid cfg); endrule
    end

    // A stall is the result: no output for a long stretch while work remains.
    function UInt#(32) totalAccepted();
        UInt#(32) t = 0;
        for (Integer i = 0; i < valueOf(NUNITS); i = i + 1) t = t + extend(accepted[i]);
        return t;
    endfunction
    UInt#(32) target = fromInteger(valueOf(NUNITS) * 1200);

    // A genuine stall: output has stopped while input is still outstanding.
    rule stalled (cyc > 30 && (cyc - last_out) > 6000 && totalAccepted() < target);
        $display("SHARED_L2 STALLED produced=%0d accepted=%0d/%0d at cycle %0d (last output %0d)",
                 produced, totalAccepted(), target, cyc, last_out);
        $finish(0);
    endrule
    rule finished (totalAccepted() >= target && (cyc - last_out) > 6000);
        $display("SHARED_L2 COMPLETED produced=%0d accepted=%0d", produced, totalAccepted());
        $finish(0);
    endrule
    rule timeout (cyc > 400000);
        $display("SHARED_L2 TIMEOUT produced=%0d accepted=%0d/%0d", produced, totalAccepted(), target);
        $finish(0);
    endrule
endmodule

endpackage
