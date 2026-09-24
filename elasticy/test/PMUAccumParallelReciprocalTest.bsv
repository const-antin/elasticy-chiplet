// Two real issuers accumulate into each other's leased SRAM. Hold both result
// consumers until both matrices commit: load replies and atomic acknowledgments
// share the production NoC path. No PMU internal state is modified.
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
module mkPMUAccumParallelReciprocalTest(Empty);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) release_outputs <- mkReg(False);
    Reg#(Bool) held_outputs <- mkReg(False);
    Reg#(UInt#(32)) group_count <- mkReg(1);
    Reg#(Bool) throttle <- mkReg(False);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0};
    rule tick; cycle <= cycle + 1; endrule
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) a_in <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) a_out <- replicateM(mkFIFOF);
    FIFOF#(ChannelMessageBits) a_nb_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) a_nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) a_id <- mkReg(tagged Valid gid);
    let a <- mkMemoryUnit(a_in, a_out, a_id, 0, 0, 0, a_nb_in, a_nb_out, unpack(4'b1000));
    FIFOF#(VPReference) a_leases <- mkSizedFIFOF(valueOf(SETS));
    Reg#(UInt#(32)) a_reserved <- mkReg(0);
    Reg#(Bool) a_pending <- mkReg(False);
    Reg#(UInt#(32)) a_sent <- mkReg(0);
    Reg#(UInt#(32)) a_received <- mkReg(0);
    Reg#(UInt#(32)) a_ends <- mkReg(0);
    Reg#(UInt#(32)) a_errors <- mkReg(0);
    Reg#(UInt#(32)) a_updates <- mkReg(0);
    Reg#(UInt#(32)) a_acks <- mkReg(0);
    Reg#(UInt#(32)) a_results <- mkReg(0);
    Reg#(UInt#(32)) a_oc_grants <- mkReg(0);
    Reg#(Bool) a_enabled <- mkReg(False);
    Reg#(Bool) a_end_sent <- mkReg(False);
    // Reserve through N; keep every real lease for the other issuer.
    rule reserve_a (cycle > 2000 && a_reserved < fromInteger(valueOf(SETS)) && !a_pending);
        a.pmu_in_req_space[0].put(pack(msgReqSpace(0, 1)));
        a_pending <= True;
    endrule
    rule lease_a;
        let raw <- a.pmu_out_rsp_space[0].get;
        PMURspSpaceMsg rsp = unpack(raw);
        a_pending <= False;
        if (rsp.body matches tagged Valid .space) begin
            a_leases.enq(space.loc);
            a_reserved <= a_reserved + 1;
        end
    endrule
    rule credits_a;
        Bool grant = !throttle || cycle % 16 == 0;
        a.offchip_read_credit_grant(grant && a.offchip_read_credit_wanted);
        if (grant && a.offchip_read_credit_wanted) a_oc_grants <= a_oc_grants + 1;
        a.offchip_write_credit_grant(grant && a.offchip_write_credit_wanted);
    endrule
    rule feed_a (a_enabled && a_sent < group_count * 1024);
        UInt#(32) idx = a_sent % 512;
        Bool second_pass = (a_sent / 512) % 2 == 1;
        StopToken st = idx == 511 ? (second_pass ? 5 : 4)
            : (idx == 255 ? 3 : ((idx + 1) % 128 == 0 ? 1 : 0));
        Tile tile = second_pass ? scalar_to_tile(unpack(1)) : extend(pack(idx + 0));
        a_in[0].enq(pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile tile, st, 0), id: gid}));
        a_sent <= a_sent + 1;
    endrule
    rule finish_a (a_sent == group_count * 1024 && !a_end_sent);
        a_in[0].enq(pack(ChannelMessage {body: tagged Tag_EndToken, id: gid}));
        a_end_sent <= True;
    endrule
    rule token_a;
        ChannelMessage cm = unpack(a_out[0].first);
        if (cm.body matches tagged Tag_Data {.data, .st, .tst} &&& data matches tagged Tag_Ref .pointer)
            a_results <= a_results + 1;
        a_in[1].enq(a_out[0].first);
        a_out[0].deq;
    endrule
    rule check_a (release_outputs && cycle % 7 != 0);
        ChannelMessage cm = unpack(a_out[1].first);
        a_out[1].deq;
        if (cm.body matches tagged Tag_Data {.data, .st, .tst} &&& data matches tagged Tag_Tile .tile) begin
            UInt#(32) idx = a_received % 512;
            Tile expected = add_tile(extend(pack(idx + 0)), scalar_to_tile(unpack(1)));
            if (tile != expected || st != (idx == 511 ? 2 : ((idx + 1) % 128 == 0 ? 1 : 0)) || tst != 0) begin
                if (a_errors < 8) $display("MISMATCH a idx=%0d tile=%h expected=%h st=%0d tst=%0d", a_received, tile, expected, st, tst);
                a_errors <= a_errors + 1;
            end
            a_received <= a_received + 1;
        end else if (cm.body matches tagged Tag_EndToken) a_ends <= a_ends + 1;
    endrule
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) b_in <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) b_out <- replicateM(mkFIFOF);
    FIFOF#(ChannelMessageBits) b_nb_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) b_nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) b_id <- mkReg(tagged Valid gid);
    let b <- mkMemoryUnit(b_in, b_out, b_id, 1, 0, 0, b_nb_in, b_nb_out, unpack(4'b0100));
    FIFOF#(VPReference) b_leases <- mkSizedFIFOF(valueOf(SETS));
    Reg#(UInt#(32)) b_reserved <- mkReg(0);
    Reg#(Bool) b_pending <- mkReg(False);
    Reg#(UInt#(32)) b_sent <- mkReg(0);
    Reg#(UInt#(32)) b_received <- mkReg(0);
    Reg#(UInt#(32)) b_ends <- mkReg(0);
    Reg#(UInt#(32)) b_errors <- mkReg(0);
    Reg#(UInt#(32)) b_updates <- mkReg(0);
    Reg#(UInt#(32)) b_acks <- mkReg(0);
    Reg#(UInt#(32)) b_results <- mkReg(0);
    Reg#(UInt#(32)) b_oc_grants <- mkReg(0);
    Reg#(Bool) b_enabled <- mkReg(False);
    Reg#(Bool) b_end_sent <- mkReg(False);
    // Reserve through N; keep every real lease for the other issuer.
    rule reserve_b (cycle > 2000 && b_reserved < fromInteger(valueOf(SETS)) && !b_pending);
        b.pmu_in_req_space[0].put(pack(msgReqSpace(1, 1)));
        b_pending <= True;
    endrule
    rule lease_b;
        let raw <- b.pmu_out_rsp_space[0].get;
        PMURspSpaceMsg rsp = unpack(raw);
        b_pending <= False;
        if (rsp.body matches tagged Valid .space) begin
            b_leases.enq(space.loc);
            b_reserved <= b_reserved + 1;
        end
    endrule
    rule credits_b;
        Bool grant = !throttle || cycle % 16 == 0;
        b.offchip_read_credit_grant(grant && b.offchip_read_credit_wanted);
        if (grant && b.offchip_read_credit_wanted) b_oc_grants <= b_oc_grants + 1;
        b.offchip_write_credit_grant(grant && b.offchip_write_credit_wanted);
    endrule
    rule feed_b (b_enabled && b_sent < group_count * 1024);
        UInt#(32) idx = b_sent % 512;
        Bool second_pass = (b_sent / 512) % 2 == 1;
        StopToken st = idx == 511 ? (second_pass ? 5 : 4)
            : (idx == 255 ? 3 : ((idx + 1) % 128 == 0 ? 1 : 0));
        Tile tile = second_pass ? scalar_to_tile(unpack(1)) : extend(pack(idx + 1));
        b_in[0].enq(pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile tile, st, 0), id: gid}));
        b_sent <= b_sent + 1;
    endrule
    rule finish_b (b_sent == group_count * 1024 && !b_end_sent);
        b_in[0].enq(pack(ChannelMessage {body: tagged Tag_EndToken, id: gid}));
        b_end_sent <= True;
    endrule
    rule token_b;
        ChannelMessage cm = unpack(b_out[0].first);
        if (cm.body matches tagged Tag_Data {.data, .st, .tst} &&& data matches tagged Tag_Ref .pointer)
            b_results <= b_results + 1;
        b_in[1].enq(b_out[0].first);
        b_out[0].deq;
    endrule
    rule check_b (release_outputs && cycle % 7 != 0);
        ChannelMessage cm = unpack(b_out[1].first);
        b_out[1].deq;
        if (cm.body matches tagged Tag_Data {.data, .st, .tst} &&& data matches tagged Tag_Tile .tile) begin
            UInt#(32) idx = b_received % 512;
            Tile expected = add_tile(extend(pack(idx + 1)), scalar_to_tile(unpack(1)));
            if (tile != expected || st != (idx == 511 ? 2 : ((idx + 1) % 128 == 0 ? 1 : 0)) || tst != 0) begin
                if (b_errors < 8) $display("MISMATCH b idx=%0d tile=%h expected=%h st=%0d tst=%0d", b_received, tile, expected, st, tst);
                b_errors <= b_errors + 1;
            end
            b_received <= b_received + 1;
        end else if (cm.body matches tagged Tag_EndToken) b_ends <= b_ends + 1;
    endrule
    // Respond to actual allocation requests using distinct leases already
    // granted by the destination PMU. Never grant a lease twice.
    rule allocate_a;
        let raw <- a.pmu_out_req_space[3].get;
        if (b_leases.notEmpty) begin
            a.pmu_in_rsp_space[3].put(pack(msgRspYes(1, 0, b_leases.first)));
            b_leases.deq;
        end else
            a.pmu_in_rsp_space[3].put(pack(msgRspNo(1, 0)));
    endrule
    mkConnection(a.pmu_out_dealloc[3], b.pmu_in_dealloc[2]);
    mkConnection(a.pmu_out_upd[3], b.pmu_in_upd[2]);
    mkConnection(a.pmu_out_req_data[3], b.pmu_in_req_data[2]);
    rule noc_a;
        let raw <- a.pmu_noc_out.get;
        PMUNocMsg m = unpack(raw);
        if (m.operation != NocData && m.operation != NocAccumAck) a_updates <= a_updates + 1;
        if (m.operation == NocAccumAck) a_acks <= a_acks + 1;
        b.pmu_noc_in.put(raw);
    endrule
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        if (d != 3) begin
            rule unused_req_a; let raw <- a.pmu_out_req_space[d].get; $fatal(1, "unexpected allocation direction"); endrule
            rule unused_dealloc_a; let raw <- a.pmu_out_dealloc[d].get; $fatal(1, "unexpected deallocation direction"); endrule
            rule unused_upd_a; let raw <- a.pmu_out_upd[d].get; $fatal(1, "unexpected update direction"); endrule
            rule unused_read_a; let raw <- a.pmu_out_req_data[d].get; $fatal(1, "unexpected read direction"); endrule
        end
        if (d != 0) begin
            rule unused_rsp_a; let raw <- a.pmu_out_rsp_space[d].get; $fatal(1, "unexpected lease response"); endrule
        end
    end
    // Respond to actual allocation requests using distinct leases already
    // granted by the destination PMU. Never grant a lease twice.
    rule allocate_b;
        let raw <- b.pmu_out_req_space[2].get;
        if (a_leases.notEmpty) begin
            b.pmu_in_rsp_space[2].put(pack(msgRspYes(0, 0, a_leases.first)));
            a_leases.deq;
        end else
            b.pmu_in_rsp_space[2].put(pack(msgRspNo(0, 0)));
    endrule
    mkConnection(b.pmu_out_dealloc[2], a.pmu_in_dealloc[3]);
    mkConnection(b.pmu_out_upd[2], a.pmu_in_upd[3]);
    mkConnection(b.pmu_out_req_data[2], a.pmu_in_req_data[3]);
    rule noc_b;
        let raw <- b.pmu_noc_out.get;
        PMUNocMsg m = unpack(raw);
        if (m.operation != NocData && m.operation != NocAccumAck) b_updates <= b_updates + 1;
        if (m.operation == NocAccumAck) b_acks <= b_acks + 1;
        a.pmu_noc_in.put(raw);
    endrule
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        if (d != 2) begin
            rule unused_req_b; let raw <- b.pmu_out_req_space[d].get; $fatal(1, "unexpected allocation direction"); endrule
            rule unused_dealloc_b; let raw <- b.pmu_out_dealloc[d].get; $fatal(1, "unexpected deallocation direction"); endrule
            rule unused_upd_b; let raw <- b.pmu_out_upd[d].get; $fatal(1, "unexpected update direction"); endrule
            rule unused_read_b; let raw <- b.pmu_out_req_data[d].get; $fatal(1, "unexpected read direction"); endrule
        end
        if (d != 0) begin
            rule unused_rsp_b; let raw <- b.pmu_out_rsp_space[d].get; $fatal(1, "unexpected lease response"); endrule
        end
    end
    rule timeout (cycle == 100000);
        $display("FAIL reciprocal timeout sent=%0d/%0d received=%0d/%0d updates=%0d/%0d acks=%0d/%0d", a_sent, b_sent, a_received, b_received, a_updates, b_updates, a_acks, b_acks);
        $finish(1);
    endrule
    mkAutoFSM(seq
        action
            group_count <= 1;
            let hold <- $test$plusargs("hold"); held_outputs <= hold; release_outputs <= !hold;
            let credits <- $test$plusargs("credits"); throttle <= credits;
        endaction
        await(a_reserved == fromInteger(valueOf(SETS)) && b_reserved == fromInteger(valueOf(SETS)));
        a.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {size_hint: 0,
            passthrough: False, rank: 2, data_input_idx: 0, token_input_idx: 1,
            token_output_idx: 0, data_output_idx: 1, storage_limit: 20,
            evict_priority: tagged Valid 4, accum_rank: tagged Valid 5,
            repeat_cfg: RepeatConfig {count: 0, rank: 0, promotes: False},
            parallel: tagged Valid ParallelConfig {n: 1, m: 2, rows_per_mgroup: 2,
                cols_per_chunk: 128, mode: Blocked_To_Linear}, accum_reduces_t_st_level: True, token_promotes_t_st_level: False});
        b.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {size_hint: 0,
            passthrough: False, rank: 2, data_input_idx: 0, token_input_idx: 1,
            token_output_idx: 0, data_output_idx: 1, storage_limit: 20,
            evict_priority: tagged Valid 4, accum_rank: tagged Valid 5,
            repeat_cfg: RepeatConfig {count: 0, rank: 0, promotes: False},
            parallel: tagged Valid ParallelConfig {n: 1, m: 2, rows_per_mgroup: 2,
                cols_per_chunk: 128, mode: Blocked_To_Linear}, accum_reduces_t_st_level: True, token_promotes_t_st_level: False});
        action a_enabled <= True; b_enabled <= True; endaction
        // Parallel mode buffers one matrix. Its reciprocal updates must finish
        // while both matrix consumers remain blocked.
        if (held_outputs) await(a_updates == 512 && b_updates == 512 && a_acks == 512 && b_acks == 512);
        else await(a_ends == 1 && b_ends == 1);
        delay(32);
        release_outputs <= True;
        await(a_received == group_count * 512 && b_received == group_count * 512 && a_ends == 1 && b_ends == 1);
        delay(64);
        action
            if (a_errors == 0 && b_errors == 0 && a_updates == b_acks && b_updates == a_acks
                && a_updates >= 512 && b_updates >= 512
                && a_updates == 512 && b_updates == 512
                && a_received == group_count * 512 && b_received == group_count * 512 && a_ends == 1 && b_ends == 1)
                $display("PASS tiles=%0d reciprocal hold=%0d cycles=%0d", group_count * 1024, held_outputs, cycle);
            else $display("FAIL reciprocal values/counts errors=%0d/%0d", a_errors, b_errors);
            $finish(0);
        endaction
    endseq);
endmodule
