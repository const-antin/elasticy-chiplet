import Vector::*; import List::*; import FIFOF::*; import SpecialFIFOs::*;
import Types::*; import Parameters::*; import Configs::*; import Operation::*;
import Reconfigurable_Any::*; import ReconfigurableMemoryUnit::*;
import ReconfigurableMetaUnit::*; import ReconfigurableScalarUnit::*;
import InterconnectTypes::*;

function Vector#(n, t) vecFromListPad(List#(t) xs, t pad) provisos (Bits#(t, _));
    function Vector#(n, t) fill(Integer i, List#(t) lst, Vector#(n, t) acc);
        Vector#(n, t) out;
        if (i >= valueOf(n)) out = acc;
        else case (lst) matches
            tagged Nil: out = acc;
            default: begin
                Vector#(n, t) tmp = acc;
                tmp[i] = List::head(lst);
                out = fill(i + 1, List::tail(lst), tmp);
            end
        endcase
        return out;
    endfunction
    return fill(0, xs, replicate(pad));
endfunction

// Head-to-head Bluespec hardware benchmark on the real 15-stage 4-lane PMU_SCAN pipeline:
//   mode 0: Baseline m-loop  (Select + Broadcast + MAX + Broadcast + TakeLast, uses t_st)
//   mode 1: Reduce   m-loop  (Select(emit_final=True) + Broadcast + MAX + Broadcast, t_st=0, no TakeLast)
//   mode 2: Baseline l/O-loop (Select + MUL + ADD + Broadcast + TakeLast, uses t_st)
//   mode 3: Reduce   l/O-loop (Select(emit_final=True) + MUL + ADD, t_st=0, no Broadcast, no TakeLast)
// Context sweep: C in {1, 2, 8, 16, 32, 64}, 256 invocations x 8 steps = 2048 updates per run.

ReconfigurablePMU_3META_COMPUTE_Config cfg_base_m = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: tagged Invalid, token_input_idx: tagged Invalid, data_output_idx: 0, storage_limit: 32'h80000400, size_hint: 256, evict_priority: tagged Valid 1, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Valid (tagged Tag_Select SelectConfig { autonomous: True, invocation_count: 256, trip_count: 8, trigger_input_idx: 0, ctr_max_input_idx: 0, feedback_input_idx: 0, output_idx: 0, init_data: unpack(truncate(16'h0000)), init_st: 0, init_t_st: 0, num_contexts: 1, index_output_idx: tagged Invalid, emit_final: False, ragged_tile_fold: 0 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MAX_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: True }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    scan: tagged Valid ScanPMUConfig { cu2: tagged Invalid, mu4: tagged Valid (tagged Tag_TakeLast TakeLastConfig { input_idx: 0, output_idx: 0, rank: 1 }), cu3: tagged Invalid, mu5: tagged Invalid, cu4: tagged Invalid, mu6: tagged Invalid, cu5: tagged Invalid, cu6: tagged Invalid, mu7: tagged Invalid, mu8: tagged Invalid },
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: replicate(tagged Invalid), ready: True, placement: tagged Valid Location{ x: 0, y: 0 }, order_index: 0
};

ReconfigurablePMU_3META_COMPUTE_Config cfg_reduce_m = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: tagged Invalid, token_input_idx: tagged Invalid, data_output_idx: 0, storage_limit: 32'h80000400, size_hint: 256, evict_priority: tagged Valid 1, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Valid (tagged Tag_Select SelectConfig { autonomous: True, invocation_count: 256, trip_count: 8, trigger_input_idx: 0, ctr_max_input_idx: 0, feedback_input_idx: 0, output_idx: 0, init_data: unpack(truncate(16'h0000)), init_st: 0, init_t_st: 0, num_contexts: 1, index_output_idx: tagged Valid 2, emit_final: True, ragged_tile_fold: 0 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 3, Nil)), tagged Invalid) }),
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MAX_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: True, skip_stop_token_check: True }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    scan: tagged Valid ScanPMUConfig { cu2: tagged Invalid, mu4: tagged Invalid, cu3: tagged Invalid, mu5: tagged Invalid, cu4: tagged Invalid, mu6: tagged Invalid, cu5: tagged Invalid, cu6: tagged Invalid, mu7: tagged Invalid, mu8: tagged Invalid },
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: replicate(tagged Invalid), ready: True, placement: tagged Valid Location{ x: 0, y: 0 }, order_index: 0
};

ReconfigurablePMU_3META_COMPUTE_Config cfg_base_lo = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: tagged Invalid, token_input_idx: tagged Invalid, data_output_idx: 0, storage_limit: 32'h80000400, size_hint: 256, evict_priority: tagged Valid 1, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Valid (tagged Tag_Select SelectConfig { autonomous: True, invocation_count: 256, trip_count: 8, trigger_input_idx: 0, ctr_max_input_idx: 0, feedback_input_idx: 0, output_idx: 0, init_data: unpack(truncate(16'h0000)), init_st: 0, init_t_st: 0, num_contexts: 1, index_output_idx: tagged Invalid, emit_final: False, ragged_tile_fold: 0 }),
    mu2: tagged Invalid,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: True }),
    mu3: tagged Invalid,
    scan: tagged Valid ScanPMUConfig { cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: True }), mu4: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Nil)), tagged Invalid) }), cu3: tagged Invalid, mu5: tagged Valid (tagged Tag_TakeLast TakeLastConfig { input_idx: 0, output_idx: 0, rank: 1 }), cu4: tagged Invalid, mu6: tagged Invalid, cu5: tagged Invalid, cu6: tagged Invalid, mu7: tagged Invalid, mu8: tagged Invalid },
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: replicate(tagged Invalid), ready: True, placement: tagged Valid Location{ x: 0, y: 0 }, order_index: 0
};

ReconfigurablePMU_3META_COMPUTE_Config cfg_reduce_lo = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: tagged Invalid, token_input_idx: tagged Invalid, data_output_idx: 0, storage_limit: 32'h80000400, size_hint: 256, evict_priority: tagged Valid 1, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Valid (tagged Tag_Select SelectConfig { autonomous: True, invocation_count: 256, trip_count: 8, trigger_input_idx: 0, ctr_max_input_idx: 0, feedback_input_idx: 0, output_idx: 0, init_data: unpack(truncate(16'h0000)), init_st: 0, init_t_st: 0, num_contexts: 1, index_output_idx: tagged Valid 3, emit_final: True, ragged_tile_fold: 0 }),
    mu2: tagged Invalid,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: True, skip_stop_token_check: True }),
    mu3: tagged Invalid,
    scan: tagged Valid ScanPMUConfig { cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: True, skip_stop_token_check: True }), mu4: tagged Invalid, cu3: tagged Invalid, mu5: tagged Invalid, cu4: tagged Invalid, mu6: tagged Invalid, cu5: tagged Invalid, cu6: tagged Invalid, mu7: tagged Invalid, mu8: tagged Invalid },
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: replicate(tagged Invalid), ready: True, placement: tagged Valid Location{ x: 0, y: 0 }, order_index: 0
};

(* synthesize *)
module mkReducePMUPipelineBench(Empty);
    Vector#(16, Vector#(4, FIFOF#(ChannelMessageBits))) f <- replicateM(replicateM(mkPipelineFIFOF));
    FIFOF#(ChannelMessageBits) feedback_link <- mkSizedFIFOF(2);
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);
    let pmu <- mkMemoryUnit(f[0], f[1], id, 0, 0, 0, replicate(False));
    let m1 <- mkReconfigurableMetaUnit(f[1], f[2], id, 1);
    let m2 <- mkReconfigurableMetaUnit(f[2], f[3], id, 2);
    let m3 <- mkReconfigurableMetaUnit(f[4], f[5], id, 4);
    let m4 <- mkReconfigurableMetaUnit(f[6], f[7], id, 6);
    let m5 <- mkReconfigurableMetaUnit(f[8], f[9], id, 8);
    let m6 <- mkReconfigurableMetaUnit(f[10], f[11], id, 10);
    let m7 <- mkReconfigurableMetaUnit(f[13], f[14], id, 13);
    let m8 <- mkReconfigurableMetaUnit(f[14], f[15], id, 14);
    let c1 <- mkReconfigurableComputeUnit(f[3], f[4], id, 3);
    let c2 <- mkReconfigurableComputeUnit(f[5], f[6], id, 5);
    let c3 <- mkReconfigurableComputeUnit(f[7], f[8], id, 7);
    let c4 <- mkReconfigurableComputeUnit(f[9], f[10], id, 9);
    let c5 <- mkReconfigurableComputeUnit(f[11], f[12], id, 11);
    let c6 <- mkReconfigurableComputeUnit(f[12], f[13], id, 12);

    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) start_cycle <- mkReg(0);
    Reg#(UInt#(32)) win_start <- mkReg(0);
    Reg#(UInt#(32)) win_end <- mkReg(0);
    Reg#(UInt#(5)) scenario <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    Vector#(2, Reg#(UInt#(32))) sent <- replicateM(mkReg(0));
    Vector#(4, Reg#(UInt#(32))) received <- replicateM(mkReg(0));
    Vector#(4, Reg#(Bool)) ended <- replicateM(mkReg(False));

    UInt#(5) mode = scenario / 6;
    UInt#(5) sample = scenario % 6;
    UInt#(32) contexts = case (sample) 0: 1; 1: 2; 2: 8; 3: 16; 4: 32; default: 64; endcase;
    StreamID sid = StreamID { id: 17, compute_type: ComputeType_PMU };

    // Feedback output lane: 1 for baseline m & l/O, 0 for reduce m & l/O.
    UInt#(2) fb_lane = (mode == 0 || mode == 2) ? 1 : 0;
    // Final output lane: 0 for baseline m & l/O, 2 for reduce m, 3 for reduce l/O.
    UInt#(2) fin_lane = case (mode) 0: 0; 1: 2; 2: 0; default: 3; endcase;

    rule tick; cycle <= cycle + 1; endrule
    rule timeout(cycle > 2000000); $display("FAIL timeout scenario=%0d mode=%0d C=%0d", scenario, mode, contexts); $finish(1); endrule
    rule no_spill;
        pmu.offchip_read_credit_grant(False); pmu.offchip_write_credit_grant(False);
        if (pmu.offchip_read_credit_wanted || pmu.offchip_write_credit_wanted) begin $display("FAIL spill"); $finish(1); end
    endrule

    rule configure(!configured);
        let cfg = case (mode) 0: cfg_base_m; 1: cfg_reduce_m; 2: cfg_base_lo; default: cfg_reduce_lo; endcase;
        let sc = fromMaybe(?, cfg.scan);
        let sel = case (cfg.mu1) matches tagged Valid (tagged Tag_Select .v): return v; default: return ?; endcase;
        sel.num_contexts = truncate(contexts);
        cfg.mu1 = tagged Valid tagged Tag_Select sel;
        let mem = case (cfg.pmu1) matches tagged Valid (tagged Tag_Bufferize .v): return v; default: return ?; endcase;
        pmu.set_new_config(tagged Valid tagged Tag_Bufferize mem);
        id <= tagged Valid GlobalPortID { sid: sid, pid: 0 };
        m1.set_new_config(cfg.mu1, sid); m2.set_new_config(cfg.mu2, sid);
        m3.set_new_config(cfg.mu3, sid); m4.set_new_config(sc.mu4, sid);
        m5.set_new_config(sc.mu5, sid); m6.set_new_config(sc.mu6, sid);
        m7.set_new_config(sc.mu7, sid); m8.set_new_config(sc.mu8, sid);
        c1.set_new_config(cfg.cu1); c2.set_new_config(sc.cu2);
        c3.set_new_config(sc.cu3); c4.set_new_config(sc.cu4);
        c5.set_new_config(sc.cu5); c6.set_new_config(sc.cu6);
        start_cycle <= cycle;
        win_start <= 0; win_end <= 0;
        configured <= True;
    endrule

    // Feed input 0 (lane 1) for all modes
    rule feed_0(configured && !pmu.configuration_pending && sent[0] <= 2048);
        ChannelMessage m = ChannelMessage { id: GlobalPortID { sid: sid, pid: 0 }, body: sent[0] == 2048 ? tagged Tag_EndToken : tagged Tag_Data tuple3(tagged Tag_Tile 0, 0, 0) };
        f[0][1].enq(pack(m)); sent[0] <= sent[0] + 1;
    endrule
    // Feed input 1 (lane 2) for l/O modes (2, 3)
    rule feed_1(configured && (mode == 2 || mode == 3) && !pmu.configuration_pending && sent[1] <= 2048);
        ChannelMessage m = ChannelMessage { id: GlobalPortID { sid: sid, pid: 0 }, body: sent[1] == 2048 ? tagged Tag_EndToken : tagged Tag_Data tuple3(tagged Tag_Tile 0, 0, 0) };
        f[0][2].enq(pack(m)); sent[1] <= sent[1] + 1;
    endrule

    // Feedback loop return
    rule feedback_fwd(configured && f[15][fb_lane].notEmpty);
        let bits = f[15][fb_lane].first; f[15][fb_lane].deq; feedback_link.enq(bits);
        ChannelMessage m = unpack(bits);
        if (m.body matches tagged Tag_EndToken) ended[fb_lane] <= True;
        else begin
            if (received[fb_lane] == 256) win_start <= cycle;
            if (received[fb_lane] == 1792) win_end <= cycle;
            received[fb_lane] <= received[fb_lane] + 1;
        end
    endrule
    rule feedback_ret(configured);
        f[0][0].enq(feedback_link.first); feedback_link.deq;
    endrule

    // Drain final lane (256 finals)
    rule drain_fin(configured && f[15][fin_lane].notEmpty);
        ChannelMessage m = unpack(f[15][fin_lane].first); f[15][fin_lane].deq;
        if (m.body matches tagged Tag_EndToken) begin
            if (received[fin_lane] != 256) begin $display("FAIL finals mode=%0d C=%0d got=%0d", mode, contexts, received[fin_lane]); $finish(1); end
            ended[fin_lane] <= True;
        end else begin
            if ((mode == 1 || mode == 3) &&& m.body matches tagged Tag_Data {.d, .st, .tst} &&& tst != 0) begin
                $display("FAIL reduce emitted non-zero t_st=%0d", tst); $finish(1);
            end
            received[fin_lane] <= received[fin_lane] + 1;
        end
    endrule

    // Drain auxiliary m-loop lanes
    rule drain_m_aux2(configured && mode == 0 && f[15][2].notEmpty);
        ChannelMessage m = unpack(f[15][2].first); f[15][2].deq;
        if (m.body matches tagged Tag_EndToken) ended[2] <= True; else received[2] <= received[2] + 1;
    endrule
    rule drain_m_aux3(configured && (mode == 0 || mode == 1) && f[15][3].notEmpty);
        ChannelMessage m = unpack(f[15][3].first); f[15][3].deq;
        if (m.body matches tagged Tag_EndToken) ended[3] <= True; else received[3] <= received[3] + 1;
    endrule
    rule drain_rm_aux1(configured && mode == 1 && f[15][1].notEmpty);
        ChannelMessage m = unpack(f[15][1].first); f[15][1].deq;
        if (m.body matches tagged Tag_EndToken) ended[1] <= True; else received[1] <= received[1] + 1;
    endrule

    function Bool drained();
        Bool empty = !feedback_link.notEmpty;
        for (Integer st = 0; st < 16; st = st + 1)
            for (Integer p = 0; p < 4; p = p + 1)
                empty = empty && !f[st][p].notEmpty;
        return empty;
    endfunction

    rule finish(configured && drained() && pmu.all_outputs_end_token_dequeued
        && m1.all_outputs_end_token_dequeued && m2.all_outputs_end_token_dequeued
        && m3.all_outputs_end_token_dequeued && m4.all_outputs_end_token_dequeued
        && m5.all_outputs_end_token_dequeued && m6.all_outputs_end_token_dequeued
        && m7.all_outputs_end_token_dequeued && m8.all_outputs_end_token_dequeued
        && c1.all_outputs_end_token_dequeued && c2.all_outputs_end_token_dequeued
        && c3.all_outputs_end_token_dequeued && c4.all_outputs_end_token_dequeued
        && c5.all_outputs_end_token_dequeued && c6.all_outputs_end_token_dequeued);
        UInt#(32) elapsed = cycle - start_cycle;
        UInt#(32) win_cyc = win_end - win_start;
        String name = case (mode) 0: "BASE_M"; 1: "REDUCE_M"; 2: "BASE_LO"; default: "REDUCE_LO"; endcase;
        $display("BENCH %s C=%0d total_cycles=%0d win_1536_cycles=%0d finals=%0d updates=%0d",
                 name, contexts, elapsed, win_cyc, received[fin_lane], received[fb_lane]);
        if (scenario == 23) begin
            $display("PASS reduce PMU_SCAN Bluesim benchmark");
            $finish(0);
        end else begin
            scenario <= scenario + 1; configured <= False;
            for (Integer p = 0; p < 2; p = p + 1) sent[p] <= 0;
            for (Integer p = 0; p < 4; p = p + 1) begin received[p] <= 0; ended[p] <= False; end
        end
    endrule
endmodule
