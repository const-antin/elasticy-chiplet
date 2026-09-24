package PMUAccumWideHarness;

// Repeated full-capacity resident accumulation with an available neighbor.
// Speculative remote leases must not turn recycled local partials into remote work.
// Build with -aggressive-conditions, matching the production PMU model.
// Runtime modes: +small (8 tiles), +spill (1152), +force (End-triggered drain),
// +credits (withhold off-chip credits until cycle5000, then one every16 cycles).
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
import FShow::*;
import Connectable::*;
`ifndef TEST_TILES
`define TEST_TILES 576
`endif
module mkPMUAccumWideHarness#(Bool available_neighbor)(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkFIFOF);
    FIFOF#(ChannelMessageBits) nb_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    GlobalPortID gid = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid gid);
    let rmu <- mkMemoryUnit(ins, outs, my_id, 0, 0, 0, nb_in, nb_out, available_neighbor ? unpack(4'b1000) : replicate(False));
    Reg#(UInt#(32)) remote_requests <- mkReg(0);
    if (available_neighbor) begin
        Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) peer_in <- replicateM(mkFIFOF);
        Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) peer_out <- replicateM(mkFIFOF);
        FIFOF#(ChannelMessageBits) peer_nb_in <- mkFIFOF;
        FIFOF#(ChannelMessageBits) peer_nb_out <- mkFIFOF;
        Reg#(Maybe#(GlobalPortID)) peer_id <- mkReg(tagged Invalid);
        let peer <- mkMemoryUnit(peer_in, peer_out, peer_id, 1, 0, 0,
                                peer_nb_in, peer_nb_out, unpack(4'b0100));
        mkConnection(rmu.pmu_out_req_space[3], peer.pmu_in_req_space[2]);
        mkConnection(peer.pmu_out_req_space[2], rmu.pmu_in_req_space[3]);
        mkConnection(rmu.pmu_out_rsp_space[3], peer.pmu_in_rsp_space[2]);
        mkConnection(peer.pmu_out_rsp_space[2], rmu.pmu_in_rsp_space[3]);
        mkConnection(rmu.pmu_out_dealloc[3], peer.pmu_in_dealloc[2]);
        mkConnection(peer.pmu_out_dealloc[2], rmu.pmu_in_dealloc[3]);
        mkConnection(rmu.pmu_out_upd[3], peer.pmu_in_upd[2]);
        mkConnection(peer.pmu_out_upd[2], rmu.pmu_in_upd[3]);
        mkConnection(rmu.pmu_out_req_data[3], peer.pmu_in_req_data[2]);
        mkConnection(peer.pmu_out_req_data[2], rmu.pmu_in_req_data[3]);
        rule to_peer;
            let raw <- rmu.pmu_noc_out.get;
            peer.pmu_noc_in.put(raw);
            remote_requests <= remote_requests + 1;
        endrule
        rule from_peer;
            let raw <- peer.pmu_noc_out.get;
            rmu.pmu_noc_in.put(raw);
        endrule
        rule peer_credits;
            peer.offchip_read_credit_grant(peer.offchip_read_credit_wanted);
            peer.offchip_write_credit_grant(peer.offchip_write_credit_wanted);
        endrule
        for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
            if (d != 2) begin
                rule peer_req_space; let x <- peer.pmu_out_req_space[d].get; endrule
                rule peer_rsp_space; let x <- peer.pmu_out_rsp_space[d].get; endrule
                rule peer_dealloc; let x <- peer.pmu_out_dealloc[d].get; endrule
                rule peer_upd; let x <- peer.pmu_out_upd[d].get; endrule
                rule peer_req_data; let x <- peer.pmu_out_req_data[d].get; endrule
            end
        end
        rule peer_drain_noc; peer_nb_out.deq; endrule
    end
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) ends <- mkReg(0);
    Reg#(UInt#(32)) errors <- mkReg(0);
    Reg#(UInt#(32)) tile_count <- mkReg(`TEST_TILES);
    Reg#(Bool) force_close <- mkReg(False);
    Reg#(Bool) throttle_credits <- mkReg(False);
    Reg#(UInt#(32)) idx <- mkReg(0);
    Reg#(UInt#(32)) pass <- mkReg(0);
    Reg#(UInt#(32)) group_index <- mkReg(0);
    Reg#(UInt#(32)) groups <- mkReg(1);
    Reg#(UInt#(32)) passes <- mkReg(2);
    Reg#(Bool) recycle <- mkReg(False);
    Reg#(Bool) fast <- mkReg(False);
    Reg#(Bool) sending <- mkReg(False);
    Reg#(Bool) hold_token <- mkReg(False);
    Reg#(Bool) overlap <- mkReg(False);
    Reg#(UInt#(32)) first_fast_input <- mkReg(0);
    Reg#(UInt#(32)) last_fast_input <- mkReg(0);
    Reg#(Bool) input_done <- mkReg(False);
    Reg#(Bool) retention <- mkReg(False);
    Reg#(Bool) pooled <- mkReg(False);
    Reg#(Bool) fill_only <- mkReg(False);
    Reg#(Bool) check_spare_credits <- mkReg(False);
    rule tick;
        cycle <= cycle + 1;
    endrule
    rule credits;
        Bool grant = !throttle_credits || (cycle >= 5000 && cycle % 16 == 0);
        rmu.offchip_read_credit_grant(grant && rmu.offchip_read_credit_wanted);
        rmu.offchip_write_credit_grant(grant && rmu.offchip_write_credit_wanted);
        if (throttle_credits && grant) begin
            let ticks <- $time;
            $display("[PMU_TEST_GRANT CC:%0d]", ticks / 10);
        end
    endrule
    // A full SRAM partial leaves an off-chip spare for a later allocation.
    // Its presence must not request write credits during resident updates.
    // Stay clear of the fill/drain edges to allow registered credit intent.
    rule check_resident_credits (check_spare_credits && pass == 1
                                && idx >= 16 && idx < tile_count - 16);
        if (rmu.offchip_write_credit_wanted) begin
            $display("FAIL unused off-chip spare requested write credit during resident accumulation");
            $finish(1);
        end
    endrule
    rule timeout (cycle == 500000);
        begin
            $display("FAIL timeout received=%0d ends=%0d errors=%0d", received, ends, errors);
            $display("generator pass=%0d idx=%0d", pass, idx);
            rmu.print_stats();
            $finish(1);
        end
    endrule
    // Hold references long past the reclamation grace. The second partial
    // must still finish off-chip while no earlier result can be reclaimed.
    rule check_token_hold_progress (hold_token && cycle == 99999);
        if (!input_done) begin
            $display("FAIL accumulation did not progress while result tokens were held");
            $finish(1);
        end
    endrule
    // Start draining the first result during the next partial's updates.
    // Both streams then reach off-chip storage concurrently.
    rule loop_token ((!hold_token || cycle >= 100000)
            && (!overlap || group_index > 1 || (group_index == 1 && pass > 0)));
        ChannelMessage token = unpack(outs[0].first);
        $display("TOKEN ", fshow(token));
        ins[1].enq(outs[0].first);
        outs[0].deq;
    endrule
    rule check_output ((fast || cycle % 7 != 0)
            && (!retention || received < 1030 || input_done));
        ChannelMessage cm = unpack(outs[1].first);
        outs[1].deq;
        if (cm.body matches tagged Tag_Data {.data, .st, .tst} &&& data matches tagged Tag_Tile .tile) begin
            StopToken expected_st = ((received + 1) % tile_count == 0) ? (pooled ? 2 : (force_close ? 3 : 4)) : 0;
            // A nonzero second pass makes misplaced RMWs visible even when
            // a wrapped cursor happens to find the correct final stop tile.
            Tile expected_tile = extend(pack(received % tile_count + (received / tile_count) * 4096));
            if (!fill_only)
                for (Integer contribution = 1; contribution < 4; contribution = contribution + 1)
                    if (fromInteger(contribution) < passes)
                        expected_tile = add_tile(expected_tile, scalar_to_tile(unpack(1)));
            if (st != expected_st || tile != expected_tile || tst != 0) begin
                if (errors < 12) $display("MISMATCH idx=%0d st=%0d expected_st=%0d tile=%h expected=%h", received, st, expected_st, tile, expected_tile);
                errors <= errors + 1;
            end
            received <= received + 1;
        end else if (cm.body matches tagged Tag_EndToken) ends <= ends + 1;
    endrule
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        if (!available_neighbor || d != 3) begin
            rule drain_req_space; let x <- rmu.pmu_out_req_space[d].get; endrule
            rule drain_rsp_space; let x <- rmu.pmu_out_rsp_space[d].get; endrule
            rule drain_dealloc; let x <- rmu.pmu_out_dealloc[d].get; endrule
            rule drain_upd; let x <- rmu.pmu_out_upd[d].get; endrule
            rule drain_req_data; let x <- rmu.pmu_out_req_data[d].get; endrule
        end
    end
    rule drain_noc; nb_out.deq; endrule
    rule send_fast (sending);
        if (idx == 0 && pass == 0 && group_index == 0) first_fast_input <= cycle;
        last_fast_input <= cycle;
        StopToken st = (idx + 1 == tile_count)
            ? ((pass + 1 < passes || force_close) ? (pooled ? 1 : 2) : (pooled ? 3 : 5)) : 0;
        Tile tile = pass == 0 ? extend(pack(idx + group_index * 4096)) : scalar_to_tile(unpack(1));
        ins[0].enq(pack(ChannelMessage { body: tagged Tag_Data tuple3(tagged Tag_Tile tile, st, 0), id: gid }));
        if (idx + 1 < tile_count) idx <= idx + 1;
        else begin
            idx <= 0;
            if (pass + 1 < (fill_only ? 1 : passes)) pass <= pass + 1;
            else begin
                pass <= 0;
                group_index <= group_index + 1;
                if (group_index + 1 == groups) sending <= False;
            end
        end
    endrule
    mkAutoFSM(seq
        action
            let use_small_case <- $test$plusargs("small");
            let use_spill_case <- $test$plusargs("spill");
            let use_force_case <- $test$plusargs("force");
            let use_fill_only <- $test$plusargs("fillonly");
            fill_only <= use_fill_only;
            let fast_input <- $test$plusargs("fast");
            fast <= fast_input;
            let repeated_capacity <- $test$plusargs("recycle");
            recycle <= repeated_capacity;
            passes <= repeated_capacity ? 4 : 2;
            let check_spare <- $test$plusargs("creditspare");
            check_spare_credits <= check_spare;
            let use_credit_case <- $test$plusargs("credits");
            let use_pool <- $test$plusargs("pooled");
            pooled <= use_pool;
            let overlap_updates <- $test$plusargs("overlap");
            overlap <= overlap_updates;
            let hold_references <- $test$plusargs("tokenhold");
            hold_token <= hold_references;
            let hold_output <- $test$plusargs("retention");
            retention <= hold_output;
            groups <= repeated_capacity ? 8 : ((hold_output || hold_references || overlap_updates) ? 2 : 1);
            if (use_small_case || use_pool) tile_count <= 8;
            else if (check_spare || repeated_capacity) tile_count <= 1024;
            else if (use_spill_case) tile_count <= 1152;
            force_close <= use_force_case;
            throttle_credits <= use_credit_case;
        endaction
        rmu.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: pooled ? 8 : 0,
            passthrough: False, rank: pooled ? 1 : 2, data_input_idx: 0, token_input_idx: 1,
            token_output_idx: 0, data_output_idx: 1, storage_limit: 10,
            evict_priority: tagged Valid 4, accum_rank: tagged Valid (pooled ? 3 : 4),
            repeat_cfg: RepeatConfig { count: pooled ? 1 : 0, rank: 1, promotes: False },
            parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False });
        if (fast) seq
            sending <= True;
            await(!sending);
        endseq
        else seq
            for (group_index <= 0; group_index < groups; group_index <= group_index + 1) seq
            for (pass <= 0; pass < (fill_only ? 1 : passes); pass <= pass + 1) seq
                for (idx <= 0; idx < tile_count; idx <= idx + 1) action
                    StopToken st = (idx + 1 == tile_count) ? ((pass + 1 < passes || force_close) ? (pooled ? 1 : 2) : (pooled ? 3 : 5)) : 0;
                    Tile tile = pass == 0 ? extend(pack(idx + group_index * 4096)) : scalar_to_tile(unpack(1));
                    ins[0].enq(pack(ChannelMessage { body: tagged Tag_Data tuple3(tagged Tag_Tile tile, st, 0), id: gid }));
                endaction
            endseq
            endseq
        endseq
        input_done <= True;
        ins[0].enq(pack(ChannelMessage { body: tagged Tag_EndToken, id: gid }));
        await(ends > 0);
        delay(30);
        action
            UInt#(32) input_span = last_fast_input - first_fast_input + 1;
            UInt#(32) input_count = tile_count * groups * (fill_only ? 1 : passes);
            if (fast) $display("INPUT count=%0d cycles=%0d", input_count, input_span);
            Bool resident_slow = recycle && fast && !hold_token && !throttle_credits
                && input_span * 95 > input_count * 100;
            if (resident_slow) $display("FAIL resident accumulation input throughput below 0.95");
            if (recycle) rmu.print_stats();
            Bool remote_spill = recycle && remote_requests != 0;
            if (remote_spill) $display("FAIL resident recycled partial spilled to neighbor: requests=%0d", remote_requests);
            if (received != tile_count * groups || errors != 0 || ends != 1 || resident_slow || remote_spill) $display("FAIL tiles=%0d ends=%0d errors=%0d", received, ends, errors);
            else $display("PASS tiles=%0d ends=%0d cycles=%0d force=%0d credits=%0d", received, ends, cycle, force_close, throttle_credits);
        endaction
    endseq);
endmodule

endpackage
