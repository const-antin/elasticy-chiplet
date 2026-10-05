package CachePMUShuffleCloseTest;
import Vector::*;
import FIFOF::*;
import GetPut::*;
import ClientServer::*;
import Types::*;
import Parameters::*;
import Configs::*;
import PMUTypes::*;
import MemoryBackendIfc::*;
import CacheTypes::*;
import CacheImports::*;
import CachePMU::*;
import SynthBSV_PMU::*;
import L2Cache::*;
import L2Banked::*;
import OffChipMemory::*;
import AXI4_Types::*;
import Semi_FIFOF::*;
import CommitIfc::*;

interface ShuffleAXITrack;
    method Bool idle();
    method Tuple4#(UInt#(32),UInt#(32),UInt#(32),UInt#(32)) counters();
endinterface
module mkShuffleAXITrack#(AXI4_M_IFC#(wi,wa,wd,wu) m,AXI4_S_IFC#(wi,wa,wd,wu) s)(ShuffleAXITrack);
    Reg#(UInt#(32)) ar<-mkReg(0); Reg#(UInt#(32)) r<-mkReg(0);
    Reg#(UInt#(32)) aw<-mkReg(0); Reg#(UInt#(32)) b<-mkReg(0);
    PulseWire activity<-mkPulseWire;
    rule read_address;s.i_AR.enq(m.o_AR.first);m.o_AR.deq;ar<=ar+1;activity.send;endrule
    rule read_data;let x=s.o_R.first;m.i_R.enq(x);s.o_R.deq;
        if(x.rlast) r<=r+1;activity.send;endrule
    rule write_address;s.i_AW.enq(m.o_AW.first);m.o_AW.deq;aw<=aw+1;activity.send;endrule
    rule write_data;s.i_W.enq(m.o_W.first);m.o_W.deq;activity.send;endrule
    rule write_response;m.i_B.enq(s.o_B.first);s.o_B.deq;b<=b+1;activity.send;endrule
    method Bool idle=ar==r && aw==b && !activity;
    method counters=tuple4(ar,r,aw,b);
endmodule

import "BDPI" function ActionValue#(Bit#(32)) ringMode();
// Genuine small-capacity L1/L2/backing path. This is a close-protocol
// diagnostic, not a matched-capacity workload measurement.
(* synthesize *)
module mkCachePMUShuffleCloseTest(Empty);
`ifdef SHUFFLE_SYNTH_WRAPPER
    SynthBSV_PMU_IFC dut<-mkSynthBSV_PMU(2,0,0,0);
    let streams=dut;
`else
    CachePMU_IFC dut<-mkCachePMU(2,0,replicate(False),0);
    let streams=dut.pmu;
`endif
    Bit#(4) bankConfig=0; Bit#(8) missConfig=0;
    L2Cache#(8,8,16,4,1) l2<-mkBankedL2Cache(bankConfig,missConfig,4);
    OffChipMemory#(65536,8,8,4194304) memory<-mkOffChipMemory;
    ShuffleAXITrack data_axi<-mkShuffleAXITrack(l2.toOffChip_Data,memory.axi_data);
    ShuffleAXITrack meta_axi<-mkShuffleAXITrack(l2.toOffChip_Meta,memory.axi_meta);
    Reg#(UInt#(32)) requests<-mkReg(0); Reg#(UInt#(32)) responses<-mkReg(0);
    PulseWire l2_activity<-mkPulseWire;
    rule to_l2;let x<-dut.toL2.request.get;l2.fromL1[0].request.put(x);
        requests<=requests+1;l2_activity.send;endrule
    rule from_l2;let x<-l2.fromL1[0].response.get;dut.toL2.response.put(x);
        responses<=responses+1;l2_activity.send;endrule
    Reg#(UInt#(32)) cycle<-mkReg(0);Reg#(UInt#(32)) sent<-mkReg(0);
    Reg#(UInt#(32)) received<-mkReg(0);Reg#(UInt#(32)) masks<-mkReg(0);
    Reg#(UInt#(32)) quiet<-mkReg(0);Reg#(UInt#(32)) holds<-mkReg(0);
    Reg#(UInt#(32)) data_end_offered<-mkReg(0);
    Reg#(Bool) configured<-mkReg(False);Reg#(Bool) selected<-mkReg(False);
    Reg#(UInt#(32)) selector_items<-mkReg(0);Reg#(Bool) selector_end<-mkReg(False);
    Reg#(Bool) sent_end<-mkReg(False);Reg#(Bool) data_end<-mkReg(False);
    Reg#(Bool) index_end<-mkReg(False);Reg#(Bool) finished<-mkReg(False);
    Reg#(UInt#(2)) lease<-mkReg(0);Reg#(Bit#(32)) mode<-mkReg(0);
    Reg#(Bool) mode_read<-mkReg(False);
    GlobalPortID gid=GlobalPortID {sid:StreamID {id:0,compute_type:ComputeType_PMU},pid:0};
    function Tile payload(UInt#(32) i,UInt#(2) generation);
        UInt#(64) bits=(zeroExtend(generation)<<32) | zeroExtend(i+1);
        return zeroExtend(pack(bits));
    endfunction
    rule tick;
        cycle<=cycle+1;
`ifdef SHUFFLE_SYNTH_WRAPPER
        dut.offchip_read_credit_grant(False);
        dut.offchip_write_credit_grant(False);
`endif
        l2.offchip_read_credit_grant(cycle%11<7);
        l2.offchip_write_credit_grant(cycle%13<8);
    endrule
    rule watchdog(cycle>6000000);
        $fatal(1,"SHUFFLE_CLOSE_TIMEOUT sent=%0d received=%0d masks=%0d selector_end=%0d sent_end=%0d",sent,received,masks,pack(selector_end),pack(sent_end));
    endrule
    rule read_mode(!mode_read);let m<-ringMode;mode<=m;mode_read<=True;endrule
    rule configure(!configured && mode_read && cycle>100);
`ifdef SHUFFLE_SYNTH_WRAPPER
        dut.configure(SynthPMUConfig {
            new_rank: tagged Valid 2, new_evict_priority: tagged Valid 4,
            new_accum_rank: tagged Invalid, internal_repeat: 0,
            repeat_rank_in: 0, repeat_promotes_in: False, parallel_cfg: tagged Invalid,
            accum_reduces_t_st_level: False, token_promotes_t_st_level: False,
            passthrough_in: False, small_enabled: False, small_slots: 0,
            small_repeats: 0, small_length: 0,
            shuffle_setup: tagged Valid tuple3(1,2,0),
            capacity: SynthPMUCapacityConfig {limit: maxBound, unit: 1, tiles: False,
                rank: 2, accum: False, exempt: True, refunds: False, pool: False}});
`else
        dut.pmu.reconfigure(tagged Valid 2,tagged Valid 4,tagged Invalid,0,0,False,tagged Invalid,False,False,False);
`endif
        configured<=True;
    endrule
    rule select_shuffle(configured && !selected);
`ifdef SHUFFLE_SYNTH_WRAPPER
        dut.configuration_applied;
`else
        dut.pmu.configure_shuffle(1,2,0);
`endif
        selected<=True;
    endrule
    rule offer_selector(selected && selector_items<4096);
        streams.token_in.datain(pack(ChannelMessage {id:gid,body:tagged Tag_Data tuple3(tagged Tag_Tile 3,selector_items==4095 ? 1 : 0,0)}));
    endrule
    rule accept_selector(selected && selector_items<4096 && streams.token_in.accept);selector_items<=selector_items+1;endrule
    // Mode0/2 selector End follows all item selectors while data is still open.
    // Mode1 data End is offered first and held while selector End is delayed.
    Bool offer_close=mode!=1 || (data_end_offered!=0 && cycle>data_end_offered+256);
    rule offer_selector_end(selected && selector_items==4096 && !selector_end && offer_close);
        streams.token_in.datain(pack(ChannelMessage {id:gid,body:tagged Tag_EndToken}));
    endrule
    rule accept_selector_end(selected && selector_items==4096 && !selector_end && offer_close && streams.token_in.accept);selector_end<=True;endrule
    rule offer_data(selected && sent<4096 && cycle%9!=0);
        streams.data_in.datain(pack(ChannelMessage {id:gid,body:tagged Tag_Data tuple3(
            tagged Tag_Tile payload(sent,lease),sent==4095 ? 2 : 1,sent==4095 ? 1 : 0)}));
    endrule
    rule accept_data(selected && sent<4096 && cycle%9!=0 && streams.data_in.accept);sent<=sent+1;endrule
    rule mark_end_offer(selected && sent==4096 && data_end_offered==0);data_end_offered<=cycle;endrule
    rule offer_data_end(selected && sent==4096 && !sent_end);
        streams.data_in.datain(pack(ChannelMessage {id:gid,body:tagged Tag_EndToken}));
    endrule
    rule accept_data_end(selected && sent==4096 && !sent_end && streams.data_in.accept);sent_end<=True;endrule
    Bool allow_output=cycle%5!=0 && (mode!=2 || (selector_end && data_end_offered!=0 && cycle>data_end_offered+512));
    rule count_holds(!allow_output && isValid(streams.data_out.dataout));holds<=holds+1;endrule
    rule receive_index(selected && allow_output &&& streams.token_out.dataout matches tagged Valid .bits);
        if(index_end) $fatal(1,"SHUFFLE_CLOSE_INDEX_AFTER_END");
        ChannelMessage cm=unpack(bits);
        if(cm.body matches tagged Tag_Data {.d,.st,.tst} &&& d matches tagged Tag_Tile .tile) begin
            if(masks>=2 || tile!=zeroExtend(pack(UInt#(32)'(1)<<masks)) || st!=(masks==1 ? 1 : 0) || tst!=(masks==1 ? 1 : 0))
                $fatal(1,"SHUFFLE_CLOSE_BAD_INDEX masks=%0d",masks);
            masks<=masks+1;
        end else if(cm.body matches tagged Tag_EndToken) begin
            if(masks!=2 || !selector_end || !sent_end) $fatal(1,"SHUFFLE_CLOSE_EARLY_INDEX_END");
            index_end<=True;
        end else $fatal(1,"SHUFFLE_CLOSE_BAD_INDEX_TYPE");
        streams.token_out.ack;
    endrule
    rule receive_data(selected && allow_output &&& streams.data_out.dataout matches tagged Valid .bits);
        if(data_end) $fatal(1,"SHUFFLE_CLOSE_DATA_AFTER_END");
        ChannelMessage cm=unpack(bits);
        if(cm.body matches tagged Tag_Data {.d,.st,.tst} &&& d matches tagged Tag_Tile .tile) begin
            UInt#(32) i=received%4096;
            StopToken gold_st=i==4095 ? (received==8191 ? 3 : 2) : 1;
            TileSt gold_tst=i==4095 ? (received==8191 ? 2 : 1) : 0;
            if(received>=8192 || masks<=received/4096 || tile!=payload(i,lease) || st!=gold_st || tst!=gold_tst)
                $fatal(1,"SHUFFLE_CLOSE_BAD_OUTPUT index=%0d st=%0d t_st=%0d",received,st,tst);
            $display("SHUFFLE_CLOSE_OUT lease=%0d index=%0d origin=%0d st=%0d t_st=%0d",lease,received,i,st,tst);
            received<=received+1;
        end else if(cm.body matches tagged Tag_EndToken) begin
            if(received!=8192 || !selector_end || !sent_end) $fatal(1,"SHUFFLE_CLOSE_EARLY_DATA_END received=%0d",received);
            data_end<=True;
        end else $fatal(1,"SHUFFLE_CLOSE_BAD_OUTPUT_TYPE");
        streams.data_out.ack;
    endrule
    Bool backing_quiet=requests==responses && !l2_activity && data_axi.idle && meta_axi.idle;
    rule drain_wait(data_end && index_end && !backing_quiet);quiet<=0;endrule
    rule drain(data_end && index_end && backing_quiet && !finished);
        if(isValid(streams.data_out.dataout) || isValid(streams.token_out.dataout)) $fatal(1,"SHUFFLE_CLOSE_AFTER_END");
        quiet<=quiet==256 ? 0 : quiet+1;
        if(quiet==256) begin
            if(selector_items!=4096) $fatal(1,"SHUFFLE_CLOSE_SELECTOR_COUNT count=%0d",selector_items);
            $display("SHUFFLE_CLOSE_LEASE lease=%0d inputs=4096 selectors=%0d outputs=8192 masks=2 data_end=1 index_end=1 selector_end=1 quiet=256",lease,selector_items);
            if(lease==1) finished<=True;
            else begin
                lease<=lease+1;configured<=False;selected<=False;selector_items<=0;selector_end<=False;
                sent<=0;received<=0;masks<=0;sent_end<=False;data_end<=False;index_end<=False;data_end_offered<=0;
            end
        end
    endrule
    rule report(finished);
        let d=data_axi.counters;let m=meta_axi.counters;
        $display("SHUFFLE_CLOSE_TRAFFIC requests=%0d responses=%0d data_ar=%0d data_r=%0d data_aw=%0d data_b=%0d meta_ar=%0d meta_r=%0d meta_aw=%0d meta_b=%0d output_holds=%0d",requests,responses,tpl_1(d),tpl_2(d),tpl_3(d),tpl_4(d),tpl_1(m),tpl_2(m),tpl_3(m),tpl_4(m),holds);
        streams.print_stats;l2.displayStats;memory.displayStats;
        $display("SHUFFLE_CLOSE_PASS mode=%0d leases=2",mode);$finish(0);
    endrule
endmodule
endpackage
