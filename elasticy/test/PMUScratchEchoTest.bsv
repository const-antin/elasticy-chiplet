import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;
import PMUTypes::*;
import GetPut::*;
import Connectable::*;
import ConfigReg::*;

// ============================================================================
// GH issue #2 isolated repro: AccumBigTile scratch-PMU echo freeze.
//
// In tiny_linear_two, PMU s2 at (1,2) (config_7: plain Bufferize rank=2,
// storage_limit=5, evict_priority=4, repeat{count 0, rank 2, promotes True})
// acts as the scratchpad for CU s0's AccumBigTile: the CU streams partial
// tiles in (groups of 32, st=1 closes, st=2 every 1024th tile) and the PMU
// echoes each group back out.
//
// Observed full-system wedge (run logs, cycle ~134.5k): the PMU accepted
// 2,033 tiles but echoed only 1,009, freezing mid-group with EXACTLY
// 1,024 tiles resident = SETS*FRAMES_PER_SET, the on-chip tile capacity.
// Nothing ever releases storage (the write stream's max st=2 never reaches
// evict_priority=4), so residency grows monotonically until on-chip
// storage exhausts, at which point the read-out path stops instead of
// spilling/continuing, and the whole fabric backs up behind the CU.
//
// This test feeds the exact same stream shape and immediately drains the
// echo. PASS = all input tiles echoed back. The bug reproduces as the echo
// count freezing around ~1,006-1,024 while input backpressures.
// ============================================================================

module mkPMUScratchEchoTest(Empty);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cycle_ctr <= cycle_ctr + 1; endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 2, compute_type: ComputeType_PMU },
        pid: 0
    };

    // Exact clone of tiny_linear_two config_7 (the scratch PMU).
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_output_idx: 1,
        token_input_idx: 1,
        data_output_idx: 0,
        storage_limit: 5,
        evict_priority: tagged Valid 4,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: True },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False
    };

    // 2 superblocks of 32 groups x 32 tiles = 4096 total; enough to cross the
    // 1024-tile on-chip capacity twice.
    UInt#(32) n_tiles = 4096;

    function ChannelMessage make_tile(StopToken st, EndToken et);
        // Constant payload; data integrity is not under test here.
        Tile d = unpack({240'h0, 16'h3F80});
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile d, st, et, 0),
            id: gid
        };
    endfunction

    Reg#(UInt#(32)) echo_count <- mkReg(0);
    Reg#(UInt#(32)) t_idx      <- mkReg(0);
    Reg#(Bool) done   <- mkReg(False);
    Reg#(Bool) saw_et <- mkReg(False);

    // Ideal off-chip credit hub: grant whenever the unit wants. (In-system,
    // grants come from the shared OffchipCreditHub arbiter; if the wedge
    // reproduces even under ideal grants, the bug is PMU-internal.)
    rule grant_offchip;
        rmu.offchip_read_credit_grant(rmu.offchip_read_credit_wanted());
        rmu.offchip_write_credit_grant(rmu.offchip_write_credit_wanted());
    endrule

    // Reader lag: in the real system the AccumBigTile CU reads a full
    // superblock behind its writes, so >1024 tiles (the on-chip capacity)
    // pile up unread and spill off-chip. Hold the drain until 3072 tiles
    // are fed to recreate that backlog, then drain freely.
    Reg#(Bool) drain_open <- mkReg(False);
    rule open_drain (!drain_open && t_idx >= 3072);
        drain_open <= True;
        $display("[cc %0d] Opening drain (fed=%0d)", cycle_ctr, t_idx);
    endrule

    rule drain_data (out_fifos[0].notEmpty && drain_open && !done);
        out_fifos[0].deq;
        ChannelMessage cm = unpack(out_fifos[0].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}) begin
            if (et == 1) saw_et <= True;
            echo_count <= echo_count + 1;
        end
    endrule

    // Token self-loop port 1 -> port 1, buffered one cycle like the fabric.
    FIFOF#(ChannelMessageBits) loop_buf <- mkFIFOF;
    rule loop_capture (out_fifos[1].notEmpty && loop_buf.notFull);
        out_fifos[1].deq;
        loop_buf.enq(out_fifos[1].first);
    endrule
    rule loop_deliver (loop_buf.notEmpty && in_fifos[1].notFull);
        loop_buf.deq;
        in_fifos[1].enq(loop_buf.first);
    endrule

    for (Integer dd = 0; dd < valueOf(NUM_DIRS); dd = dd + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[dd].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[dd].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[dd].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[dd].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[dd].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    // Progress heartbeat: catch a frozen echo count.
    Reg#(UInt#(32)) last_echo   <- mkReg(0);
    Reg#(UInt#(32)) last_fed    <- mkReg(0);
    rule heartbeat (cycle_ctr % 10000 == 9999 && !done);
        $display("[cc %0d] HEARTBEAT fed=%0d echoed=%0d%s", cycle_ctr, t_idx, echo_count,
                 (echo_count == last_echo && t_idx == last_fed) ? "  <-- FROZEN" : "");
        last_echo <= echo_count;
        last_fed  <= t_idx;
    endrule

    mkAutoFSM(seq
        $display("\n===== GH #2 scratch-PMU echo test (config_7 clone, %0d tiles) =====", n_tiles);

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] Configured", cycle_ctr);

        // Stream shape observed from the CU: groups of 32 (st=1 close),
        // superblock close st=2 every 1024th tile, final tile st=3 et=1.
        for (t_idx <= 0; t_idx < n_tiles; t_idx <= t_idx + 1)
            action
                StopToken st = 0;
                if (t_idx == n_tiles - 1)           st = 3;
                else if (t_idx % 1024 == 1023)      st = 2;
                else if (t_idx % 32 == 31)          st = 1;
                EndToken et = (t_idx == n_tiles - 1) ? 1 : 0;
                in_fifos[0].enq(pack(make_tile(st, et)));
            endaction

        $display("[cc %0d] Fed all %0d input tiles", cycle_ctr, n_tiles);

        while ((echo_count < n_tiles || !saw_et) && cycle_ctr < 400000) noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Echoed: %0d / %0d   saw_et=%0d", echo_count, n_tiles, saw_et ? 1 : 0);
            if (echo_count == n_tiles && saw_et)
                $display("PASSED");
            else
                $display("FAILED: echo froze (GH #2 wedge reproduced) at %0d/%0d",
                         echo_count, n_tiles);
        endaction
    endseq);

    rule timeout if (cycle_ctr > 400000);
        $display("HARD TIMEOUT at cycle %0d: fed=%0d echoed=%0d -- GH #2 wedge reproduced",
                 cycle_ctr, t_idx, echo_count);
        $finish(1);
    endrule
endmodule

// ============================================================================
// GH #2, second wedge (system cycle 3.64M): VP chain broken by a stale
// deferred nk-NONE clobbering a NEXT_SET patch at an on-chip -> off-chip
// page transition.
//
// Mechanism: phase7_store defers "mark this frame end-of-chain" through
// rg_pending_nk_none_{on,oc}. The drain rule statically conflicts with
// phase7_store (both write mem_nk), so it cannot fire during a store burst.
// A stale ON-CHIP pending normally gets overwritten by the next on-chip
// store -- but when the NEXT page is allocated OFF-CHIP (quota full), the
// successor's idx=0 store patches the on-chip predecessor's last frame to
// NEXT_SET while only refreshing the OFF-CHIP pending register. The stale
// on-chip pending survives the rest of the chunk (all off-chip stores) and
// finally drains at chunk close (drain_emit_nk_none flushes BOTH pendings),
// overwriting the NEXT_SET patch with NEXT_NONE. The reader then walks the
// chunk's chain and falls off the end at the transition page; the chunk's
// remaining tiles are stored but unreachable, and the consumer wedges.
//
// mkPMUScratchEchoTest above hides this because its chunk close (st=2 at
// tile 1024) coincides with the on-chip capacity crossing, so the
// transition page is a chunk HEAD (no predecessor patch). This variant uses
// a 2048-tile chunk so the on->off transition happens MID-chunk.
//
// Expected: all 4096 tiles echoed. Bug reproduces as the echo freezing at
// ~1024 (the reader dies at the transition; tiles past it are orphaned).
// ============================================================================

module mkPMUScratchChainClobberTest(Empty);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cycle_ctr <= cycle_ctr + 1; endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 2, compute_type: ComputeType_PMU },
        pid: 0
    };

    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_output_idx: 1,
        token_input_idx: 1,
        data_output_idx: 0,
        storage_limit: 5,
        evict_priority: tagged Valid 4,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: True },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False
    };

    UInt#(32) n_tiles = 16384;

    function ChannelMessage make_tile(StopToken st, EndToken et);
        Tile d = unpack({240'h0, 16'h3F80});
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile d, st, et, 0),
            id: gid
        };
    endfunction

    Reg#(UInt#(32)) echo_count <- mkReg(0);
    Reg#(UInt#(32)) t_idx      <- mkReg(0);
    Reg#(Bool) done   <- mkReg(False);
    Reg#(Bool) saw_et <- mkReg(False);
    Reg#(Bool) feeding <- mkReg(False);

    rule grant_offchip;
        rmu.offchip_read_credit_grant(rmu.offchip_read_credit_wanted());
        rmu.offchip_write_credit_grant(rmu.offchip_write_credit_wanted());
    endrule

    // Reader runs CONCURRENTLY with the writer (like the AccumBigTile RMW
    // steady state, where the CU reads chunk k back while writing chunk
    // k+1). Concurrent reads matter: read-side rules (off-chip load issue
    // marks NEXT_PENDING in mem_nk) block the pending-NONE drain on the gap
    // cycles between stores, letting a stale on-chip pending survive an
    // on->off-chip page transition; and read-side deallocs make the
    // on/off-chip allocation boundary oscillate mid-chunk.
    //
    // The feed is PACED (one tile per 8 cycles) so the reader stays in
    // lockstep and the live footprint stays ~1 chunk, as in the system;
    // an unthrottled feed just exhausts the VP freelist (a separate jam)
    // before the chain race can show.
    Reg#(Bool) drain_open <- mkReg(True);

    // Pace of 8 cycles/tile keeps the reader in lockstep (system-like).
    // NOTE: an unthrottled feed ((cycle_ctr & 1) == 0) wedges this test in a
    // DIFFERENT, pre-existing way: the writer runs ~600 pages ahead, the VP
    // freelist truly exhausts, and the store/dealloc pipeline deadlocks
    // instead of backpressuring gracefully. Tracked separately from GH #2.
    rule feed (feeding && t_idx < n_tiles && (cycle_ctr & 7) == 0);
        StopToken st = 0;
        if (t_idx == n_tiles - 1)           st = 3;
        else if (t_idx % 2048 == 2047)      st = 2;
        else if (t_idx % 32 == 31)          st = 1;
        EndToken et = (t_idx == n_tiles - 1) ? 1 : 0;
        in_fifos[0].enq(pack(make_tile(st, et)));
        t_idx <= t_idx + 1;
    endrule

    rule drain_data (out_fifos[0].notEmpty && drain_open && !done);
        out_fifos[0].deq;
        ChannelMessage cm = unpack(out_fifos[0].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}) begin
            if (et == 1) saw_et <= True;
            echo_count <= echo_count + 1;
        end
    endrule

    FIFOF#(ChannelMessageBits) loop_buf <- mkFIFOF;
    rule loop_capture (out_fifos[1].notEmpty && loop_buf.notFull);
        out_fifos[1].deq;
        loop_buf.enq(out_fifos[1].first);
    endrule
    rule loop_deliver (loop_buf.notEmpty && in_fifos[1].notFull);
        loop_buf.deq;
        in_fifos[1].enq(loop_buf.first);
    endrule

    for (Integer dd = 0; dd < valueOf(NUM_DIRS); dd = dd + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[dd].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[dd].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[dd].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[dd].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[dd].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    Reg#(UInt#(32)) last_echo   <- mkReg(0);
    Reg#(UInt#(32)) last_fed    <- mkReg(0);
    rule heartbeat (cycle_ctr % 10000 == 9999 && !done);
        $display("[cc %0d] HEARTBEAT fed=%0d echoed=%0d%s", cycle_ctr, t_idx, echo_count,
                 (echo_count == last_echo && t_idx == last_fed) ? "  <-- FROZEN" : "");
        last_echo <= echo_count;
        last_fed  <= t_idx;
    endrule

    mkAutoFSM(seq
        $display("\n===== GH #2 chain-clobber test (2048-tile chunks, %0d tiles) =====", n_tiles);

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] Configured", cycle_ctr);

        // Same group shape as the CU stream, but the superblock (st=2) closes
        // every 2048 tiles so the on-chip capacity crossing at ~1024 lands
        // mid-chunk. Fed by the paced `feed` rule above.
        feeding <= True;
        while (t_idx < n_tiles) noAction;

        $display("[cc %0d] Fed all %0d input tiles", cycle_ctr, n_tiles);

        while ((echo_count < n_tiles || !saw_et) && cycle_ctr < 400000) noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Echoed: %0d / %0d   saw_et=%0d", echo_count, n_tiles, saw_et ? 1 : 0);
            if (echo_count == n_tiles && saw_et)
                $display("PASSED");
            else
                $display("FAILED: echo froze (GH #2 chain clobber reproduced) at %0d/%0d",
                         echo_count, n_tiles);
        endaction
    endseq);

    rule timeout if (cycle_ctr > 400000);
        $display("HARD TIMEOUT at cycle %0d: fed=%0d echoed=%0d -- GH #2 chain clobber reproduced",
                 cycle_ctr, t_idx, echo_count);
        $finish(1);
    endrule
endmodule

// ============================================================================
// GH #2, third wedge (system cycle 3,648,664): stale next-link on a page that
// lives in a NEIGHBOR PMU.
//
// Death signature from the system log (tiny_linear_two, scratch PMU[0,1]):
//   * healthy chunk reads walk exactly 128 pages / 1024 tiles;
//     the final one stopped after 33 pages, mid-chunk;
//   * the last tile (vp=24 idx=7, a page owned by the neighbor at (2,4))
//     came out with st=0 -- a chain END would have restamped it to
//     rank+st >= 2 -- so the responder returned a VALID next;
//   * yet no ACK_BATON was printed, and that print fires whenever
//     next.vp != cur.vp: the returned next pointed back at the SAME page.
// Per phase4_handle_req_data_rsp, a same-VP next at the last frame can only
// come from nk == NEXT_SET plus a stale mem_np entry: mem_np is indexed by
// PHYSICAL SET and is never invalidated on free, and a page's frame-7 link is
// only written once its successor is linked. The reader then deallocates the
// page (idx == max_idx, dealloc=1) and requests it again; the owner marks
// freed pages' frame 0 NEXT_PENDING and neither serves nor dequeues such
// requests, so the read path silently parks forever and the fabric wedges.
//
// The two tests above could never catch this: they build ONE unit with
// `replicate(False)` neighbor flags, so nothing is ever stored remotely and
// the neighbor request/response path is never exercised at all.
//
// This test wires unit A (configured scratch bufferize) east to unit B, which
// is left UNCONFIGURED and serves purely as spill storage -- exactly the role
// PMU (2,4) plays in the system. The feed outruns the drain enough to push the
// live footprint past local capacity so pages land in B, while the concurrent
// token-driven read keeps freeing and recycling pages underneath the writer.
//
// PASS = all tiles echoed. The bug shows up as the echo freezing, and (with
// the assertions in BSV_PMU) as BUG SELF_LOOP_NEXT / BUG REQ_DATA_PARKED.
// ============================================================================

module mkPMUNeighborSpillChainTest(Empty);

    // ---- Unit A: the configured scratch PMU, has an EAST neighbor (dir 3).
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  a_in   <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) a_out  <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) a_nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) a_nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) a_id <- mkReg(tagged Invalid);
    Vector#(NUM_DIRS, Bool) a_flags = replicate(False);
    // dirs: 0=N 1=S 2=W 3=E (see routingDirection / ModernHeteroSystem wiring)
    a_flags[3] = True;
    let rmuA <- mkMemoryUnit(a_in, a_out, a_id, 0, 0, 0, a_nb_in, a_nb_out, a_flags);

    // ---- Unit B: spill storage only, never configured, has a WEST neighbor.
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  b_in   <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) b_out  <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) b_nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) b_nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) b_id <- mkReg(tagged Invalid);
    Vector#(NUM_DIRS, Bool) b_flags = replicate(False);
    b_flags[2] = True;
    let rmuB <- mkMemoryUnit(b_in, b_out, b_id, 1, 0, 0, b_nb_in, b_nb_out, b_flags);

    // ---- Neighbor mesh links A[E=3] <-> B[W=2], mirroring ModernHeteroSystem.
    mkConnection(rmuA.pmu_out_req_space[3], rmuB.pmu_in_req_space[2]);
    mkConnection(rmuB.pmu_out_req_space[2], rmuA.pmu_in_req_space[3]);
    mkConnection(rmuA.pmu_out_rsp_space[3], rmuB.pmu_in_rsp_space[2]);
    mkConnection(rmuB.pmu_out_rsp_space[2], rmuA.pmu_in_rsp_space[3]);
    mkConnection(rmuA.pmu_out_dealloc[3],   rmuB.pmu_in_dealloc[2]);
    mkConnection(rmuB.pmu_out_dealloc[2],   rmuA.pmu_in_dealloc[3]);
    mkConnection(rmuA.pmu_out_upd[3],       rmuB.pmu_in_upd[2]);
    mkConnection(rmuB.pmu_out_upd[2],       rmuA.pmu_in_upd[3]);
    mkConnection(rmuA.pmu_out_req_data[3],  rmuB.pmu_in_req_data[2]);
    mkConnection(rmuB.pmu_out_req_data[2],  rmuA.pmu_in_req_data[3]);

    // ---- PMU NoC: shared bus delivered by target coordinate (A=x0, B=x1).
    FIFOF#(PMUNocBits) noc_bus <- mkSizedFIFOF(16);
    FIFOF#(PMUNocBits) noc_a   <- mkSizedFIFOF(8);
    FIFOF#(PMUNocBits) noc_b   <- mkSizedFIFOF(8);
    rule noc_src_a; let m <- rmuA.pmu_noc_out.get(); noc_bus.enq(m); endrule
    rule noc_src_b; let m <- rmuB.pmu_noc_out.get(); noc_bus.enq(m); endrule
    rule noc_deliver (noc_bus.notEmpty);
        PMUNocMsg msg = unpack(noc_bus.first);
        if (msg.hdr.target_x == 0) begin
            if (noc_a.notFull) begin noc_bus.deq; noc_a.enq(noc_bus.first); end
        end else begin
            if (noc_b.notFull) begin noc_bus.deq; noc_b.enq(noc_bus.first); end
        end
    endrule
    mkConnection(toGet(noc_a), rmuA.pmu_noc_in);
    mkConnection(toGet(noc_b), rmuB.pmu_noc_in);

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cycle_ctr <= cycle_ctr + 1; endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 2, compute_type: ComputeType_PMU },
        pid: 0
    };

    // Exact clone of tiny_linear_two config_7 (the scratch PMU).
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_output_idx: 1,
        token_input_idx: 1,
        data_output_idx: 0,
        storage_limit: 5,
        evict_priority: tagged Valid 4,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: True },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False
    };

    // Chunks of 2048 tiles: a bufferize can only be read once its chunk
    // closes, so a chunk larger than local on-chip capacity (SETS *
    // FRAMES_PER_SET = 1024 tiles) is guaranteed to spill off-chip AND into
    // the neighbor, which is the configuration the system wedged in. Groups of
    // 32 (st=1) match the system. Many chunks are needed: there, the walk
    // survived 34 of them before a page's tail link went stale.
    UInt#(32) n_tiles = 16384;

    function ChannelMessage make_tile(StopToken st, EndToken et);
        Tile d = unpack({240'h0, 16'h3F80});
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile d, st, et, 0),
            id: gid
        };
    endfunction

    Reg#(UInt#(32)) echo_count <- mkReg(0);
    Reg#(UInt#(32)) t_idx      <- mkReg(0);
    Reg#(Bool) done    <- mkReg(False);
    Reg#(Bool) saw_et  <- mkReg(False);
    Reg#(Bool) feeding <- mkReg(False);

    rule grant_offchip_a;
        rmuA.offchip_read_credit_grant(rmuA.offchip_read_credit_wanted());
        rmuA.offchip_write_credit_grant(rmuA.offchip_write_credit_wanted());
    endrule
    rule grant_offchip_b;
        rmuB.offchip_read_credit_grant(rmuB.offchip_read_credit_wanted());
        rmuB.offchip_write_credit_grant(rmuB.offchip_write_credit_wanted());
    endrule

    // Writer paced faster than the reader so the live footprint grows past
    // local capacity and pages spill into unit B, while reads still run
    // concurrently and keep recycling pages (the system's steady state).
    // The reader must keep up: the PMU holds only one pending output token, so
    // a reader that falls a whole chunk behind loses chunk tokens and stalls
    // for harness reasons rather than for the bug under test.
    rule feed (feeding && t_idx < n_tiles && (cycle_ctr & 3) == 0);
        StopToken st = 0;
        if (t_idx == n_tiles - 1)           st = 3;
        else if (t_idx % 2048 == 2047)      st = 2;
        else if (t_idx % 32 == 31)          st = 1;
        EndToken et = (t_idx == n_tiles - 1) ? 1 : 0;
        a_in[0].enq(pack(make_tile(st, et)));
        t_idx <= t_idx + 1;
    endrule

    rule drain_data (a_out[0].notEmpty && !done && (cycle_ctr & 1) == 1);
        a_out[0].deq;
        ChannelMessage cm = unpack(a_out[0].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}) begin
            if (et == 1) saw_et <= True;
            echo_count <= echo_count + 1;
        end
    endrule

    // Token self-loop port 1 -> port 1, buffered one cycle like the fabric.
    FIFOF#(ChannelMessageBits) loop_buf <- mkFIFOF;
    rule loop_capture (a_out[1].notEmpty && loop_buf.notFull);
        a_out[1].deq;
        loop_buf.enq(a_out[1].first);
    endrule
    rule loop_deliver (loop_buf.notEmpty && a_in[1].notFull);
        loop_buf.deq;
        a_in[1].enq(loop_buf.first);
    endrule

    rule drain_b_out (b_out[0].notEmpty); b_out[0].deq; endrule
    rule drain_b_out1 (b_out[1].notEmpty); b_out[1].deq; endrule
    rule drain_nb_a (a_nb_out.notEmpty); a_nb_out.deq; endrule
    rule drain_nb_b (b_nb_out.notEmpty); b_nb_out.deq; endrule

    Reg#(UInt#(32)) last_echo <- mkReg(0);
    Reg#(UInt#(32)) last_fed  <- mkReg(0);
    rule heartbeat (cycle_ctr % 20000 == 19999 && !done);
        $display("[cc %0d] HEARTBEAT fed=%0d echoed=%0d%s", cycle_ctr, t_idx, echo_count,
                 (echo_count == last_echo && t_idx == last_fed) ? "  <-- FROZEN" : "");
        last_echo <= echo_count;
        last_fed  <= t_idx;
    endrule

    mkAutoFSM(seq
        $display("\n===== GH #2 neighbor-spill chain test (%0d tiles, A spills to B) =====", n_tiles);

        action
            a_id <= tagged Valid gid;
            rmuA.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] Configured unit A (unit B left unconfigured as spill storage)", cycle_ctr);

        feeding <= True;
        while (t_idx < n_tiles && cycle_ctr < 1500000) noAction;
        $display("[cc %0d] Fed %0d input tiles", cycle_ctr, t_idx);

        while ((echo_count < n_tiles || !saw_et) && cycle_ctr < 1500000) noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Echoed: %0d / %0d   saw_et=%0d", echo_count, n_tiles, saw_et ? 1 : 0);
            if (echo_count == n_tiles && saw_et)
                $display("PASSED");
            else
                $display("FAILED: echo froze at %0d/%0d (GH #2 neighbor-spill wedge)",
                         echo_count, n_tiles);
        endaction
    endseq);

    rule timeout if (cycle_ctr > 1500000);
        $display("HARD TIMEOUT at cycle %0d: fed=%0d echoed=%0d -- GH #2 neighbor-spill wedge reproduced",
                 cycle_ctr, t_idx, echo_count);
        $finish(1);
    endrule
endmodule
