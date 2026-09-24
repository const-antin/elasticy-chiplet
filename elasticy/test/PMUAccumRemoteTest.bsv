// Reserves DUT pages through the public lease interface, forcing partials
// through peer BRAM and local off-chip overflow.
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
module mkPMUAccumRemoteTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkFIFOF);
    FIFOF#(ChannelMessageBits) nb_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    GlobalPortID gid = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid gid);
    let rmu <- mkMemoryUnit(ins, outs, my_id, 1, 0, 0, nb_in, nb_out, unpack(4'b0100));
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) peer_in <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) peer_out <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) peer_nb_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) peer_nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) peer_id <- mkReg(tagged Invalid);
    let peer <- mkMemoryUnit(peer_in, peer_out, peer_id, 0, 0, 0, peer_nb_in, peer_nb_out, unpack(4'b1000));
    Reg#(UInt#(32)) remote_stores <- mkReg(0);
    Reg#(UInt#(32)) remote_reads <- mkReg(0);
    Reg#(UInt#(32)) remote_updates <- mkReg(0);
    Reg#(UInt#(32)) remote_acks <- mkReg(0);
    mkConnection(rmu.pmu_out_req_space[2], peer.pmu_in_req_space[3]);
    mkConnection(peer.pmu_out_req_space[3], rmu.pmu_in_req_space[2]);
    mkConnection(rmu.pmu_out_rsp_space[2], peer.pmu_in_rsp_space[3]);
    mkConnection(peer.pmu_out_rsp_space[3], rmu.pmu_in_rsp_space[2]);
    mkConnection(rmu.pmu_out_dealloc[2], peer.pmu_in_dealloc[3]);
    mkConnection(peer.pmu_out_dealloc[3], rmu.pmu_in_dealloc[2]);
    mkConnection(peer.pmu_out_upd[3], rmu.pmu_in_upd[2]);
    mkConnection(rmu.pmu_out_req_data[2], peer.pmu_in_req_data[3]);
    mkConnection(peer.pmu_out_req_data[3], rmu.pmu_in_req_data[2]);
    rule noc_to_peer;
        let raw <- rmu.pmu_noc_out.get;
        PMUNocMsg msg = unpack(raw);
        if (msg.operation == NocAccumUpdate || msg.operation == NocAccumDrain || msg.operation == NocAccumForce) remote_updates <= remote_updates + 1;
        if (msg.operation == NocData && !msg.is_load) remote_stores <= remote_stores + 1;
        peer.pmu_noc_in.put(raw);
    endrule
    rule noc_to_dut;
        let raw <- peer.pmu_noc_out.get;
        PMUNocMsg msg = unpack(raw);
        if (msg.operation == NocAccumAck) remote_acks <= remote_acks + 1;
        else if (msg.is_load) remote_reads <= remote_reads + 1;
        rmu.pmu_noc_in.put(raw);
    endrule
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) ends <- mkReg(0);
    Reg#(UInt#(32)) errors <- mkReg(0);
    Reg#(UInt#(32)) tile_count <- mkReg(1152);
    Reg#(Bool) fill_only <- mkReg(False);
    Reg#(Bool) metadata <- mkReg(False);
    Reg#(Bool) force_close <- mkReg(False);
    Reg#(Bool) throttle_credits <- mkReg(False);
    Reg#(UInt#(32)) idx <- mkReg(0);
    Reg#(UInt#(32)) pass <- mkReg(0);
    Reg#(UInt#(32)) epoch <- mkReg(0);
    Reg#(UInt#(32)) num_epochs <- mkReg(1);
    Reg#(UInt#(32)) leased_pages <- mkReg(0);
    Reg#(Bool) lease_pending <- mkReg(False);
    Reg#(UInt#(32)) offchip_read_grants <- mkReg(0);
    Reg#(UInt#(32)) offchip_write_grants <- mkReg(0);
    Reg#(Bool) evict_overlap <- mkReg(False);
    Reg#(Bool) peer_feed_active <- mkReg(False);
    Reg#(Bool) evict_peer <- mkReg(False);
    Reg#(Bool) hold_owner_output <- mkReg(False);
    Reg#(Bool) release_owner_output <- mkReg(False);
    Reg#(UInt#(32)) peer_received <- mkReg(0);
    Reg#(UInt#(32)) peer_errors <- mkReg(0);
    Reg#(UInt#(32)) peer_ends <- mkReg(0);
    Reg#(Bool) delay_links <- mkReg(False);
    Reg#(Bool) link_captured <- mkReg(False);
    Reg#(Bool) link_released <- mkReg(False);
    Reg#(UInt#(32)) epoch_updates <- mkReg(0);
    Reg#(UInt#(32)) epoch_acks <- mkReg(0);
    Reg#(UInt#(32)) link_release_cycle <- mkReg(0);
    FIFOF#(PMUUpdBits) held_link <- mkFIFOF;
    Reg#(UInt#(32)) peer_idx <- mkReg(0);
    Reg#(UInt#(32)) peer_read_grants <- mkReg(0);
    Reg#(UInt#(32)) peer_write_grants <- mkReg(0);

    // Hold only the first cross-page link; later links must still drain so
    // the fill can finish. Release it after the updater reaches that boundary.
    rule peer_pressure_tail (peer_feed_active && peer_idx < 1024);
        peer_in[0].enq(pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile extend(pack(peer_idx)), 0, 0), id: gid }));
        peer_idx <= peer_idx + 1;
        if (peer_idx + 1 == 1024) peer_feed_active <= False;
    endrule

    rule peer_loop_token (hold_owner_output);
        peer_in[1].enq(peer_out[0].first);
        peer_out[0].deq;
    endrule
    rule peer_check_output (hold_owner_output && (peer_received < 1030 || release_owner_output));
        ChannelMessage cm = unpack(peer_out[1].first);
        peer_out[1].deq;
        if (cm.body matches tagged Tag_Data {.data, .st, .tst} &&& data matches tagged Tag_Tile .tile) begin
            if (tile != extend(pack(peer_received)) || st != 0 || tst != 0) begin
                if (peer_errors < 8) $display("MISMATCH owner read idx=%0d tile=%h st=%0d tst=%0d", peer_received, tile, st, tst);
                peer_errors <= peer_errors + 1;
            end
            peer_received <= peer_received + 1;
        end else if (cm.body matches tagged Tag_EndToken) peer_ends <= peer_ends + 1;
    endrule

    rule forward_link;
        let raw <- rmu.pmu_out_upd[2].get;
        if (delay_links && !link_captured) begin
            held_link.enq(raw);
            link_captured <= True;
        end else peer.pmu_in_upd[3].put(raw);
    endrule
    rule arm_link_release (held_link.notEmpty && remote_updates >= epoch_updates + 8 && link_release_cycle == 0);
        link_release_cycle <= cycle + 32;
    endrule
    rule check_held_link (delay_links && link_captured && !link_released
                          && remote_acks > epoch_acks + 7);
        $fatal(1, "stale successor acknowledged before held link arrived, epoch=%0d", epoch);
    endrule
    rule release_link (link_release_cycle != 0 && cycle >= link_release_cycle);
        peer.pmu_in_upd[3].put(held_link.first);
        held_link.deq;
        link_released <= True;
    endrule

    // Delay until initial VP mapping initialization has completed. Requests
    // arrive on E from the fake client (2,0), reserving only the DUT SRAM.
    rule reserve_page (cycle > 2000 && leased_pages < fromInteger(valueOf(SETS)) && !lease_pending);
        rmu.pmu_in_req_space[3].put(pack(msgReqSpace(2, 0)));
        lease_pending <= True;
    endrule
    rule collect_lease;
        let raw <- rmu.pmu_out_rsp_space[3].get();
        PMURspSpaceMsg rsp = unpack(raw);
        lease_pending <= False;
        if (rsp.body matches tagged Valid .space) begin
            leased_pages <= leased_pages + 1;
            $display("LEASE[%0d] owner=(%0d,%0d) vp=%0d", leased_pages, space.loc.x, space.loc.y, space.loc.vp);
        end
    endrule
    rule tick;
        cycle <= cycle + 1;
    endrule
    rule credits;
        Bool grant = !throttle_credits || (cycle >= 5000 && cycle % 16 == 0);
        if (grant && rmu.offchip_read_credit_wanted) offchip_read_grants <= offchip_read_grants + 1;
        if (grant && rmu.offchip_write_credit_wanted) offchip_write_grants <= offchip_write_grants + 1;
        rmu.offchip_read_credit_grant(grant && rmu.offchip_read_credit_wanted);
        rmu.offchip_write_credit_grant(grant && rmu.offchip_write_credit_wanted);
        peer.offchip_read_credit_grant(grant && peer.offchip_read_credit_wanted);
        peer.offchip_write_credit_grant(grant && peer.offchip_write_credit_wanted);
        if (grant && peer.offchip_read_credit_wanted) peer_read_grants <= peer_read_grants + 1;
        if (grant && peer.offchip_write_credit_wanted) peer_write_grants <= peer_write_grants + 1;
        if (throttle_credits && grant) begin
            let ticks <- $time;
            $display("[PMU_TEST_GRANT CC:%0d]", ticks / 10);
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
    rule loop_token;
        ChannelMessage token = unpack(outs[0].first);
        $display("TOKEN ", fshow(token));
        ins[1].enq(outs[0].first);
        outs[0].deq;
    endrule
    rule check_output (cycle % 7 != 0);
        ChannelMessage cm = unpack(outs[1].first);
        outs[1].deq;
        if (cm.body matches tagged Tag_Data {.data, .st, .tst} &&& data matches tagged Tag_Tile .tile) begin
            UInt#(32) output_idx = received - epoch * tile_count;
            Tile first_value = extend(pack(output_idx + epoch * 4096));
            StopToken expected_st = (output_idx + 1 == tile_count) ? (force_close ? 3 : 4) : 0;
            // A nonzero second pass makes misplaced RMWs visible even when
            // a wrapped cursor happens to find the correct final stop tile.
            Tile expected_tile = fill_only ? first_value
                : add_tile(first_value, scalar_to_tile(unpack(1)));
            TileSt expected_tst = metadata ? (output_idx + 1 == tile_count ? (fill_only ? 2 : 6) : 3) : 0;
            if (st != expected_st || tile != expected_tile || tst != expected_tst) begin
                if (errors < 12) $display("MISMATCH idx=%0d st=%0d expected_st=%0d tile=%h expected=%h", received, st, expected_st, tile, expected_tile);
                errors <= errors + 1;
            end
            received <= received + 1;
        end else if (cm.body matches tagged Tag_EndToken) ends <= ends + 1;
    endrule
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        if (d != 2) begin
            rule drain_req_space; let _ <- rmu.pmu_out_req_space[d].get(); endrule
            if (d != 3) begin
                rule drain_rsp_space; let _ <- rmu.pmu_out_rsp_space[d].get(); endrule
            end
            rule drain_dealloc; let _ <- rmu.pmu_out_dealloc[d].get(); endrule
            rule drain_upd; let _ <- rmu.pmu_out_upd[d].get(); endrule
            rule drain_req_data; let _ <- rmu.pmu_out_req_data[d].get(); endrule
        end
        if (d != 3) begin
            rule peer_req_space; let _ <- peer.pmu_out_req_space[d].get(); endrule
            rule peer_rsp_space; let _ <- peer.pmu_out_rsp_space[d].get(); endrule
            rule peer_dealloc; let _ <- peer.pmu_out_dealloc[d].get(); endrule
            rule peer_upd; let _ <- peer.pmu_out_upd[d].get(); endrule
            rule peer_req_data; let _ <- peer.pmu_out_req_data[d].get(); endrule
        end
    end
    rule drain_noc; nb_out.deq; endrule
    mkAutoFSM(seq
        await(leased_pages == fromInteger(valueOf(SETS)));
        action
            let move_peer <- $test$plusargs("peer_evict");
            let owner_hold <- $test$plusargs("owner_hold");
            hold_owner_output <= owner_hold;
            let overlap_evict <- $test$plusargs("evict_overlap");
            evict_overlap <= overlap_evict;
            evict_peer <= move_peer || owner_hold || overlap_evict;
            let late_links <- $test$plusargs("links");
            delay_links <= late_links;
            let use_medium_case <- $test$plusargs("medium");
            let use_small_case <- $test$plusargs("small");
            let use_spill_case <- $test$plusargs("spill");
            let use_force_case <- $test$plusargs("force");
            let use_credit_case <- $test$plusargs("credits");
            let one_tile <- $test$plusargs("one");
            let ragged <- $test$plusargs("ragged");
            if (one_tile) tile_count <= 1;
            else if (ragged) tile_count <= 13;
            else if (use_small_case) tile_count <= 8;
            else if (use_medium_case) tile_count <= 512;
            else if (use_spill_case) tile_count <= 1152;
            let only_fill <- $test$plusargs("fillonly");
            let check_metadata <- $test$plusargs("metadata");
            fill_only <= only_fill;
            metadata <= check_metadata;
            force_close <= use_force_case || only_fill;
            throttle_credits <= use_credit_case;
            let repeated <- $test$plusargs("epochs");
            num_epochs <= repeated ? 3 : 1;
            if (repeated && (move_peer || owner_hold || overlap_evict))
                $fatal(1, "epochs mode requires an unconfigured peer");
        endaction
        // Fully drain each context, then reconfigure and reuse returned leases.
        for (epoch <= 0; epoch < num_epochs; epoch <= epoch + 1) seq
            action
                if (delay_links && (fill_only || tile_count <= 8))
                    $fatal(1, "delayed links require an update across a page boundary");
                link_captured <= False;
                link_released <= False;
                link_release_cycle <= 0;
                epoch_updates <= remote_updates;
                epoch_acks <= remote_acks;
            endaction
            rmu.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
                passthrough: False, rank: 2, data_input_idx: 0, token_input_idx: 1,
                token_output_idx: 0, data_output_idx: 1, storage_limit: 10,
                evict_priority: tagged Valid 4, accum_rank: tagged Valid 4,
                repeat_cfg: RepeatConfig { count: 0, rank: 0, promotes: False },
                parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False });
            for (pass <= 0; pass < (fill_only ? 1 : 2); pass <= pass + 1) seq
                for (idx <= 0; idx < tile_count; idx <= idx + 1) action
                    StopToken st = (idx + 1 == tile_count) ? ((pass == 0 || force_close) ? 2 : 5) : 0;
                    Tile tile = pass == 0 ? extend(pack(idx + epoch * 4096)) : scalar_to_tile(unpack(1));
                    ins[0].enq(pack(ChannelMessage { body: tagged Tag_Data tuple3(tagged Tag_Tile tile, st, metadata ? (pass == 0 ? 3 : 7) : 0), id: gid }));
                endaction
                if (pass == 0 && evict_peer) seq
                    await(remote_stores == (tile_count < 1024 ? tile_count : 1024));
                    delay(64);
                    peer_id <= tagged Valid gid;
                    peer.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {
                        size_hint: 0, passthrough: False, rank: 15,
                        data_input_idx: 0, token_input_idx: 1, token_output_idx: 0, data_output_idx: 1,
                        storage_limit: 65535, evict_priority: tagged Valid 0, accum_rank: tagged Invalid,
                        repeat_cfg: RepeatConfig { count: 0, rank: 0, promotes: False },
                        parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False });
                    // Priority zero makes the completed rank-four hosted pages
                    // eviction candidates while this ordinary local stream fills.
                    for (peer_idx <= 0; peer_idx < (evict_overlap ? 504 : (hold_owner_output ? 1152 : 1024)); peer_idx <= peer_idx + 1) action
                        peer_in[0].enq(pack(ChannelMessage {
                            body: tagged Tag_Data tuple3(tagged Tag_Tile extend(pack(peer_idx)), 0, 0), id: gid }));
                    endaction
                    // Leave one free page, then fill the rest concurrently with
                    // the issuer's second pass. This races eviction admission with
                    // actual owner RMW requests instead of moving pages beforehand.
                    if (evict_overlap) peer_feed_active <= True;
                    if (hold_owner_output) seq
                        peer_in[0].enq(pack(ChannelMessage {body: tagged Tag_EndToken, id: gid}));
                        await(peer_received == 1030);
                        // The owner now holds an ordinary off-chip read behind
                        // application backpressure while serving remote updates.
                        delay(128);
                    endseq
                    if (!evict_overlap) delay(64);
                endseq
            endseq
            await(!peer_feed_active);
            ins[0].enq(pack(ChannelMessage { body: tagged Tag_EndToken, id: gid }));
            await(ends == epoch + 1);
            if (hold_owner_output) seq
                // All remote updates and readback must finish before releasing
                // the unrelated ordinary owner output.
                release_owner_output <= True;
                await(peer_ends == 1);
            endseq
            if (delay_links) action
                if (!link_released) $fatal(1, "missing delayed-link coverage in epoch %0d", epoch);
            endaction
            delay(30);
        endseq
        action
            $display("OFFCHIP read_grants=%0d write_grants=%0d", offchip_read_grants, offchip_write_grants);
            $display("REMOTE updates=%0d acks=%0d reads=%0d leased=%0d", remote_updates, remote_acks, remote_reads, leased_pages);
            if (received != tile_count * num_epochs || errors != 0 || ends != num_epochs) $display("FAIL tiles=%0d ends=%0d errors=%0d", received, ends, errors);
            else if (remote_updates != num_epochs * ((fill_only ? 0 : (tile_count < 1024 ? tile_count : 1024))
                        + (force_close && tile_count <= 1024 ? 1 : 0))
                    || remote_updates != remote_acks || remote_reads != num_epochs * (tile_count < 1024 ? tile_count : 1024))
                $display("FAIL remote coverage updates=%0d acks=%0d reads=%0d", remote_updates, remote_acks, remote_reads);
            else if (tile_count > 1024 && (offchip_read_grants == 0 || offchip_write_grants == 0))
                $display("FAIL local off-chip coverage");
            else if (evict_peer && (peer_read_grants == 0 || peer_write_grants == 0))
                $display("FAIL owner off-chip coverage reads=%0d writes=%0d", peer_read_grants, peer_write_grants);
            else if (hold_owner_output && (peer_received != 1152 || peer_errors != 0 || peer_ends != 1))
                $display("FAIL owner held-output readback count=%0d errors=%0d ends=%0d", peer_received, peer_errors, peer_ends);
            else if (delay_links && !link_released) $display("FAIL delayed-link coverage");
            else $display("PASS tiles=%0d ends=%0d cycles=%0d force=%0d credits=%0d", received, ends, cycle, force_close, throttle_credits);
        endaction
    endseq);
endmodule
