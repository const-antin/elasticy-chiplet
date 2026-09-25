import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import ReconfigurableMemoryUnit::*;

// ============================================================================
// Off-chip write want of an idle PMU (full-layer write-credit starvation).
//
// One PMU, no neighbours, configured as a whole-stream barrier (g272's config:
// rank 15, storage_limit 65535, evict 15, token self-loop). Off-chip write
// credits come from a registered arbiter shaped like the fabric's: the want is
// sampled into a register, the grant is registered and delivered a cycle later,
// and the arbiter grants at most one write every GRANT_EVERY cycles (+every1
// default, +every4, +every16) -- the fabric pool grants one write per cycle
// chip-wide, shared by every unit.
//   1. N1 = 1024 + 200 tiles: fills on-chip storage, spills 200 tiles off-chip.
//   2. Idle for IDLE cycles with the stream still open. The next page is an
//      off-chip page but nothing is left to store: the unit must not keep
//      asking for write credit (a unit that asks every cycle takes the single
//      write slot from every other unit on the chip).
//   3. N2 = 500 more tiles (all off-chip), then the end token. The barrier
//      streams all N1+N2 tiles back; every tile must return, in order.
// PASS: idle-phase grants <= IDLE_GRANT_LIMIT and all tiles back in order.
// Prints WANT_TEST_PASS / WANT_TEST_FAIL (Bluesim exits 0 even on $finish(1)).
// ============================================================================

typedef 1224  N1;
typedef 500   N2;
typedef 20000 IDLE;
typedef 4     IDLE_GRANT_LIMIT;
typedef 2000000 TIMEOUT_CYCLES;

(* synthesize *)
module mkPMUOffchipWantTest(Empty);
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits)) in_b  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_b <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in_b  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out_b <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) id_b <- mkReg(tagged Invalid);
    let pmu <- mkMemoryUnit(in_b, out_b, id_b, 0, 0, 0, nb_in_b, nb_out_b, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cycle_ctr <= cycle_ctr + 1; endrule

    // Fabric-shaped arbiter: want -> sampled register -> registered grant.
    Reg#(UInt#(32)) every <- mkReg(1);
    Reg#(Bool) want_s  <- mkReg(False);
    Reg#(Bool) grant_r <- mkReg(False);
    Reg#(UInt#(32)) want_cycles <- mkReg(0);
    Reg#(UInt#(32)) grants <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule sample_want;
        Bool w = pmu.offchip_write_credit_wanted;
        want_s <= w;
        if (w) want_cycles <= want_cycles + 1;
    endrule
    (* no_implicit_conditions, fire_when_enabled *)
    rule arbitrate;
        Bool g = want_s && (cycle_ctr % every == 0);
        grant_r <= g;
        if (g) grants <= grants + 1;
    endrule
    (* no_implicit_conditions, fire_when_enabled *)
    rule drive_grants;
        pmu.offchip_read_credit_grant(True);
        pmu.offchip_write_credit_grant(grant_r);
    endrule

    GlobalPortID gid = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };
    ReconfigurableMemoryUnitConfig hold_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False, rank: 15,
        data_input_idx: 1, token_input_idx: 0, token_output_idx: 0, data_output_idx: 1,
        storage_limit: 65535, evict_priority: tagged Valid 15, accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False },
        parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };
    function ChannelMessage tile_msg(UInt#(32) v);
        return ChannelMessage { body: tagged Tag_Data tuple3(tagged Tag_Tile extend(pack(v)), 0, 0), id: gid };
    endfunction

    rule loop_tokens (out_b[0].notEmpty);
        out_b[0].deq; in_b[0].enq(out_b[0].first);
    endrule
    rule drain_noc (nb_out_b.notEmpty); nb_out_b.deq; endrule

    Reg#(UInt#(32)) b_out <- mkReg(0);
    Reg#(UInt#(32)) mismatches <- mkReg(0);
    Reg#(Bool) b_ended <- mkReg(False);
    rule drain_b (out_b[1].notEmpty);
        out_b[1].deq;
        ChannelMessage cm = unpack(out_b[1].first);
        if (cm.body matches tagged Tag_Data {.d, .*, .*}) begin
            if (d matches tagged Tag_Tile .t &&& t != extend(pack(b_out))) begin
                if (mismatches < 8) $display("[cycle %0d] MISMATCH out#%0d got %h", cycle_ctr, b_out, t);
                mismatches <= mismatches + 1;
            end
            b_out <= b_out + 1;
        end else if (channel_message_inner_stream_end(cm)) b_ended <= True;
    endrule

    UInt#(32) n1 = fromInteger(valueOf(N1));
    UInt#(32) n2 = fromInteger(valueOf(N2));
    Reg#(UInt#(32)) i <- mkReg(0);
    Reg#(UInt#(32)) t0 <- mkReg(0);
    Reg#(UInt#(32)) fill1 <- mkReg(0);
    Reg#(UInt#(32)) fill2 <- mkReg(0);
    Reg#(UInt#(32)) g_fill1 <- mkReg(0);
    Reg#(UInt#(32)) w_idle0 <- mkReg(0);
    Reg#(UInt#(32)) g_idle0 <- mkReg(0);
    Reg#(UInt#(32)) w_idle <- mkReg(0);
    Reg#(UInt#(32)) g_idle <- mkReg(0);

    rule watchdog (cycle_ctr > fromInteger(valueOf(TIMEOUT_CYCLES)));
        $display("WANT_TEST_FAIL timeout"); $finish(1);
    endrule

    mkAutoFSM(seq
        action
            let e4 <- $test$plusargs("every4"); let e16 <- $test$plusargs("every16");
            every <= e16 ? 16 : e4 ? 4 : 1;
        endaction
        $display("\n===== PMU off-chip write want while idle =====");
        $display("N1=%0d (on-chip %0d), idle %0d cycles, N2=%0d, grant at most every %0d cycles",
                 n1, valueOf(SETS) * valueOf(FRAMES_PER_SET), valueOf(IDLE), n2, every);
        action id_b <= tagged Valid gid; pmu.set_new_config(tagged Valid hold_cfg); endaction
        t0 <= cycle_ctr;
        i <= 0;
        while (i < n1) action in_b[1].enq(pack(tile_msg(i))); i <= i + 1; endaction
        await(!in_b[1].notEmpty);
        i <= 0;
        while (i < 500) i <= i + 1;
        action fill1 <= cycle_ctr - t0; g_fill1 <= grants; endaction
        $display("[cycle %0d] phase 1: %0d tiles stored in %0d cycles, %0d write grants, %0d want-cycles",
                 cycle_ctr, n1, fill1, grants, want_cycles);
        action w_idle0 <= want_cycles; g_idle0 <= grants; endaction
        i <= 0;
        while (i < fromInteger(valueOf(IDLE))) i <= i + 1;
        action w_idle <= want_cycles - w_idle0; g_idle <= grants - g_idle0; endaction
        $display("[cycle %0d] phase 2 (idle): %0d want-cycles, %0d write grants", cycle_ctr, w_idle, g_idle);
        t0 <= cycle_ctr;
        i <= n1;
        while (i < n1 + n2) action in_b[1].enq(pack(tile_msg(i))); i <= i + 1; endaction
        await(!in_b[1].notEmpty);
        fill2 <= cycle_ctr - t0;
        $display("[cycle %0d] phase 3: %0d more tiles stored in %0d cycles", cycle_ctr, n2, fill2);
        in_b[1].enq(pack(ChannelMessage { body: tagged Tag_EndToken, id: gid }));
        await((b_ended && b_out == n1 + n2) || cycle_ctr > fromInteger(valueOf(TIMEOUT_CYCLES)));
        action
            Bool ok_idle = g_idle <= fromInteger(valueOf(IDLE_GRANT_LIMIT));
            Bool ok_data = b_ended && b_out == n1 + n2 && mismatches == 0;
            $display("\n===== RESULTS (cycle %0d) =====", cycle_ctr);
            $display("idle: %0d want-cycles, %0d write grants (limit %0d)", w_idle, g_idle, valueOf(IDLE_GRANT_LIMIT));
            $display("tiles back: %0d / %0d, mismatches %0d, end %0d; total write grants %0d, want-cycles %0d",
                     b_out, n1 + n2, mismatches, b_ended, grants, want_cycles);
            $display("store time: phase 1 %0d cycles, phase 3 %0d cycles", fill1, fill2);
            if (ok_idle && ok_data) $display("WANT_TEST_PASS");
            else $display("WANT_TEST_FAIL:%s%s", ok_idle ? "" : " idle unit kept asking for write credit",
                          ok_data ? "" : " tiles lost, reordered or not released");
            $finish(ok_idle && ok_data ? 0 : 1);
        endaction
    endseq);
endmodule
