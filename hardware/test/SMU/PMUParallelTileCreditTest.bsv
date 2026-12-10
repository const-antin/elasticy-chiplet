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

// Blocked-to-Linear parallel read test.
// Store 4x4 tile in blocked sub-block order (rank=2), read in row-major order (n=2, m=2).
//
// Input (blocked, sub-blocks of 2x2):
//   sb(mg=0,cc=0): [0, 1, 4, 5]  st=[0, 1, 0, 2]
//   sb(mg=0,cc=1): [2, 3, 6, 7]  st=[0, 1, 0, 3]
//   sb(mg=1,cc=0): [8, 9,12,13]  st=[0, 1, 0, 2]
//   sb(mg=1,cc=1): [10,11,14,15] st=[0, 1, 0, 4]
//
// Expected output (row-major):
//   Row 0: [0, 1, 2, 3]  st=[0, 0, 0, 1]
//   Row 1: [4, 5, 6, 7]  st=[0, 0, 0, 1]
//   Row 2: [8, 9,10,11]  st=[0, 0, 0, 1]
//   Row 3: [12,13,14,15] st=[0, 0, 0, 2]

typedef 16 TOTAL_TILES;

module mkPMUParallelTileCreditTest(Empty);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles;
        cycle_ctr <= cycle_ctr + 1;
    endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    Reg#(UInt#(32)) capacity_limit <- mkReg(20);
    Reg#(UInt#(32)) reserved <- mkReg(0);
    Reg#(Bool) leasePending <- mkReg(False);
    Reg#(UInt#(32)) readGrants <- mkReg(0);
    Reg#(UInt#(32)) creditPeriod <- mkReg(64);
    rule reserve_all (cycle_ctr > 2000 && reserved < fromInteger(valueOf(SETS)) && !leasePending);
        rmu.pmu_in_req_space[0].put(pack(msgReqSpace(0, 1)));
        leasePending <= True;
    endrule
    rule receive_lease;
        let raw <- rmu.pmu_out_rsp_space[0].get;
        PMURspSpaceMsg rsp = unpack(raw);
        if (!isValid(rsp.body)) $fatal(1,"FAIL could not reserve SRAM");
        reserved <= reserved + 1;
        leasePending <= False;
    endrule
    rule grant_tiles;
        Bool grant = cycle_ctr % creditPeriod == 0 && rmu.offchip_read_credit_wanted;
        rmu.offchip_read_credit_grant(grant);
        rmu.offchip_write_credit_grant(rmu.offchip_write_credit_wanted);
        if (grant) readGrants <= readGrants + 1;
    endrule
    rule watchdog (cycle_ctr > 30000); $fatal(1,"FAIL parallel credit timeout"); endrule
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 3,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: capacity_limit,
        evict_priority: tagged Invalid,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: False },
        parallel: tagged Valid ParallelConfig {
            n: 2,
            m: 2,
            rows_per_mgroup: 2,
            cols_per_chunk: 2,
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

    // Input tiles in blocked order: sub-blocks of (mg, cc) each 4 tiles
    // Tile data values = logical row-major index
    function UInt#(32) input_idx(UInt#(32) i);
        case (i)
            // sb(mg=0,cc=0): rows 0-1, cols 0-1
            0: return 0;   1: return 1;   2: return 4;   3: return 5;
            // sb(mg=0,cc=1): rows 0-1, cols 2-3
            4: return 2;   5: return 3;   6: return 6;   7: return 7;
            // sb(mg=1,cc=0): rows 2-3, cols 0-1
            8: return 8;   9: return 9;  10: return 12;  11: return 13;
            // sb(mg=1,cc=1): rows 2-3, cols 2-3
           12: return 10;  13: return 11;  14: return 14;  15: return 15;
           default: return 0;
        endcase
    endfunction

    // Input stop tokens (blocked hierarchy)
    function StopToken input_st(UInt#(32) i);
        case (i)
            0: return 0;  1: return 1;  2: return 0;  3: return 2;
            4: return 0;  5: return 1;  6: return 0;  7: return 3;
            8: return 0;  9: return 1; 10: return 0; 11: return 2;
           12: return 0; 13: return 1; 14: return 0; 15: return 4;
           default: return 0;
        endcase
    endfunction

    // Expected output: row-major order
    function UInt#(32) expected_idx(UInt#(32) i) = i;

    // Expected output stop tokens: st=1 at row end, st=2 at tile end
    function StopToken expected_st(UInt#(32) i);
        UInt#(32) col = i % 4;
        UInt#(32) row = i / 4;
        StopToken result = (col == 3 && row == 3) ? 2 :
                           (col == 3)             ? 1 : 0;
        return result;
    endfunction

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) fail_count <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);

    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .tst}
            &&& d matches tagged Tag_Tile .tile_data) begin
            UInt#(32) idx = unpack(truncate(pack(tile_data)));
            UInt#(32) exp_idx = expected_idx(tile_count);
            StopToken exp_st = expected_st(tile_count);

            $display("[cc %0d] OUT[%0d]: idx=%0d st=%0d  (expect idx=%0d st=%0d)%s%s",
                     cycle_ctr, tile_count, idx, st, exp_idx, exp_st,
                     (idx != exp_idx) ? " IDX_MISMATCH" : "",
                     (st != exp_st) ? " ST_MISMATCH" : "");

            if (tile_count >= readGrants) $fatal(1,"FAIL parallel response without tile credit");
            if (idx != exp_idx || st != exp_st)
                fail_count <= fail_count + 1;

            tile_count <= tile_count + 1;
        end
    endrule

    rule drain_token_out (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        $display("[cc %0d] TOKEN_OUT captured", cycle_ctr);
    endrule

    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[d].get(); endrule
        if(d != 0) begin rule drain_rsp_space; let _ <- rmu.pmu_out_rsp_space[d].get(); endrule end
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[d].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[d].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[d].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    mkAutoFSM(seq
        $display("\n===== PMU Parallel B2L Test (4x4, n=2, m=2) =====");

        action
            let limit20 <- $test$plusargs("slots20");
            capacity_limit <= 20;
            let fast <- $test$plusargs("fast");creditPeriod <= fast ? 1 : 64;
        endaction
        await(reserved == fromInteger(valueOf(SETS)));
        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] Configured", cycle_ctr);

        for (gen_idx <= 0; gen_idx < fromInteger(valueOf(TOTAL_TILES)); gen_idx <= gen_idx + 1)
            action
                in_fifos[0].enq(pack(make_tile(input_idx(gen_idx), input_st(gen_idx))));
            endaction
        $display("[cc %0d] Stored %0d tiles (blocked order)", cycle_ctr, valueOf(TOTAL_TILES));

        while (tile_count < fromInteger(valueOf(TOTAL_TILES)) && cycle_ctr < 10000)
            noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles received: %0d / %0d", tile_count, valueOf(TOTAL_TILES));
            $display("Failures:       %0d", fail_count);
            $display("PARALLEL_TILE_CREDITS grants=%0d outputs=%0d",readGrants,tile_count);
            rmu.print_stats();
            if (tile_count >= fromInteger(valueOf(TOTAL_TILES)) && fail_count == 0)
                $display("PASSED");
            else if (tile_count < fromInteger(valueOf(TOTAL_TILES)))
                $display("FAILED: timeout");
            else
                $display("FAILED: %0d mismatches", fail_count);
        endaction
    endseq);

    rule timeout if (cycle_ctr > 10000);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d", cycle_ctr, tile_count);
        $finish(1);
    endrule
endmodule
