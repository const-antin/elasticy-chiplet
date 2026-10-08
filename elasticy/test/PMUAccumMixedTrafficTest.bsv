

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

// Distributed blocked-to-linear retile regression: 32x128, with 16-row groups larger than
// one PMU's on-chip storage. Eight-column blocks stream full pages.
// Checks every payload, stop token, and final end.
// An ordinary parallel reader holds its output while a distinct requester
// updates a hosted page. Both ordinary replies and updates use the same NoC.
module mkPMUAccumMixedTrafficTest(Empty);
    Bool blocked_to_linear = True;
    Reg#(UInt#(32)) hold_after <- mkReg(8);
    Reg#(Bool) local_oc <- mkReg(False);
    Reg#(UInt#(32)) oc_read_grants <- mkReg(0);
    Reg#(Maybe#(VPStorageLoc)) atomic_page <- mkReg(tagged Invalid);
    Reg#(Bool) atomic_sent <- mkReg(False);
    Reg#(Bool) atomic_ack <- mkReg(False);
    Reg#(Bool) readback_sent <- mkReg(False);
    Reg#(Bool) readback_done <- mkReg(False);
    Reg#(UInt#(32)) hold_cycle <- mkReg(0);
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
    // A denied neighbor lease selects the normal local off-chip fallback.
    rule source_space_request;
        let req <- pmu_s.pmu_out_req_space[2].get;
        if (local_oc) pmu_s.pmu_in_rsp_space[2].put(pack(msgRspNo(0, 0)));
        else pmu_n.pmu_in_req_space[3].put(req);
    endrule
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

    rule third_party_ack;
        let raw <- pmu_s.pmu_out_accum_ack[3].get;
        PMUAccumCompletion c = unpack(raw);
        if (c.target_x != 2 || c.loc != fromMaybe(?, atomic_page)
                || !atomic_sent || atomic_ack)
            $fatal(1, "unexpected atomic ack");
        atomic_ack <= True;
    endrule

    // NoC routing between the two PMUs (target_x bit 0 selects destination)
    FIFOF#(PMUNocBits) noc_bus <- mkSizedFIFOF(16);
    Vector#(2, FIFOF#(PMUNocBits)) noc_dst <- replicateM(mkSizedFIFOF(8));
    mkConnection(toGet(noc_dst[0]), pmu_n.pmu_noc_in);
    mkConnection(toGet(noc_dst[1]), pmu_s.pmu_noc_in);
    rule noc_src_s; let b <- pmu_s.pmu_noc_out.get; noc_bus.enq(b); endrule
    rule noc_src_n; let b <- pmu_n.pmu_noc_out.get; noc_bus.enq(b); endrule
    Reg#(UInt#(32)) remote_tiles <- mkReg(0);
    rule noc_deliver (noc_bus.notEmpty);
        PMUNocMsg msg = unpack(noc_bus.first);
        Bit#(1) idx = pack(msg.hdr.target_x)[0];
        if (msg.hdr.target_x == 2) begin
            if (msg.body.loc != fromMaybe(?, atomic_page) || msg.hdr.origin_x != 1)
                $fatal(1, "incorrect atomic response location");
            if (!readback_sent || readback_done || !msg.is_load || msg.body.data.t != 2
                || msg.body.data.st != 2 || msg.body.data.t_st != 0 || isValid(msg.body.next))
                $fatal(1, "incorrect atomic readback");
            readback_done <= True;
            noc_bus.deq;
        end else if (noc_dst[idx].notFull) begin
            noc_bus.deq;
            noc_dst[idx].enq(noc_bus.first);
            if (msg.hdr.target_x == 1 && msg.hdr.origin_x == 0 && msg.is_load)
                remote_tiles <= remote_tiles + 1;
        end
    endrule

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cycle_ctr <= cycle_ctr + 1; endrule

    // Unit-level protocol check; performance is measured by membench separately.
    (* no_implicit_conditions, fire_when_enabled *)
    rule grant_credits;
        pmu_s.offchip_read_credit_grant(True);
        if (pmu_s.offchip_read_credit_wanted) oc_read_grants <= oc_read_grants + 1;
        pmu_s.offchip_write_credit_grant(True);
        pmu_n.offchip_read_credit_grant(True);
        pmu_n.offchip_write_credit_grant(True);
    endrule

    GlobalPortID gid = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };


    ReconfigurableMemoryUnitConfig source_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False, rank: blocked_to_linear ? 2 : 1, data_input_idx: 0, token_input_idx: 1,
        token_output_idx: 0, data_output_idx: 1, storage_limit: 100,
        evict_priority: tagged Invalid, accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False },
        parallel: tagged Valid ParallelConfig {
            n: 16, m: 2, rows_per_mgroup: 16, cols_per_chunk: 8,
            mode: blocked_to_linear ? Blocked_To_Linear : Linear_To_Blocked },
        accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };
    ReconfigurableMemoryUnitConfig neighbor_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False, rank: 1, data_input_idx: 0, token_input_idx: 1,
        token_output_idx: 0, data_output_idx: 1, storage_limit: 20,
        evict_priority: tagged Invalid, accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(Bool) saw_end <- mkReg(False);

    rule drain_data (hold_cycle == 0 || readback_done);
        ChannelMessage cm = unpack(out_s[1].first);
        out_s[1].deq;
        if (cm.body matches tagged Tag_Data {.inner, .st, .*}
            &&& inner matches tagged Tag_Tile .t) begin
            UInt#(32) mg = received / 2048;
            UInt#(32) block_col = (received / 128) % 16;
            UInt#(32) row = (received / 8) % 16;
            UInt#(32) col = received % 8;
            UInt#(32) expected = blocked_to_linear ? received
                : (mg * 16 + row) * 128 + block_col * 8 + col;
            StopToken expected_st = blocked_to_linear
                ? (received == 4095 ? 2 : received % 128 == 127 ? 1 : 0)
                : (col != 7 ? 0 : row != 15 ? 1 : block_col != 71 ? 2 : mg != 1 ? 3 : 4);
            if (received >= 4096 || t != extend(pack(expected)) || st != expected_st) begin
                $display("FAIL neighbor retile output %0d: got=%h st=%0d expected=%0d st=%0d",
                    received, t, st, expected, expected_st);
                $finish(1);
            end
            received <= received + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            if (saw_end || received != 4096) begin
                $display("FAIL neighbor retile premature/duplicate end at %0d", received);
                $finish(1);
            end
            saw_end <= True;
        end else begin
            $display("FAIL neighbor retile unexpected output");
            $finish(1);
        end
    endrule
    // Model the benchmark's external reference self-loop.
    rule loop_token;
        in_s[1].enq(out_s[0].first);
        out_s[0].deq;
    endrule
    rule drain_neighbor_data; out_n[1].deq; endrule
    rule drain_neighbor_token; out_n[0].deq; endrule
    rule drain_nb_s; nb_out_s.deq; endrule
    rule drain_nb_n; nb_out_n.deq; endrule
    rule timeout (cycle_ctr == 200000);
        $display("FAIL neighbor retile timeout: sent=%0d received=%0d remote=%0d",
            sent, received, remote_tiles);
        $display("atomic sent=%0d ack=%0d readback=%0d held_since=%0d", atomic_sent, atomic_ack, readback_done, hold_cycle);
        $finish(1);
    endrule

    // Let an actual remote read trigger the hold. Waiting before injection
    // allows all preexisting ordinary replies to reach the blocked consumer.
    rule arm_hold ((local_oc ? received >= 66 : remote_tiles >= hold_after) && hold_cycle == 0);
        hold_cycle <= cycle_ctr;
    endrule
    rule inject_atomic (hold_cycle != 0 && cycle_ctr >= hold_cycle + 512 && !atomic_sent);
        PMUNocMsg req = msgStore(2, 0, fromMaybe(?, atomic_page),
            PMUTaggedTile {t: 1, st: 0, t_st: 0, et: 0}, tagged Invalid, 1, 0, False, 0);
        req.operation = NocAccumUpdate;
        $display("ATOMIC_INJECT cycle=%0d received=%0d remote=%0d local_oc=%0d", cycle_ctr, received, remote_tiles, local_oc);
        noc_bus.enq(pack(req));
        atomic_sent <= True;
    endrule
    rule verify_commit (atomic_ack && !readback_sent);
        pmu_s.pmu_in_req_data[0].put(pack(msgReqLoad(2, 0, fromMaybe(?, atomic_page), 1, 0)));
        readback_sent <= True;
    endrule
    rule collect_atomic_lease;
        let raw <- pmu_s.pmu_out_rsp_space[0].get;
        PMURspSpaceMsg rsp = unpack(raw);
        if (rsp.body matches tagged Valid .space)
            atomic_page <= tagged Valid vpRefToLoc(space.loc, 0);
        else $fatal(1, "atomic fixture lease denied");
    endrule
    mkAutoFSM(seq
        action
            let use_oc <- $test$plusargs("local_oc"); local_oc <= use_oc;
            UInt#(32) threshold = 8;
            for (Integer h = 1; h <= 16; h = h + 1) begin
                let use_hold <- $test$plusargs("hold" + integerToString(h));
                if (use_hold) threshold = fromInteger(h);
            end
            hold_after <= threshold;
        endaction
        delay(2000);
        pmu_s.pmu_in_req_space[0].put(pack(msgReqSpace(2, 0)));
        await(isValid(atomic_page));
        action
            PMUNocMsg init = msgStore(2, 0, fromMaybe(?, atomic_page),
                PMUTaggedTile {t: 1, st: 2, t_st: 0, et: 0}, tagged Invalid, 1, 0, True, 0);
            noc_bus.enq(pack(init));
        endaction
        delay(32);
        action id_n <= tagged Valid gid; pmu_n.set_new_config(tagged Valid neighbor_cfg); endaction
        action id_s <= tagged Valid gid; pmu_s.set_new_config(tagged Valid source_cfg); endaction
        while (sent < 4096) action
            UInt#(32) mg = sent / 2048;
            UInt#(32) block_col = (sent / 128) % 16;
            UInt#(32) row = (sent / 8) % 16;
            UInt#(32) col = sent % 8;
            UInt#(32) value = (mg * 16 + row) * 128 + block_col * 8 + col;
            StopToken st = col != 7 ? 0 : row != 15 ? 1
                : block_col != 71 ? 2 : mg != 1 ? 3 : 4;
            if (!blocked_to_linear) begin
                value = sent;
                st = sent == 4095 ? 2 : sent % 128 == 127 ? 1 : 0;
            end
            Tile t = extend(pack(value));
            in_s[0].enq(pack(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile t, st, 0), id: gid }));
            sent <= sent + 1;
        endaction
        in_s[0].enq(pack(ChannelMessage { body: tagged Tag_EndToken, id: gid }));
        await(saw_end);
        repeat (100) noAction;
        action
            if ((local_oc ? oc_read_grants == 0 : remote_tiles == 0) || !atomic_ack || !readback_done) begin
                $display("FAIL neighbor retile did not exercise remote reads");
                $finish(1);
            end
            $display("PASS tiles=4096 mixed parallel-read/atomic traffic, one end, remote=%0d local_oc=%0d cycles=%0d", remote_tiles, local_oc, cycle_ctr);
            $finish(0);
        endaction
    endseq);
endmodule


