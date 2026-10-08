package PMUPassthroughNeighborBoundaryTest;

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

// Hold the output to force neighbor storage. Logical stops every four tiles
// occur inside eight-frame pages and must not close a passthrough page.
// Check every payload, stop token, and final end after releasing backpressure.
(* synthesize *)
module mkPMUPassthroughNeighborBoundaryTest(Empty);
    // ---- Spiller PMU (1,0): repeat feeder ----
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits)) in_s  <- replicateM(mkUGSizedFIFOF(8192));
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_s <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_out_s <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) id_s <- mkReg(tagged Invalid);

    // ---- Neighbor PMU (0,0): default, just absorbs spill ----
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits)) in_n  <- replicateM(mkUGSizedFIFOF(8192));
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
    Reg#(UInt#(32)) closes <- mkReg(0);
    Reg#(UInt#(32)) peer_read_grants <- mkReg(0);
    Reg#(UInt#(32)) peer_write_grants <- mkReg(0);
    rule noc_src_s;
        let b <- pmu_s.pmu_noc_out.get;
        PMUNocMsg m = unpack(b);
        if (m.operation == NocData && !m.is_load && m.body.eos)
            $fatal(1, "FAIL passthrough logical stop emitted remote EOS vp=%0d idx=%0d st=%0d", m.body.loc.vp, m.body.loc.idx, m.body.data.st);
        if (m.operation == NocClose) begin
            closes <= closes + 1;
            $display("REMOTE_CLOSE vp=%0d idx=%0d", m.body.loc.vp, m.body.loc.idx);
        end
        noc_bus.enq(b);
    endrule
    rule noc_src_n; let b <- pmu_n.pmu_noc_out.get; noc_bus.enq(b); endrule
    Reg#(UInt#(32)) remote_tiles <- mkReg(0);
    rule noc_deliver (noc_bus.notEmpty);
        PMUNocMsg msg = unpack(noc_bus.first);
        Bit#(1) idx = pack(msg.hdr.target_x)[0];
        if (noc_dst[idx].notFull) begin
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
        pmu_s.offchip_write_credit_grant(True);
        pmu_n.offchip_read_credit_grant(True);
        pmu_n.offchip_write_credit_grant(True);
        if (pmu_n.offchip_read_credit_wanted) peer_read_grants <= peer_read_grants + 1;
        if (pmu_n.offchip_write_credit_wanted) peer_write_grants <= peer_write_grants + 1;
    endrule

    GlobalPortID gid = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };


    ReconfigurableMemoryUnitConfig source_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: True, rank: 1, data_input_idx: 0, token_input_idx: 1,
        token_output_idx: 0, data_output_idx: 1, storage_limit: 8192,
        evict_priority: tagged Invalid, accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False },
        parallel: tagged Invalid,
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
    Reg#(UInt#(32)) count <- mkReg(4096);
    Reg#(Bool) early_drain <- mkReg(False);
    Reg#(Bool) evict_tail <- mkReg(False);
    Reg#(Bool) allow_drain <- mkReg(False);
    Reg#(UInt#(32)) peer_sent <- mkReg(0);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(Bool) saw_end <- mkReg(False);

    rule drain_data ((!evict_tail && (cycle_ctr > 12000 || (early_drain && cycle_ctr > 6000))) || allow_drain);
        ChannelMessage cm = unpack(out_s[1].first);
        out_s[1].deq;
        if (cm.body matches tagged Tag_Data {.inner, .st, .*}
            &&& inner matches tagged Tag_Tile .t) begin
            UInt#(32) expected = received;
            StopToken expected_st = received + 1 == count ? 2 : received % 4 == 3 ? 1 : 0;
            if (received >= count || t != extend(pack(expected)) || st != expected_st) begin
                $display("FAIL passthrough neighbor boundary output %0d: got=%h st=%0d expected=%0d st=%0d",
                    received, t, st, expected, expected_st);
                $finish(1);
            end
            received <= received + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            if (saw_end || received != count) begin
                $display("FAIL passthrough neighbor boundary premature/duplicate end at %0d", received);
                $finish(1);
            end
            saw_end <= True;
        end else begin
            $display("FAIL passthrough neighbor boundary unexpected output");
            $finish(1);
        end
    endrule
    // Model the benchmark's external reference self-loop.
    rule unexpected_token;
        out_s[0].deq;
        $fatal(1, "FAIL passthrough emitted a reference");
    endrule
    rule drain_neighbor_data; out_n[1].deq; endrule
    rule drain_neighbor_token; out_n[0].deq; endrule
    rule drain_nb_s; nb_out_s.deq; endrule
    rule drain_nb_n; nb_out_n.deq; endrule
    rule timeout (cycle_ctr == 200000);
        $display("FAIL passthrough neighbor boundary timeout: sent=%0d received=%0d remote=%0d",
            sent, received, remote_tiles);
        $finish(1);
    endrule

    mkAutoFSM(seq
        action
            let partial <- $test$plusargs("partial");
            let full <- $test$plusargs("full");
            let outstanding <- $test$plusargs("outstanding");
            let evict <- $test$plusargs("evict_tail");
            count <= evict ? 1105 : partial ? 1100 : full ? 1105 : 4096;
            evict_tail <= evict;
            early_drain <= outstanding;
        endaction
        action id_n <= tagged Valid gid; pmu_n.set_new_config(tagged Valid neighbor_cfg); endaction
        action id_s <= tagged Valid gid; pmu_s.set_new_config(tagged Valid source_cfg); endaction
        while (sent < count) action
            UInt#(32) value = sent;
            StopToken st = sent + 1 == count ? 2 : sent % 4 == 3 ? 1 : 0;
            Tile t = extend(pack(value));
            in_s[0].enq(pack(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile t, st, 0), id: gid }));
            sent <= sent + 1;
        endaction
        if (evict_tail) seq
            delay(2000);
            action
                pmu_n.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
                    passthrough: False, rank: maxBound,
                    data_input_idx: 0, token_input_idx: 1, token_output_idx: 0, data_output_idx: 1,
                    storage_limit: 65535, evict_priority: tagged Valid 0, accum_rank: tagged Invalid,
                    repeat_cfg: RepeatConfig { count: 0, rank: 0, promotes: False },
                    parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False });
            endaction
            // Rank-zero local pages cannot displace each other; pressure
            // migrates the ten completed hosted pages before closing the tail.
            while (peer_sent < 1024) action
                in_n[0].enq(pack(ChannelMessage { body: tagged Tag_Data tuple3(
                    tagged Tag_Tile extend(pack(peer_sent)), 0, 0), id: gid }));
                peer_sent <= peer_sent + 1;
            endaction
            delay(2000);
            action
                if (peer_write_grants < 80) $fatal(1, "FAIL remote tail migration not exercised writes=%0d", peer_write_grants);
                allow_drain <= True;
            endaction
        endseq
        // Let a read reach the remote pending tail before End in this variant.
        if (early_drain) seq
            delay(8000);
            action
                if (received + 1 != count || remote_tiles == 0)
                    $fatal(1, "FAIL read did not park on the remote final tile before End: received=%0d total=%0d", received, count);
            endaction
        endseq
        in_s[0].enq(pack(ChannelMessage { body: tagged Tag_EndToken, id: gid }));
        await(saw_end);
        repeat (100) noAction;
        action
            if (remote_tiles == 0) begin
                $display("FAIL passthrough neighbor boundary did not exercise remote reads");
                $finish(1);
            end
            if ((count != 4096 && closes != 1) || closes > 1)
                $fatal(1, "FAIL expected exactly one close for remote tail, got %0d", closes);
            if (evict_tail && peer_read_grants == 0)
                $fatal(1, "FAIL no off-chip remote reads after tail migration");
            $display("PASS passthrough neighbor boundary: %0d payloads and stop tokens, one end, remote=%0d closes=%0d cycles=%0d", count, remote_tiles, closes, cycle_ctr);
            $finish(0);
        endaction
    endseq);
endmodule

endpackage
