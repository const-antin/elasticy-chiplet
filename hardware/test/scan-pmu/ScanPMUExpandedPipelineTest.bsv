import Vector::*; import List::*; import FIFOF::*; import SpecialFIFOs::*;
import Types::*; import Parameters::*; import Configs::*; import Operation::*;
import Reconfigurable_Any::*; import ReconfigurableMemoryUnit::*;
import ReconfigurableMetaUnit::*; import ReconfigurableScalarUnit::*;
import InterconnectTypes::*;
function Vector#(n, t) vecFromListPad(List#(t) xs, t pad)
  provisos (Bits#(t, _));

  function Vector#(n, t) fill(Integer i, List#(t) lst, Vector#(n, t) acc);
    Vector#(n, t) out;
    if (i >= valueOf(n)) begin
      out = acc;
    end else begin
      case (lst) matches
        tagged Nil: begin
          out = acc;
        end
        default: begin
          let h    = List::head(lst);
          let rest = List::tail(lst);
          Vector#(n, t) tmp = acc;
          tmp[i] = h;
          out = fill(i + 1, rest, tmp);
        end
      endcase
    end
    return out;
  endfunction

  return fill(0, xs, replicate(pad));
endfunction


ReconfigurablePMU_3META_COMPUTE_Config fixture_0 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: tagged Invalid /* internal PMU token loop; no physical port */, token_input_idx: tagged Invalid /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 8, evict_priority: tagged Valid 1, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Valid (tagged Tag_Select SelectConfig {
 autonomous: True, invocation_count: 8, trip_count: 3,
 trigger_input_idx: 0, ctr_max_input_idx: 0, feedback_input_idx: 0, output_idx: 0, init_data: unpack(truncate(16'h0000)), init_st: 0, init_t_st: 0, num_contexts: 2, index_output_idx: tagged Invalid, emit_final: False, ragged_tile_fold: 0 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: MAX_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 1, output_idx: 1 }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 1 }),
scan: tagged Valid ScanPMUConfig {     cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 1, output_idx: 1 }),
    mu4: tagged Invalid /* no meta node in group */,
    cu3: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MAX_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: True }),
    mu5: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    cu4: tagged Invalid /* no compute node in group */,
    mu6: tagged Valid (tagged Tag_TakeLast TakeLastConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    cu5: tagged Invalid /* no compute node in group */,
    cu6: tagged Invalid /* no compute node in group */,
    mu7: tagged Invalid /* no meta node in group */,
    mu8: tagged Invalid /* no meta node in group */ },
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(0) },
    order_index: 0
 };

ReconfigurablePMU_3META_COMPUTE_Config fixture_1 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: tagged Invalid /* internal PMU token loop; no physical port */, token_input_idx: tagged Invalid /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 8, evict_priority: tagged Valid 1, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Valid (tagged Tag_Select SelectConfig {
 autonomous: True, invocation_count: 8, trip_count: 3,
 trigger_input_idx: 0, ctr_max_input_idx: 0, feedback_input_idx: 0, output_idx: 0, init_data: unpack(truncate(16'h0000)), init_st: 0, init_t_st: 0, num_contexts: 2, index_output_idx: tagged Invalid, emit_final: False, ragged_tile_fold: 0 }),
    mu2: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: True }),
    mu3: tagged Invalid /* no meta node in group */,
scan: tagged Valid ScanPMUConfig {     cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: SUB_BF16, input_idx: vecFromListPad(Cons(2, Cons(3, Nil)), 0), output_idx: 1, tokens_from_input_1: False, skip_stop_token_check: False }),
    mu4: tagged Invalid /* no meta node in group */,
    cu3: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 1, output_idx: 1 }),
    mu5: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    cu4: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: unpack(truncate(16'h0000)), input_idx: 1, output_idx: 1 }),
    mu6: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 1 }),
    cu5: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 1, output_idx: 1 }),
    cu6: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: True }),
    mu7: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Nil)), tagged Invalid) }),
    mu8: tagged Valid (tagged Tag_TakeLast TakeLastConfig { input_idx: 0, output_idx: 0, rank: 1 }) },
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(0) },
    order_index: 0
 };

ReconfigurablePMU_3META_COMPUTE_Config fixture_2 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: 1, data_input_idx: 0, token_output_idx: tagged Invalid /* internal PMU token loop; no physical port */, token_input_idx: tagged Invalid /* internal PMU token loop; no physical port */, data_output_idx: 0, storage_limit: 65535, size_hint: 8, evict_priority: tagged Valid 1, accum_rank: tagged Invalid, repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False }, parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False, passthrough: True }),
    mu1: tagged Valid (tagged Tag_Select SelectConfig {
 autonomous: True, invocation_count: 8, trip_count: 3,
 trigger_input_idx: 0, ctr_max_input_idx: 0, feedback_input_idx: 0, output_idx: 0, init_data: unpack(truncate(16'h0000)), init_st: 0, init_t_st: 0, num_contexts: 8, index_output_idx: tagged Invalid, emit_final: False, ragged_tile_fold: 0 }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 4 }),
    cu1: tagged Invalid /* no compute node in group */,
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 1 }),
scan: tagged Valid ScanPMUConfig {     cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: True }),
    mu4: tagged Invalid /* no meta node in group */,
    cu3: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(0, Cons(2, Nil)), 0), output_idx: 0, tokens_from_input_1: False, skip_stop_token_check: True }),
    mu5: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Nil)), tagged Invalid) }),
    cu4: tagged Invalid /* no compute node in group */,
    mu6: tagged Valid (tagged Tag_TakeLast TakeLastConfig { input_idx: 0, output_idx: 0, rank: 1 }),
    cu5: tagged Invalid /* no compute node in group */,
    cu6: tagged Invalid /* no compute node in group */,
    mu7: tagged Invalid /* no meta node in group */,
    mu8: tagged Invalid /* no meta node in group */ },
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(0), y: fromInteger(0) } }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(0) },
    order_index: 0
 };


(* synthesize *)
module mkScanPMUExpandedPipelineTest(Empty);
    Vector#(16,Vector#(4,FIFOF#(ChannelMessageBits))) f <- replicateM(replicateM(mkPipelineFIFOF));
    FIFOF#(ChannelMessageBits) feedback_link <- mkSizedFIFOF(2);
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);
    let pmu <- mkMemoryUnit(f[0],f[1],id,0,0,0,replicate(False));
    let m1 <- mkReconfigurableMetaUnit(f[1],f[2],id,1);
    let m2 <- mkReconfigurableMetaUnit(f[2],f[3],id,2);
    let m3 <- mkReconfigurableMetaUnit(f[4],f[5],id,4);
    let m4 <- mkReconfigurableMetaUnit(f[6],f[7],id,6);
    let m5 <- mkReconfigurableMetaUnit(f[8],f[9],id,8);
    let m6 <- mkReconfigurableMetaUnit(f[10],f[11],id,10);
    let m7 <- mkReconfigurableMetaUnit(f[13],f[14],id,13);
    let m8 <- mkReconfigurableMetaUnit(f[14],f[15],id,14);
    let c1 <- mkReconfigurableComputeUnit(f[3],f[4],id,3);
    let c2 <- mkReconfigurableComputeUnit(f[5],f[6],id,5);
    let c3 <- mkReconfigurableComputeUnit(f[7],f[8],id,7);
    let c4 <- mkReconfigurableComputeUnit(f[9],f[10],id,9);
    let c5 <- mkReconfigurableComputeUnit(f[11],f[12],id,11);
    let c6 <- mkReconfigurableComputeUnit(f[12],f[13],id,12);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(5)) scenario <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    Vector#(3,Reg#(UInt#(32))) sent <- replicateM(mkReg(0));
    Vector#(4,Reg#(UInt#(32))) received <- replicateM(mkReg(0));
    Vector#(4,Reg#(Bool)) ended <- replicateM(mkReg(False));
    UInt#(5) mode=scenario/7;
    UInt#(5) sample=scenario%7;
    UInt#(32) contexts=case(sample) 0:1;1:2;2:8;3:32;4:64;5:128;default:64;endcase;
    StreamID sid=StreamID{id:17,compute_type:ComputeType_PMU};
    rule tick;cycle<=cycle+1;endrule
    rule timeout(cycle>2000000);$display("FAIL pipeline timeout scenario=%0d",scenario);$finish(1);endrule
    rule no_spill;
        pmu.offchip_read_credit_grant(False);pmu.offchip_write_credit_grant(False);
        if(pmu.offchip_read_credit_wanted || pmu.offchip_write_credit_wanted)begin $display("FAIL spill");$finish(1);end
    endrule
    rule configure(!configured);
        let cfg=case(mode) 0:fixture_0;1:fixture_1;default:fixture_2;endcase;
        let sc=fromMaybe(?,cfg.scan);
        let sel=case(cfg.mu1) matches tagged Valid (tagged Tag_Select .v):return v;default:return ?;endcase;
        sel.invocation_count=256;sel.trip_count=8;sel.num_contexts=truncate(contexts);
        cfg.mu1=tagged Valid tagged Tag_Select sel;
        let mem=case(cfg.pmu1) matches tagged Valid (tagged Tag_Bufferize .v):return v;default:return ?;endcase;
        mem.storage_limit=32'h80000400;mem.size_hint=256;
        pmu.set_new_config(tagged Valid tagged Tag_Bufferize mem);
        id<=tagged Valid GlobalPortID{sid:sid,pid:0};
        m1.set_new_config(cfg.mu1,sid);
        m2.set_new_config(cfg.mu2,sid);
        m3.set_new_config(cfg.mu3,sid);
        m4.set_new_config(sc.mu4,sid);
        m5.set_new_config(sc.mu5,sid);
        m6.set_new_config(sc.mu6,sid);
        m7.set_new_config(sc.mu7,sid);
        m8.set_new_config(sc.mu8,sid);
        c1.set_new_config(cfg.cu1);
        c2.set_new_config(sc.cu2);
        c3.set_new_config(sc.cu3);
        c4.set_new_config(sc.cu4);
        c5.set_new_config(sc.cu5);
        c6.set_new_config(sc.cu6);
        configured<=True;
        $display("BEGIN scenario=%0d mode=%0d contexts=%0d",scenario,mode,contexts);
    endrule
    rule feedback_0(configured && mode==0 && f[15][1].notEmpty);
        let bits=f[15][1].first; f[15][1].deq; feedback_link.enq(bits);
        ChannelMessage m=unpack(bits);
        if(m.body matches tagged Tag_EndToken) ended[1]<=True;
        else begin received[1]<=received[1]+1;$display("TILE %0d %0d %0d",scenario,received[1],cycle);end
    endrule
    rule return_0(configured && mode==0);
        f[0][0].enq(feedback_link.first);feedback_link.deq;
    endrule
    rule feed_0_0(configured && mode==0 && !pmu.configuration_pending && sent[0]<=2048);
        ChannelMessage m=ChannelMessage{id:GlobalPortID{sid:sid,pid:0},body:sent[0]==2048 ? tagged Tag_EndToken : tagged Tag_Data tuple3(tagged Tag_Tile 0,1,0)};
        f[0][1].enq(pack(m));sent[0]<=sent[0]+1;
    endrule
    rule drain_0_0(configured && mode==0 && (sample!=6 || cycle%7!=0) && f[15][0].notEmpty);
        ChannelMessage m=unpack(f[15][0].first);f[15][0].deq;
        if(m.body matches tagged Tag_EndToken) begin
            if(ended[0] || received[0]!=256)begin $display("FAIL output count scenario=%0d lane=0 n=%0d",scenario,received[0]);$finish(1);end
            ended[0]<=True;
        end else received[0]<=received[0]+1;
    endrule
    rule drain_0_2(configured && mode==0 && (sample!=6 || cycle%7!=0) && f[15][2].notEmpty);
        ChannelMessage m=unpack(f[15][2].first);f[15][2].deq;
        if(m.body matches tagged Tag_EndToken) begin
            if(ended[2] || received[2]!=2048)begin $display("FAIL output count scenario=%0d lane=2 n=%0d",scenario,received[2]);$finish(1);end
            ended[2]<=True;
        end else received[2]<=received[2]+1;
    endrule
    rule drain_0_3(configured && mode==0 && (sample!=6 || cycle%7!=0) && f[15][3].notEmpty);
        ChannelMessage m=unpack(f[15][3].first);f[15][3].deq;
        if(m.body matches tagged Tag_EndToken) begin
            if(ended[3] || received[3]!=2048)begin $display("FAIL output count scenario=%0d lane=3 n=%0d",scenario,received[3]);$finish(1);end
            ended[3]<=True;
        end else received[3]<=received[3]+1;
    endrule
    rule feedback_1(configured && mode==1 && f[15][1].notEmpty);
        let bits=f[15][1].first; f[15][1].deq; feedback_link.enq(bits);
        ChannelMessage m=unpack(bits);
        if(m.body matches tagged Tag_EndToken) ended[1]<=True;
        else begin received[1]<=received[1]+1;$display("TILE %0d %0d %0d",scenario,received[1],cycle);end
    endrule
    rule return_1(configured && mode==1);
        f[0][0].enq(feedback_link.first);feedback_link.deq;
    endrule
    rule feed_1_0(configured && mode==1 && !pmu.configuration_pending && sent[0]<=2048);
        ChannelMessage m=ChannelMessage{id:GlobalPortID{sid:sid,pid:0},body:sent[0]==2048 ? tagged Tag_EndToken : tagged Tag_Data tuple3(tagged Tag_Tile 0,0,0)};
        f[0][1].enq(pack(m));sent[0]<=sent[0]+1;
    endrule
    rule feed_1_1(configured && mode==1 && !pmu.configuration_pending && sent[1]<=2048);
        ChannelMessage m=ChannelMessage{id:GlobalPortID{sid:sid,pid:0},body:sent[1]==2048 ? tagged Tag_EndToken : tagged Tag_Data tuple3(tagged Tag_Tile 0,1,0)};
        f[0][2].enq(pack(m));sent[1]<=sent[1]+1;
    endrule
    rule feed_1_2(configured && mode==1 && !pmu.configuration_pending && sent[2]<=2048);
        ChannelMessage m=ChannelMessage{id:GlobalPortID{sid:sid,pid:0},body:sent[2]==2048 ? tagged Tag_EndToken : tagged Tag_Data tuple3(tagged Tag_Tile 0,1,0)};
        f[0][3].enq(pack(m));sent[2]<=sent[2]+1;
    endrule
    rule drain_1_0(configured && mode==1 && (sample!=6 || cycle%7!=0) && f[15][0].notEmpty);
        ChannelMessage m=unpack(f[15][0].first);f[15][0].deq;
        if(m.body matches tagged Tag_EndToken) begin
            if(ended[0] || received[0]!=256)begin $display("FAIL output count scenario=%0d lane=0 n=%0d",scenario,received[0]);$finish(1);end
            ended[0]<=True;
        end else received[0]<=received[0]+1;
    endrule
    rule drain_1_2(configured && mode==1 && (sample!=6 || cycle%7!=0) && f[15][2].notEmpty);
        ChannelMessage m=unpack(f[15][2].first);f[15][2].deq;
        if(m.body matches tagged Tag_EndToken) begin
            if(ended[2] || received[2]!=2048)begin $display("FAIL output count scenario=%0d lane=2 n=%0d",scenario,received[2]);$finish(1);end
            ended[2]<=True;
        end else received[2]<=received[2]+1;
    endrule
    rule feedback_2(configured && mode==2 && f[15][1].notEmpty);
        let bits=f[15][1].first; f[15][1].deq; feedback_link.enq(bits);
        ChannelMessage m=unpack(bits);
        if(m.body matches tagged Tag_EndToken) ended[1]<=True;
        else begin received[1]<=received[1]+1;$display("TILE %0d %0d %0d",scenario,received[1],cycle);end
    endrule
    rule return_2(configured && mode==2);
        f[0][0].enq(feedback_link.first);feedback_link.deq;
    endrule
    rule feed_2_0(configured && mode==2 && !pmu.configuration_pending && sent[0]<=512);
        ChannelMessage m=ChannelMessage{id:GlobalPortID{sid:sid,pid:0},body:sent[0]==512 ? tagged Tag_EndToken : tagged Tag_Data tuple3(tagged Tag_Tile 0,0,0)};
        f[0][1].enq(pack(m));sent[0]<=sent[0]+1;
    endrule
    rule feed_2_1(configured && mode==2 && !pmu.configuration_pending && sent[1]<=2048);
        ChannelMessage m=ChannelMessage{id:GlobalPortID{sid:sid,pid:0},body:sent[1]==2048 ? tagged Tag_EndToken : tagged Tag_Data tuple3(tagged Tag_Tile 0,0,0)};
        f[0][2].enq(pack(m));sent[1]<=sent[1]+1;
    endrule
    rule drain_2_0(configured && mode==2 && (sample!=6 || cycle%7!=0) && f[15][0].notEmpty);
        ChannelMessage m=unpack(f[15][0].first);f[15][0].deq;
        if(m.body matches tagged Tag_EndToken) begin
            if(ended[0] || received[0]!=256)begin $display("FAIL output count scenario=%0d lane=0 n=%0d",scenario,received[0]);$finish(1);end
            ended[0]<=True;
        end else received[0]<=received[0]+1;
    endrule
    function Bool drained();
        Bool empty=!feedback_link.notEmpty;
        for(Integer st=0;st<16;st=st+1)for(Integer p=0;p<4;p=p+1)empty=empty && !f[st][p].notEmpty;
        return empty;
    endfunction
    rule finish(configured && drained() && pmu.all_outputs_end_token_dequeued
        && m1.all_outputs_end_token_dequeued
        && m2.all_outputs_end_token_dequeued
        && m3.all_outputs_end_token_dequeued
        && m4.all_outputs_end_token_dequeued
        && m5.all_outputs_end_token_dequeued
        && m6.all_outputs_end_token_dequeued
        && m7.all_outputs_end_token_dequeued
        && m8.all_outputs_end_token_dequeued
        && c1.all_outputs_end_token_dequeued
        && c2.all_outputs_end_token_dequeued
        && c3.all_outputs_end_token_dequeued
        && c4.all_outputs_end_token_dequeued
        && c5.all_outputs_end_token_dequeued
        && c6.all_outputs_end_token_dequeued
);
        if(mode==0 && (!(ended[0] && ended[1] && ended[2] && ended[3]) || received[1]!=2048))begin $display("FAIL feedback/End scenario=%0d",scenario);$finish(1);end
        if(mode==1 && (!(ended[1] && ended[0] && ended[2]) || received[1]!=2048))begin $display("FAIL feedback/End scenario=%0d",scenario);$finish(1);end
        if(mode==2 && (!(ended[1] && ended[0]) || received[1]!=2048))begin $display("FAIL feedback/End scenario=%0d",scenario);$finish(1);end
        $display("PASS scenario=%0d cycles=%0d",scenario,cycle);
        if(scenario==20)begin $display("PASS scan pipeline suite");$finish(0);end
        else begin scenario<=scenario+1;configured<=False;
            for(Integer p=0;p<3;p=p+1)sent[p]<=0;
            for(Integer p=0;p<4;p=p+1)begin received[p]<=0;ended[p]<=False;end
        end
    endrule
endmodule
