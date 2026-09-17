import TestBase::*;
import ReconfigurableMemoryUnit::*;
import Types::*;
import Parameters::*;
import Configs::*;
import FIFOF::*;
import FIFO::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Vector::*;
import ConfigReg::*;

// GH #17: "PMU Performance far from II=1 on small inner-loop shapes".
//
// Reproduces elasticy/PMUPerformance.bsv (commit 9394935) in isolation: a single
// RMU bufferizing out_shape [d0, d1, d2, d3, d4] at rank=1, repeat count 0. The
// two innermost dims are 1 and 2, so a rank=1 bufferize closes a set every 2
// tiles -- that is the "small inner-loop shape" of the issue.
//
// The system-level version routes the read token out of the tile, through a
// RepeatStatic meta node and the VC interconnect, and back into the same PMU.
// Here the token output is looped straight back into the token input, so the
// measured II sees ONLY the PMU's own store/read pipeline -- and it already
// reproduces the reported II=2.5 exactly, so nothing in the interconnect or the
// meta-node loop is implicated.
//
// FINDINGS (measured with this harness):
//
//   II = 1 + 3/n   where n = tiles per closed set (= product of dims at rank<=1)
//
//     n=2 -> 2.496 (issue's shape)   n=4 -> 1.738    n=8 -> 1.368
//     model:  2.500                        1.750           1.375
//
// The 3 cycles are a FIXED per-set bubble in the read path; within a set the
// read runs at a true II=1 (for n>=4 the delta histogram is almost all 1s).
// Per closed set, with T = the cycle the set's last tile is acked out:
//
//   T+0  do_ack retires the last tile and consumes the lookahead token, so the
//        next set's head only lands in rg_next_pending_load here. The next set's
//        first load therefore cannot issue until T+1 -- even though the token
//        itself arrived ~4 cycles earlier (see the TOKEN_LOOKAHEAD trace). The
//        blocker is phase8_consume_lookahead / do_ack being gated on
//        rg_next_to_dequeue, the single read cursor that stays Valid for the
//        whole set: load issue and tile hand-out are fused, so loads cannot run
//        ahead into set k+1 while set k is still draining.        --> 1 cycle
//   T+2  drain_pending_ack_dealloc fires to free the set just read (it writes
//        NEXT_PENDING into mem_nk and returns the set to the freelist). mem_nk
//        is a plain RegFile -- ONE write port -- so this rule both
//        `preempts phase7_store` (BSV_PMU.bsv:3384) and blocks
//        phase8_issue_load_req. One store AND one load issue lost.  --> 1 cycle
//   ...  the remaining slack is the ISSUE -> LOAD RSP -> DATA_OUT BRAM pipeline
//        draining at the set boundary, for the same reason as T+0.  --> 1 cycle
//
// The write path has its own, smaller floor of 1 + 1/n, visible in the fill
// phase before any reads start (stores at 1,2,1,2,... = II 1.5 for n=2): every
// set close sets rg_emit_cooldown, which blocks phase7_store for one cycle so
// drain_emit_nk_none can spend the single mem_nk write port on the NEXT_NONE
// terminator. In steady state the read path is the binding constraint and the
// store path is throttled to match it through the single-entry
// rg_pending_token_out slot.
//
// So: to reach II=1, the read path must be able to issue loads for set k+1
// while set k is still draining (split the load-issue cursor from the hand-out
// cursor), and the per-set mem_nk housekeeping writes must stop stealing cycles
// from phase7_store / phase8_issue_load_req (bank mem_nk by frame index, or move
// the NEXT_PENDING scrub to allocation time, which already runs in a spare cycle
// -- see PREFETCH_ALLOC in the trace).
//
// Reproduce: make lightning TOPFILE=test/PMUIssue17IITest.bsv \
//                           TOPMODULE=mkPMUIssue17IITest
// Sweep n by editing d4 below.
//
// [timeout_minutes=10]
module mkPMUIssue17IITest(Test);

    // Outer dim shortened from the issue's 32 so the run stays log-sized; the
    // inner-loop structure (what the issue is about) is unchanged.
    UInt#(32) d0 = 2;
    UInt#(32) d1 = 8;
    UInt#(32) d2 = 12;
    UInt#(32) d3 = 1;
    UInt#(32) d4 = 2;
    UInt#(32) num_tiles = d0 * d1 * d2 * d3 * d4;

    // Token loop-back buffer. Sized (not bypass) so enq+deq can both happen in
    // the same cycle -- a 1-element FIFOF would itself cap the token rate at one
    // per two cycles and confound the measurement.
    Integer token_loop_depth = 4;

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) fifos_in <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) fifos_out <- replicateM(mkBypassFIFOF);

    FIFOF#(ChannelMessageBits) neighbor_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) neighbor_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 });
    let memory_unit <- mkMemoryUnit(fifos_in, fifos_out, my_id, 0, 0, 0,
                                   neighbor_in, neighbor_out, replicate(False));

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };

    Reg#(UInt#(32)) cycle <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles;
        cycle <= cycle + 1;
    endrule

    Reg#(Bool) running <- mkReg(False);

    // ---------------- producer ----------------
    // st / t_st exactly as mkAR_Linear's stopOf / logicalTileStop compute them
    // for out_shape [d0,d1,d2,d3,d4] (dim 0 outermost).
    Reg#(UInt#(32)) gen_ctr <- mkReg(0);

    function StopToken st_of(UInt#(32) n);
        UInt#(32) i4 = n % d4;
        UInt#(32) i2 = (n / (d4 * d3)) % d2;
        UInt#(32) i1 = (n / (d4 * d3 * d2)) % d1;
        UInt#(32) i0 = (n / (d4 * d3 * d2 * d1)) % d0;
        StopToken st = 0;
        if (i4 + 1 == d4) begin
            st = 2;                                  // closes d4 then d3 (extent 1)
            if (i2 + 1 == d2) begin
                st = 3;
                if (i1 + 1 == d1) begin
                    st = 4;
                    if (i0 + 1 == d0) st = 5;
                end
            end
        end
        return st;
    endfunction

    function TileSt tst_of(UInt#(32) n);
        UInt#(32) i2 = (n / (d4 * d3)) % d2;
        UInt#(32) i1 = (n / (d4 * d3 * d2)) % d1;
        UInt#(32) i0 = (n / (d4 * d3 * d2 * d1)) % d0;
        TileSt t = 0;
        if (i2 + 1 == d2) begin
            t = 1;
            if (i1 + 1 == d1) begin
                t = 2;
                if (i0 + 1 == d0) t = 3;
            end
        end
        return t;
    endfunction

    // Never starves: offers a tile every cycle for as long as the PMU accepts.
    rule produce (running && gen_ctr < num_tiles);
        Tile data = extend(pack(gen_ctr));
        fifos_in[0].enq(pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile data,
                                         st_of(gen_ctr), tst_of(gen_ctr)),
            id: gid }));
        gen_ctr <= gen_ctr + 1;
    endrule

    rule produce_end (running && gen_ctr == num_tiles);
        fifos_in[0].enq(pack(ChannelMessage { body: tagged Tag_EndToken, id: gid }));
        gen_ctr <= gen_ctr + 1;
    endrule

    // ---------------- token loop-back: out port 0 -> in port 1 ----------------
    FIFOF#(ChannelMessageBits) token_loop <- mkSizedFIFOF(token_loop_depth);
    Reg#(UInt#(32)) tokens_looped <- mkReg(0);

    rule token_out;
        token_loop.enq(fifos_out[0].first);
        fifos_out[0].deq;
        tokens_looped <= tokens_looped + 1;
    endrule

    rule token_in;
        fifos_in[1].enq(token_loop.first);
        token_loop.deq;
    endrule

    // ---------------- consumer / II measurement ----------------
    Reg#(UInt#(32)) recv_ctr    <- mkReg(0);
    Reg#(UInt#(32)) first_cycle <- mkReg(0);
    Reg#(UInt#(32)) last_cycle  <- mkReg(0);
    Reg#(UInt#(32)) prev_cycle  <- mkConfigReg(0);
    Reg#(UInt#(32)) gap_bins_1  <- mkReg(0);   // back-to-back (delta == 1)
    Reg#(UInt#(32)) gap_bins_2  <- mkReg(0);
    Reg#(UInt#(32)) gap_bins_3  <- mkReg(0);
    Reg#(UInt#(32)) gap_bins_4p <- mkReg(0);
    Reg#(Bool)      saw_end     <- mkReg(False);

    rule consume (fifos_out[1].notEmpty && !saw_end);
        ChannelMessage m = unpack(fifos_out[1].first);
        fifos_out[1].deq;
        if (m.body matches tagged Tag_Data {.d, .st, .tst}) begin
            if (recv_ctr == 0) first_cycle <= cycle;
            else begin
                let delta = cycle - prev_cycle;
                if (delta <= 1)      gap_bins_1  <= gap_bins_1 + 1;
                else if (delta == 2) gap_bins_2  <= gap_bins_2 + 1;
                else if (delta == 3) gap_bins_3  <= gap_bins_3 + 1;
                else                 gap_bins_4p <= gap_bins_4p + 1;
            end
            prev_cycle <= cycle;
            last_cycle <= cycle;
            recv_ctr <= recv_ctr + 1;
            $display("[II] cycle %0d tile %0d st=%0d t_st=%0d", cycle, recv_ctr, st, tst);
        end else begin
            saw_end <= True;
            $display("[II] cycle %0d END after %0d tiles", cycle, recv_ctr);
        end
    endrule

    Reg#(UInt#(32)) watchdog <- mkReg(0);
    rule tick;
        watchdog <= watchdog + 1;
        if (watchdog > 2000000) begin
            $display("FAIL: TIMEOUT (recv=%0d of %0d)", recv_ctr, num_tiles);
            $finish(1);
        end
    endrule

    mkAutoFSM(seq
        action
            let x <- memory_unit.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
                rank: 1,
                data_input_idx: 0,
                token_output_idx: 0,
                token_input_idx: 1,
                data_output_idx: 1,
                storage_limit: 64,
                evict_priority: tagged Valid 3,
                accum_rank: tagged Invalid,
                repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: True },
                parallel: tagged Invalid,
                accum_reduces_t_st_level: False,
                token_promotes_t_st_level: False,
                passthrough: False
            });
            $display("config result: ", fshow(x));
        endaction
        action running <= True; endaction
        await(saw_end);
        action
            UInt#(32) span = last_cycle - first_cycle;
            $display("========================================================");
            $display("GH#17 II report: shape [%0d,%0d,%0d,%0d,%0d] rank=1", d0, d1, d2, d3, d4);
            $display("  tiles out      : %0d (expected %0d)", recv_ctr, num_tiles);
            $display("  first/last cyc : %0d / %0d  (span %0d)", first_cycle, last_cycle, span);
            $display("  tokens looped  : %0d", tokens_looped);
            $display("  II x1000       : %0d   (span*1000/(tiles-1))",
                     (recv_ctr > 1) ? (span * 1000) / (recv_ctr - 1) : 0);
            $display("  delta histogram: 1=%0d  2=%0d  3=%0d  >=4=%0d",
                     gap_bins_1, gap_bins_2, gap_bins_3, gap_bins_4p);
            $display("========================================================");
            if (recv_ctr != num_tiles) begin
                $display("FAIL: got %0d tiles, expected %0d", recv_ctr, num_tiles);
                $finish(1);
            end
        endaction
        $finish(0);
    endseq);
endmodule
