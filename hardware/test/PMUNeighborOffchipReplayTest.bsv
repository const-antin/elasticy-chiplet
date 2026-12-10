import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Connectable::*;
import GetPut::*;
import Configs::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import ReconfigurableMemoryUnit::*;

// ============================================================================
// On-chip -> neighbor -> off-chip spill + replay repro.
//
// Two PMUs wired E<->W (spiller at (1,0), neighbor at (0,0)), like EvictTest.
// The spiller is a self-looping repeat feeder. We store more tiles than
// (spiller on-chip + neighbor on-chip) so the chain is forced to:
//     on-chip(1,0)  ->  neighbor(0,0)  ->  off-chip(1,0)
// and then the feeder must replay that whole chain.
//
// This is the closest isolated analogue of the [0,2] feeder in the 1152 run,
// where [0,2] had a neighbor with space and still ended up spilling off-chip.
// The single-PMU PMUOffchipReplayTest (on-chip->off-chip directly) PASSES, so
// if this one stalls, the broken hop is the neighbor-tail -> off-chip link.
// ============================================================================

typedef 2     SELF_LOOP_REPEATS;
typedef 800000 TIMEOUT_CYCLES;

(* synthesize *)
module mkPMUNeighborOffchipReplayTest(Empty);
    // local on-chip capacity, in tiles, for one PMU
    Integer onchip_cap = valueOf(SETS) * valueOf(FRAMES_PER_SET);
    // store enough to overflow spiller on-chip AND the single neighbor, then off-chip
    UInt#(32) tps = fromInteger(2 * onchip_cap + 80);

    // ---- Spiller PMU (1,0): repeat feeder ----
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits)) in_s  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_s <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_out_s <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) id_s <- mkReg(tagged Invalid);

    // ---- Neighbor PMU (0,0): default, just absorbs spill ----
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits)) in_n  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_n <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_out_n <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) id_n <- mkReg(tagged Invalid);

    Vector#(4, Bool) flags_s = unpack(4'b0100); // W(2) only  (neighbor is to the west)
    Vector#(4, Bool) flags_n = unpack(4'b1000); // E(3) only

    let pmu_s <- mkMemoryUnit(in_s, out_s, id_s, 1, 0, 0, flags_s);
    let pmu_n <- mkMemoryUnit(in_n, out_n, id_n, 0, 0, 0, flags_n);

    // Spiller(1,0).W <-> Neighbor(0,0).E protocol channels
    mkConnection(pmu_s.pmu_out_req_space[2], pmu_n.pmu_in_req_space[3]);
    mkConnection(pmu_n.pmu_out_req_space[3], pmu_s.pmu_in_req_space[2]);
    mkConnection(pmu_s.pmu_out_rsp_space[2], pmu_n.pmu_in_rsp_space[3]);
    mkConnection(pmu_n.pmu_out_rsp_space[3], pmu_s.pmu_in_rsp_space[2]);
    mkConnection(pmu_s.pmu_out_dealloc[2],   pmu_n.pmu_in_dealloc[3]);
    mkConnection(pmu_n.pmu_out_dealloc[3],   pmu_s.pmu_in_dealloc[2]);
    mkConnection(pmu_s.pmu_out_upd[2],       pmu_n.pmu_in_upd[3]);
    mkConnection(pmu_n.pmu_out_upd[3],       pmu_s.pmu_in_upd[2]);
    mkConnection(pmu_s.pmu_out_req_data[2],  pmu_n.pmu_in_req_data[3]);
    mkConnection(pmu_s.pmu_out_accum_ack[2],  pmu_n.pmu_in_accum_ack[3]);
    mkConnection(pmu_n.pmu_out_req_data[3],  pmu_s.pmu_in_req_data[2]);
    mkConnection(pmu_n.pmu_out_accum_ack[3],  pmu_s.pmu_in_accum_ack[2]);

    // NoC routing between the two PMUs (target_x bit 0 selects destination)
    FIFOF#(PMUNocBits) noc_bus <- mkSizedFIFOF(16);
    Vector#(2, FIFOF#(PMUNocBits)) noc_dst <- replicateM(mkSizedFIFOF(8));
    mkConnection(toGet(noc_dst[0]), pmu_n.pmu_noc_in);
    mkConnection(toGet(noc_dst[1]), pmu_s.pmu_noc_in);
    rule noc_src_s; let b <- pmu_s.pmu_noc_out.get; noc_bus.enq(b); endrule
    rule noc_src_n; let b <- pmu_n.pmu_noc_out.get; noc_bus.enq(b); endrule
    Reg#(UInt#(32)) remote_reads <- mkReg(0);
    rule noc_deliver (noc_bus.notEmpty);
        PMUNocMsg msg = unpack(noc_bus.first);
        Bit#(1) idx = pack(msg.hdr.target_x)[0];
        if (noc_dst[idx].notFull) begin
            noc_bus.deq;
            noc_dst[idx].enq(noc_bus.first);
            if (msg.is_load && msg.hdr.origin_x == 0 && msg.hdr.target_x == 1)
                remote_reads <= remote_reads + 1;
        end
    endrule

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cycle_ctr <= cycle_ctr + 1; endrule

    // Both PMUs get off-chip credits unconditionally (no global arbiter here).
    (* no_implicit_conditions, fire_when_enabled *)
    rule grant_credits;
        pmu_s.offchip_read_credit_grant(True);
        pmu_s.offchip_write_credit_grant(True);
        pmu_n.offchip_read_credit_grant(True);
        pmu_n.offchip_write_credit_grant(True);
    endrule

    GlobalPortID gid = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };

    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 1,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 100,
        evict_priority: tagged Invalid,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: fromInteger(valueOf(SELF_LOOP_REPEATS)), rank: 1, promotes: True },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    // Passive neighbor config: stores spill + serves data requests, but never
    // gets its own read token, so it stays idle otherwise (no repeat).
    ReconfigurableMemoryUnitConfig nbr_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 1,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 100,
        evict_priority: tagged Invalid,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: True },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile_msg(UInt#(32) idx, StopToken st);
        Tile data = extend(pack(idx));
        return ChannelMessage { body: tagged Tag_Data tuple3(tagged Tag_Tile data, st, 0), id: gid };
    endfunction

    Reg#(UInt#(32)) tile_count  <- mkReg(0);
    Reg#(UInt#(32)) gen_idx     <- mkReg(0);
    Reg#(UInt#(32)) mismatches  <- mkReg(0);
    Reg#(UInt#(32)) max_in_pass <- mkReg(0);
    Reg#(UInt#(32)) last_out_cyc<- mkReg(0);
    Reg#(Bool) done <- mkReg(False);
    Reg#(Bool) saw_end <- mkReg(False);

    UInt#(32) expected_tiles = tps * fromInteger(valueOf(SELF_LOOP_REPEATS));

    rule drain_data (out_s[1].notEmpty && !done);
        out_s[1].deq;
        ChannelMessage cm = unpack(out_s[1].first);
        UInt#(32) in_pass = tile_count % tps;
        if (in_pass > max_in_pass) max_in_pass <= in_pass;
        if (cm.body matches tagged Tag_Data {.d, .st, .et}) begin
            if (d matches tagged Tag_Tile .t) begin
                Tile expected = extend(pack(in_pass));
                if (t != expected) begin
                    mismatches <= mismatches + 1;
                    if (mismatches < 12)
                        $display("[cycle %0d] MISMATCH out#%0d (pass-idx %0d): got %h expected %h",
                                 cycle_ctr, tile_count, in_pass, t, expected);
                end
            end
            if (et != 0 || in_pass <= 1 || (in_pass >= 2046 && in_pass <= 2050))
                $display("[cycle %0d] DATA_OUT out#%0d pass-idx=%0d st=%0d et=%0d",
                         cycle_ctr, tile_count, in_pass, st, et);
            tile_count <= tile_count + 1;
            last_out_cyc <= cycle_ctr;
        end else if (channel_message_inner_stream_end(cm)) begin
            if (saw_end || tile_count != expected_tiles) begin
                $display("FAIL: unexpected end at tile %0d", tile_count);
                $finish(1);
            end
            saw_end <= True;
        end else begin
            $display("FAIL: unexpected output kind");
            $finish(1);
        end
    endrule

    rule drain_token_out (out_s[0].notEmpty);
        out_s[0].deq; $display("[cycle %0d] SPILLER TOKEN_OUT", cycle_ctr);
    endrule
    rule drain_n_data  (out_n[1].notEmpty); out_n[1].deq; endrule
    rule drain_n_token (out_n[0].notEmpty); out_n[0].deq; endrule
    rule drain_noc_s (nb_out_s.notEmpty); nb_out_s.deq; endrule
    rule drain_noc_n (nb_out_n.notEmpty); nb_out_n.deq; endrule

    mkAutoFSM(seq
        $display("\n===== PMU Neighbor->Off-chip Spill + Replay Test =====");
        $display("on-chip cap/PMU = %0d tiles; TILES_PER_STREAM = %0d; repeats = %0d; expected = %0d",
                 onchip_cap, tps, valueOf(SELF_LOOP_REPEATS), expected_tiles);

        action id_n <= tagged Valid gid; pmu_n.set_new_config(tagged Valid nbr_cfg); endaction
        action
            id_s <= tagged Valid gid;
            pmu_s.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cycle %0d] Configured", cycle_ctr);

        gen_idx <= 0;
        while (gen_idx < tps)
            action
                StopToken st = (gen_idx + 1 == tps) ? 1 : 0;
                // Let enq's implicit guard stall this action. An explicit
                // notFull branch keeps a no-op producer enabled when full,
                // allowing it to preempt the RMU dequeue indefinitely.
                in_s[0].enq(pack(make_tile_msg(gen_idx, st)));
                gen_idx <= gen_idx + 1;
            endaction
        $display("[cycle %0d] Stored %0d tiles", cycle_ctr, tps);

        in_s[0].enq(pack(ChannelMessage { body: tagged Tag_EndToken, id: gid }));
        while ((!saw_end || tile_count < expected_tiles) && cycle_ctr < fromInteger(valueOf(TIMEOUT_CYCLES)))
            noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles emitted:         %0d (expected %0d)", tile_count, expected_tiles);
            $display("Highest pass-idx seen: %0d (spiller on-chip boundary %0d, neighbor boundary %0d)",
                     max_in_pass, onchip_cap - 1, 2 * onchip_cap - 1);
            $display("Value mismatches:      %0d", mismatches);
            $display("Last output at cycle:  %0d (now %0d)", last_out_cyc, cycle_ctr);

            Bool pass = (tile_count == expected_tiles) && (mismatches == 0) && saw_end && remote_reads > 0;
            if (tile_count < expected_tiles) begin
                $display("FAIL: stall -- only %0d of %0d tiles", tile_count, expected_tiles);
                if (max_in_pass < fromInteger(onchip_cap))
                    $display("      stalled within spiller on-chip prefix (pass-idx %0d)", max_in_pass);
                else if (max_in_pass < fromInteger(2 * onchip_cap))
                    $display("      stalled in neighbor region (pass-idx %0d) -- never crossed to off-chip",
                             max_in_pass);
                else
                    $display("      stalled in off-chip region (pass-idx %0d)", max_in_pass);
            end
            if (mismatches > 0) $display("FAIL: %0d value mismatches", mismatches);
            if (pass) begin
                $display("PASSED: all %0d tiles replayed across neighbor+off-chip chain; remote=%0d end=%0d", expected_tiles, remote_reads, saw_end);
                $finish(0);
            end else begin
                $display("FAIL: count, payload, remote coverage or end check failed");
                $finish(1);
            end
        endaction
    endseq);
endmodule
