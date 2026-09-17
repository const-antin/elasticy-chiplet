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
import ConfigReg::*;

// Blocked-to-Linear for the PMU s13 production config:
//   parallel = {n: 8, m: 1, rows_per_mgroup: 2, cols_per_chunk: 1, Blocked_To_Linear}
//   rank = 2, storage_limit = 8, evict_priority = 4, repeat count = 0
//
// Input  [1, 1, 8, 2, 1] = 16 tiles: 8 sub-blocks of 2.
// Output [1, 2, 8]       = 16 tiles: 2 rows of 8.
//
// For B2L the read engine uses heads_per_mg = n = 8 and n_chunks =
// rows_per_mgroup = 2 (BSV_PMU.bsv:3394-3399), and cols_per_chunk = 1 means one
// tile per head visit. So it sweeps head 0..7 taking one tile each, then wraps
// for the second chunk_col -- i.e. it transposes 8x2 into 2x8:
//
//   stored (blocked):  sb0=[0,1] sb1=[2,3] sb2=[4,5] ... sb7=[14,15]
//   read  (linear):    row0 = [0, 2, 4, 6, 8,10,12,14]   <- element 0 of each sb
//                      row1 = [1, 3, 5, 7, 9,11,13,15]   <- element 1 of each sb
//
// Input stop tokens: a B2L head is captured at eff_rank = 2 (BSV_PMU.bsv
// phase7_store), so each sub-block closes with st=2; the inner dim closes with
// st=1. The final tile carries st=3 to close the 8-dim (matrix terminator).
//
// End of stream is a standalone trailing Tag_EndToken beat, and the PMU must
// re-emit one on data_out after the 16th tile. The trace this config came from
// shows "data:16 end:1" in and "end:1" out.

typedef 16 TOTAL_TILES;
typedef 8  N_HEADS;      // parallel.n
typedef 2  N_CHUNKS;     // parallel.rows_per_mgroup

module mkPMUParallelB2LShape8x2Test(Empty);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles;
        cycle_ctr <= cycle_ctr + 1;
    endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    // Exactly the PMU s13 config: data on p1, token on p0 (and p0 targets itself,
    // so the ref stream is looped back below).
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 1,
        token_input_idx: 0,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 8,
        evict_priority: tagged Valid 4,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False },
        parallel: tagged Valid ParallelConfig {
            n: 8,
            m: 1,
            rows_per_mgroup: 2,
            cols_per_chunk: 1,
            mode: Blocked_To_Linear
        }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile(UInt#(32) idx, StopToken st);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile data, st, 0),
            id: gid
        };
    endfunction

    function ChannelMessage make_end_token();
        return ChannelMessage { body: tagged Tag_EndToken, id: gid };
    endfunction

    // Stored blocked order: tile value == store index. sb_j = [2j, 2j+1].
    function UInt#(32) input_idx(UInt#(32) i) = i;

    // Inner dim closes at st=1, each sub-block at st=2 (= the B2L head rank),
    // and the final tile closes the 8-dim at st=3.
    function StopToken input_st(UInt#(32) i);
        if (i == fromInteger(valueOf(TOTAL_TILES)) - 1) return 3;
        else if (i % 2 == 1)                            return 2;
        else                                            return 1;
    endfunction

    // Linear (row-major over [2,8]): row r, col c  ->  stored index 2*c + r
    function UInt#(32) expected_idx(UInt#(32) i);
        UInt#(32) row = i / fromInteger(valueOf(N_HEADS));
        UInt#(32) col = i % fromInteger(valueOf(N_HEADS));
        return 2 * col + row;
    endfunction

    // Output [1,2,8]: st=1 closing each row of 8, st=2 on the very last tile.
    function StopToken expected_st(UInt#(32) i);
        if (i == fromInteger(valueOf(TOTAL_TILES)) - 1)      return 2;
        else if (i % fromInteger(valueOf(N_HEADS)) == fromInteger(valueOf(N_HEADS)) - 1) return 1;
        else                                                  return 0;
    endfunction

    Reg#(UInt#(32)) tile_count  <- mkReg(0);
    Reg#(UInt#(32)) fail_count  <- mkReg(0);
    Reg#(UInt#(32)) idx_fails   <- mkReg(0);
    Reg#(UInt#(32)) st_fails    <- mkReg(0);
    Reg#(UInt#(32)) gen_idx     <- mkReg(0);
    Reg#(UInt#(32)) tok_count   <- mkReg(0);
    Reg#(Bool)      saw_data_et <- mkReg(False);
    Reg#(UInt#(32)) data_et_at  <- mkReg(0);
    Reg#(Bool)      saw_ref_et  <- mkReg(False);
    Reg#(Bool)      done        <- mkReg(False);

    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_EndToken) begin
            saw_data_et <= True;
            data_et_at  <= tile_count;
            $display("[cc %0d] DATA_OUT END TOKEN after %0d tiles", cycle_ctr, tile_count);
        end else if (cm.body matches tagged Tag_Data {.d, .st, .*}
                     &&& d matches tagged Tag_Tile .tile_data) begin
            UInt#(32) idx     = unpack(truncate(pack(tile_data)));
            UInt#(32) exp_idx = expected_idx(tile_count);
            StopToken exp_st  = expected_st(tile_count);

            $display("[cc %0d] OUT[%0d]: idx=%0d st=%0d  (expect idx=%0d st=%0d)%s%s",
                     cycle_ctr, tile_count, idx, st, exp_idx, exp_st,
                     (idx != exp_idx) ? " IDX_MISMATCH" : "",
                     (st != exp_st) ? " ST_MISMATCH" : "");

            if (idx != exp_idx) idx_fails <= idx_fails + 1;
            if (st != exp_st)   st_fails  <= st_fails + 1;
            if (idx != exp_idx || st != exp_st) fail_count <= fail_count + 1;
            tile_count <= tile_count + 1;
        end
    endrule

    // p0 targets itself in the real config, so loop the ref stream back in.
    rule tok_loopback (out_fifos[0].notEmpty && !done);
        out_fifos[0].deq;
        ChannelMessage tk = unpack(out_fifos[0].first);
        if (tk.body matches tagged Tag_EndToken) begin
            saw_ref_et <= True;
            $display("[cc %0d] REF END TOKEN looped back", cycle_ctr);
        end else begin
            tok_count <= tok_count + 1;
            $display("[cc %0d] REF token %0d looped back", cycle_ctr, tok_count);
        end
        in_fifos[0].enq(pack(tk));
    endrule

    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[d].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[d].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[d].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[d].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    mkAutoFSM(seq
        $display("\n===== PMU B2L [1,1,8,2,1] -> [1,2,8] (n=8, m=1, rpm=2, cpc=1) =====");

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] Configured", cycle_ctr);

        for (gen_idx <= 0; gen_idx < fromInteger(valueOf(TOTAL_TILES)); gen_idx <= gen_idx + 1)
            action
                in_fifos[1].enq(pack(make_tile(input_idx(gen_idx), input_st(gen_idx))));
            endaction
        $display("[cc %0d] Stored %0d tiles (blocked, 8 sub-blocks of 2)",
                 cycle_ctr, valueOf(TOTAL_TILES));

        // Trailing end-of-stream beat.
        action
            in_fifos[1].enq(pack(make_end_token()));
            $display("[cc %0d] Fed trailing END TOKEN", cycle_ctr);
        endaction

        while (tile_count < fromInteger(valueOf(TOTAL_TILES)) && cycle_ctr < 40000)
            noAction;

        // Give the trailing output end token a chance to appear.
        while (!saw_data_et && cycle_ctr < 45000)
            noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles received:   %0d / %0d", tile_count, valueOf(TOTAL_TILES));
            $display("Idx mismatches:   %0d", idx_fails);
            $display("St  mismatches:   %0d", st_fails);
            $display("Ref tokens:       %0d", tok_count);
            $display("Data end token:   %0d (after tile %0d)", pack(saw_data_et), data_et_at);
            $display("Ref  end token:   %0d", pack(saw_ref_et));
            if (tile_count < fromInteger(valueOf(TOTAL_TILES)))
                $display("FAILED: timeout -- only %0d of %0d tiles", tile_count, valueOf(TOTAL_TILES));
            else if (fail_count != 0)
                $display("FAILED: %0d mismatches (%0d idx, %0d st)", fail_count, idx_fails, st_fails);
            else if (!saw_data_et)
                $display("FAILED: all tiles correct but no trailing data end token");
            else if (data_et_at != fromInteger(valueOf(TOTAL_TILES)))
                $display("FAILED: end token arrived after tile %0d, expected %0d",
                         data_et_at, valueOf(TOTAL_TILES));
            else
                $display("PASSED");
        endaction
    endseq);

    rule timeout if (cycle_ctr > 45000);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d refs=%0d data_et=%0d",
                 cycle_ctr, tile_count, tok_count, pack(saw_data_et));
        $finish(1);
    endrule
endmodule
