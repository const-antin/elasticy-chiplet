package CachePassthroughRingMainTest;
import Vector::*;
import GetPut::*;
import ClientServer::*;
import Connectable::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import MemoryBackendIfc::*;
import CacheTypes::*;
import CacheImports::*;
import CachePMU::*;
import L2Cache::*;
import L2Banked::*;

import OffChipMemory::*;
import AXI4_Types::*;
import Semi_FIFOF::*;
import CommitIfc::*;
import "BDPI" function ActionValue#(Bit#(32)) ringMode();

interface RingAXITrack;
    method Bool idle();
    method Tuple4#(UInt#(32),UInt#(32),UInt#(32),UInt#(32)) counters();
endinterface
module mkRingAXITrack#(AXI4_M_IFC#(wi,wa,wd,wu) m,AXI4_S_IFC#(wi,wa,wd,wu) s)(RingAXITrack);
    Reg#(UInt#(32)) ar<-mkReg(0);
    Reg#(UInt#(32)) r<-mkReg(0);
    Reg#(UInt#(32)) aw<-mkReg(0);
    Reg#(UInt#(32)) b<-mkReg(0);
    PulseWire activity<-mkPulseWire;
    rule read_address;s.i_AR.enq(m.o_AR.first);m.o_AR.deq;ar<=ar+1;activity.send;endrule
    rule read_data;
        let x=s.o_R.first;m.i_R.enq(x);s.o_R.deq;
        if(x.rlast) r<=r+1;activity.send;
    endrule
    rule write_address;s.i_AW.enq(m.o_AW.first);m.o_AW.deq;aw<=aw+1;activity.send;endrule
    rule write_data;s.i_W.enq(m.o_W.first);m.o_W.deq;activity.send;endrule
    rule write_response;m.i_B.enq(s.o_B.first);s.o_B.deq;b<=b+1;activity.send;endrule
    method Bool idle=ar==r && aw==b && !activity;
    method counters=tuple4(ar,r,aw,b);
endmodule

// Same address decomposition and genuine PMU/L1/L2/off-chip payload path.
// L2 has only512tiles so these streams force dirty replacement/writeback.
// No preloaded tensor, mocked memory, reduced address period or test-only DUT.
(* synthesize *)
module mkCachePassthroughRingMainTest(Empty);
    CachePMU_IFC dut <- mkCachePMU(2,0,replicate(False),0);
    Bit#(4) bankConfig = 0;
    Bit#(8) missConfig = 0;
    L2Cache#(8,8,32,2,1) l2 <- mkBankedL2Cache(bankConfig,missConfig,4);
    OffChipMemory#(65536,8,8,4194304) memory <- mkOffChipMemory;
    Reg#(UInt#(32)) requests <- mkReg(0);
    Reg#(UInt#(32)) responses <- mkReg(0);
    PulseWire l2_activity<-mkPulseWire;
    rule to_l2;
        let r<-dut.toL2.request.get;l2.fromL1[0].request.put(r);requests<=requests+1;l2_activity.send;
    endrule
    rule from_l2;
        let r<-l2.fromL1[0].response.get;dut.toL2.response.put(r);responses<=responses+1;l2_activity.send;
    endrule
    RingAXITrack data_axi<-mkRingAXITrack(l2.toOffChip_Data,memory.axi_data);
    RingAXITrack meta_axi<-mkRingAXITrack(l2.toOffChip_Meta,memory.axi_meta);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) written <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) prior_written <- mkReg(0);
    Reg#(UInt#(32)) plateau <- mkReg(0);
    Reg#(UInt#(32)) quiet <- mkReg(0);
    Reg#(UInt#(2)) lease <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(Bool) finish_pending <- mkReg(False);
    Reg#(Bool) sent_end <- mkReg(False);
    Reg#(Bool) got_end <- mkReg(False);
    Reg#(Bool) release_consumer <- mkReg(False);
    Reg#(Bool) mode_read <- mkReg(False);
    Reg#(Bit#(32)) mode <- mkReg(0);
    Reg#(UInt#(32)) max_backlog <- mkReg(0);
    UInt#(32) total = 2*fromInteger(valueOf(CACHE_ADDRESSABLE_TILES))+257;
    GlobalPortID gid = GlobalPortID {sid:StreamID {id:0,compute_type:ComputeType_PMU},pid:0};
    function Tile payload(UInt#(32) index,UInt#(2) generation);
        // Nonzero unique bits for every item in BOTH leases, including the
        // address aliases index0,index32768,index65536.
        UInt#(64) v = (zeroExtend(generation)<<32) | zeroExtend(index+1);
        return zeroExtend(pack(v));
    endfunction
    function StopToken stop(UInt#(32) index);
        return index%8==7 ? 3 : 0;
    endfunction
    function TileSt tile_stop(UInt#(32) index);
        return truncate(index%4);
    endfunction
    rule tick;
        cycle<=cycle+1;
        // Burst stalls produce outstanding fills and pending writebacks.
        l2.offchip_read_credit_grant(cycle%11<7);
        l2.offchip_write_credit_grant(cycle%13<8);
    endrule
    rule watchdog;
        if(cycle>6000000) begin
            let d=data_axi.counters;let m=meta_axi.counters;
            $fatal(1,"RING_TIMEOUT written=%0d received=%0d lease=%0d sent_end=%0d got_end=%0d quiet=%0d requests=%0d responses=%0d data_ar=%0d data_r=%0d data_aw=%0d data_b=%0d meta_ar=%0d meta_r=%0d meta_aw=%0d meta_b=%0d",written,received,lease,pack(sent_end),pack(got_end),quiet,requests,responses,tpl_1(d),tpl_2(d),tpl_3(d),tpl_4(d),tpl_1(m),tpl_2(m),tpl_3(m),tpl_4(m));
        end
    endrule
    rule read_mode(!mode_read);
        let m<-ringMode;mode<=m;mode_read<=True;release_consumer<=m!=1;
    endrule
    rule configure(!configured && mode_read && cycle>100);
        Bool passthrough=mode!=2;
        dut.pmu.reconfigure(tagged Valid 15,tagged Valid 4,tagged Invalid,0,0,False,tagged Invalid,False,False,passthrough);
        configured<=True;
    endrule
    rule present(configured && written<total &&
                 (mode!=0 || (cycle%8==0 && written-received<256)));
        ChannelMessage msg=ChannelMessage {body:tagged Tag_Data tuple3(tagged Tag_Tile payload(written,lease),stop(written),tile_stop(written)),id:gid};
        dut.pmu.data_in.datain(pack(msg));
    endrule
    rule accepted(configured && written<total && dut.pmu.data_in.accept);
        written<=written+1;
    endrule
    rule backlog(configured && !got_end);
        if(written-received>max_backlog) max_backlog<=written-received;
        if(mode==0 && written-received>256)
            $fatal(1,"RING_SMALL_BACKLOG_BOUND_FAILED backlog=%0d",written-received);
    endrule
    rule end_input(configured && written==total && !sent_end);
        dut.pmu.data_in.datain(pack(ChannelMessage {body:tagged Tag_EndToken,id:gid}));
    endrule
    rule end_accepted(configured && written==total && !sent_end && dut.pmu.data_in.accept);
        sent_end<=True;
    endrule
    rule count_plateau(configured && !release_consumer);
        prior_written<=written;
        // The main blocking L1 can backpressure stores behind a held response
        // before the address window fills. Verify that real plateau, then
        // resume the sink; do not claim the historical nonblocking full-ring
        // stimulus has executed on this different implementation.
        if(written==prior_written && written>0) plateau<=plateau+1;
        else plateau<=0;
        if(written>fromInteger(valueOf(CACHE_ADDRESSABLE_TILES))+1)
            $fatal(1,"RING_OVERWROTE_UNRETIRED_DATA written=%0d",written);
        if(plateau==256) begin
            $display("RING_SINK_BACKPRESSURE_PASS written=%0d received=%0d held_cycles=256",written,received);
            release_consumer<=True;
        end
    endrule
    rule consume(configured && release_consumer && !got_end && cycle%7!=0);
        if(dut.pmu.data_out.dataout matches tagged Valid .bits) begin
            ChannelMessage msg=unpack(bits);
            if(msg.body matches tagged Tag_Data {.inner,.st,.t_st} &&& inner matches tagged Tag_Tile .t) begin
                if(t!=payload(received,lease) || st!=stop(received) || t_st!=tile_stop(received))
                    $fatal(1,"RING_ALIAS_OR_METADATA_ERROR lease=%0d index=%0d t=%h st=%0d t_st=%0d",lease,received,t,st,t_st);
                received<=received+1;
            end else if(msg.body matches tagged Tag_EndToken) begin
                if(received!=total || !sent_end) $fatal(1,"RING_EARLY_END received=%0d total=%0d",received,total);
                got_end<=True;
            end else $fatal(1,"RING_UNEXPECTED_OUTPUT");
            dut.pmu.data_out.ack;
        end
    endrule
    rule unexpected_reference(configured);
        if(dut.pmu.token_out.dataout matches tagged Valid .bits)
            $fatal(1,"RING_PASSTHROUGH_PUBLISHED_REFERENCE");
    endrule
    Bool backing_quiet=requests==responses && !l2_activity && data_axi.idle && meta_axi.idle;
    rule drain_wait(got_end && !backing_quiet);quiet<=0;endrule
    rule drain(got_end && backing_quiet);
        if(isValid(dut.pmu.data_out.dataout) || isValid(dut.pmu.token_out.dataout))
            $fatal(1,"RING_OUTPUT_AFTER_END");
        quiet <= (quiet==256 && lease==0) ? 0 : quiet+1;
        if(quiet==256) begin
            $display("RING_LEASE_PASS lease=%0d written=%0d received=%0d quiet=256 max_backlog=%0d requests=%0d responses=%0d",lease,written,received,max_backlog,requests,responses);
            if(lease==1) begin
                finish_pending<=True;
            end else begin
                // Reconfigure only after End ACK and all copied output drains.
                lease<=lease+1;configured<=False;written<=0;received<=0;
                sent_end<=False;got_end<=False;plateau<=0;prior_written<=0;
                release_consumer<=mode!=1;
            end
        end
    endrule
    // Report only after drain has committed its last-lease completion.
    // No producer-state writes or combinational backing-quiet guard here.
    rule final_report(finish_pending);
        dut.pmu.print_stats;l2.displayStats;memory.displayStats;
        $display("CACHE_PASSTHROUGH_RING_PASS full_period=%0d leases=2",valueOf(CACHE_ADDRESSABLE_TILES));
        $finish(0);
    endrule
endmodule
endpackage
