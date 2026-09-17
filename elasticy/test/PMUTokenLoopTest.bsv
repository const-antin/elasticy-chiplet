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

typedef 0 TOKEN_DELAY;
typedef 4 TILES_PER_SET;
typedef 50 NUM_REPEATS;

module mkPMUTokenLoopTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let pmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles;
        cycle_ctr <= cycle_ctr + 1;
    endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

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
        repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: True },
        parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile_msg(UInt#(32) idx, StopToken st);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile data, st, 0, 0),
            id: gid
        };
    endfunction

    // State for token capture and re-injection
    Reg#(Maybe#(ChannelMessageBits)) saved_token <- mkReg(tagged Invalid);
    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) first_tile_cycle <- mkReg(0);
    Reg#(UInt#(32)) last_tile_cycle <- mkReg(0);
    Reg#(UInt#(32)) tiles_in_read <- mkConfigReg(0);
    Reg#(UInt#(32)) inject_count <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(UInt#(32)) delay_ctr <- mkReg(0);

    // Capture the store-complete token from token_out port
    rule save_initial_token (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        ChannelMessage m = unpack(out_fifos[0].first);
        if (m.body matches tagged Tag_Data .inner_tuple) begin
            let {inner_data, st, end_tok, t_st} = inner_tuple;
            if (inner_data matches tagged Tag_Ref .r) begin
                Ref_Inner ref_val = tpl_1(r);
                ChannelMessage fixed = ChannelMessage {
                    body: tagged Tag_Data tuple4(
                        tagged Tag_Ref tuple2(ref_val, False), 0, end_tok, t_st),
                    id: gid
                };
                saved_token <= tagged Valid pack(fixed);
                $display("[cycle %0d] Captured store-complete token", cycle_ctr);
            end
        end
    endrule

    // Drain data output tiles
    rule drain_data (out_fifos[1].notEmpty);
        out_fifos[1].deq;
        tile_count <= tile_count + 1;
        tiles_in_read <= tiles_in_read + 1;
        last_tile_cycle <= cycle_ctr;
        if (tile_count == 0) first_tile_cycle <= cycle_ctr;
    endrule

    // Drain BFS ports
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_bfs_req_space;
            let _ <- pmu.pmu_out_req_space[d].get();
        endrule
        rule drain_bfs_rsp_space;
            let _ <- pmu.pmu_out_rsp_space[d].get();
        endrule
        rule drain_bfs_dealloc;
            let _ <- pmu.pmu_out_dealloc[d].get();
        endrule
        rule drain_bfs_upd;
            let _ <- pmu.pmu_out_upd[d].get();
        endrule
        rule drain_bfs_req_data;
            let _ <- pmu.pmu_out_req_data[d].get();
        endrule
    end

    rule drain_noc (nb_out.notEmpty);
        nb_out.deq;
    endrule

    UInt#(32) expected_tiles = fromInteger(valueOf(TILES_PER_SET)) * fromInteger(valueOf(NUM_REPEATS));

    mkAutoFSM(seq
        $display("\n===== PMU Token-Loop Latency Test =====");
        $display("TILES_PER_SET=%0d  NUM_REPEATS=%0d  TOKEN_DELAY=%0d",
                 valueOf(TILES_PER_SET), valueOf(NUM_REPEATS), valueOf(TOKEN_DELAY));
        $display("Expected output tiles: %0d", expected_tiles);

        // Step 1: Configure
        action
            my_id <= tagged Valid gid;
            pmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cycle %0d] Configured.", cycle_ctr);

        // Step 2: Load one set of tiles (one tile per cycle)
        for (gen_idx <= 0; gen_idx < fromInteger(valueOf(TILES_PER_SET)); gen_idx <= gen_idx + 1)
            action
                StopToken st = (gen_idx + 1 == fromInteger(valueOf(TILES_PER_SET))) ? 1 : 0;
                in_fifos[0].enq(pack(make_tile_msg(gen_idx, st)));
                $display("[cycle %0d] Loaded tile %0d (st=%0d)", cycle_ctr, gen_idx, st);
            endaction

        // Step 3: Wait for store-complete token
        while (!isValid(saved_token)) noAction;
        $display("[cycle %0d] Token captured. Starting %0d repeats.", cycle_ctr, valueOf(NUM_REPEATS));

        // Step 4: Inject-read-delay loop
        while (inject_count < fromInteger(valueOf(NUM_REPEATS)) && cycle_ctr < 100000)
        seq
            action
                in_fifos[1].enq(saved_token.Valid);
                inject_count <= inject_count + 1;
                tiles_in_read <= 0;
            endaction

            while (tiles_in_read < fromInteger(valueOf(TILES_PER_SET)))
                noAction;

            for (delay_ctr <= 0; delay_ctr < fromInteger(valueOf(TOKEN_DELAY)); delay_ctr <= delay_ctr + 1)
                noAction;
        endseq

        // Step 5: Results
        action
            UInt#(32) elapsed = last_tile_cycle - first_tile_cycle;
            $display("\n===== RESULTS =====");
            $display("Tiles emitted:   %0d (expected %0d)", tile_count, expected_tiles);
            $display("First tile at:   cycle %0d", first_tile_cycle);
            $display("Last tile at:    cycle %0d", last_tile_cycle);
            $display("Elapsed cycles:  %0d", elapsed);
            $display("Tokens injected: %0d", inject_count);
            if (elapsed > 0)
                $display("Tiles/cycle:     %0d.%02d", tile_count / elapsed,
                         ((tile_count * 100) / elapsed) % 100);
            if (tile_count >= expected_tiles)
                $display("PASSED");
            else
                $display("FAILED: timeout at cycle %0d", cycle_ctr);
        endaction
    endseq);
endmodule
