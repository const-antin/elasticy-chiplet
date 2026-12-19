package QueuedIOPrefetch;
import IOPrefetchIssue::*;
import AddressStreamFile::*;
import ReconfigurableIOUnit::*;
import AddressStream::*;
import Configs::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import Vector::*;
import GetPut::*;

interface QueuedIOPrefetch;
    interface ReconfigurableIOUnit_IFC control;
    method Action write_config(PrefetchDescriptor descriptor);
    method Action start();
    interface Get#(PrefetchDescriptor) store_context;
    method Bool has_unissued();
    method Bool request_is_ooo();
    method Bool in_order_ready();
    method Maybe#(StreamID) last_ooo_sid();
    method Maybe#(StreamID) highest_loaded_sid_after(PrefetchOrder exec_order, Bit#(MAX_STREAM_IDS_PER_TYPE) loaded);
    method Bool can_rewind();
    method ActionValue#(Maybe#(PrefetchOrder)) rewind_sid(StreamID sid, UInt#(16) count);
    interface Vector#(2,Put#(ChannelMessageBits)) triggers;
    method Maybe#(StreamID) trigger_owner();
    method Maybe#(LocalPortID) trigger_port0();
    method Maybe#(LocalPortID) trigger_port1();
    method Action storage_space(UInt#(32) available);
    method UInt#(16) request_quota();
    method Maybe#(UInt#(16)) request_ooo_quota();
    method PrefetchOrder request_order();
    method Bool issued(PrefetchOrder order);
    interface Get#(PrefetchOrder) local_issued;
    method UInt#(32) local_issued_pending();
    method Bool local_issued_now();
    method Bit#(MAX_STREAM_IDS_PER_TYPE) empty_pending_orders();
    method PrefetchOrder trigger_order();
    method Action trigger_ctx_room(Bool ok);
endinterface

// RAM/DAM candidate adapter. It replaces, rather than supplements, io1's
// generic static-read frontend. The separate compact execution IO is unchanged.
module mkQueuedIOPrefetch#(FIFOF#(ChannelMessageBits) output_fifo)(QueuedIOPrefetch);
    let engine <- mkIOPrefetchIssue;
    Reg#(Bool) wanted <- mkReg(False);
    Reg#(Bit#(8)) wantedPhase <- mkReg('1);
    Reg#(Bool) granted <- mkReg(False);
    Reg#(Bit#(8)) grantedPhase <- mkReg('1);
    Wire#(Bool) grant <- mkDWire(False);
    Wire#(Bit#(8)) grantPhase <- mkDWire('1);
    PulseWire spent <- mkPulseWire;
    Reg#(UInt#(32)) credits <- mkReg(0);
`ifdef DAM_SPLIT_LOWER
    // Full composed path: wanted -> group snapshot -> system snapshot ->
    // host arbitration -> external grant register -> captured grant. The
    // grant for a demand sampled here can reach issue six clocks later.
    // Keep reservations through that issue edge. Denied demands expire too;
    // grant credits are never banked, and the chiplet remains one read/cycle.
    Vector#(6,Reg#(Bool)) inFlightDemands <- replicateM(mkReg(False));
    rule demand;
        UInt#(4) outstanding=0;
        for(Integer i=0;i<6;i=i+1) outstanding=outstanding+(inFlightDemands[i] ? 1 : 0);
        Bool advertise=engine.request_headroom(outstanding);
        wanted<=advertise;wantedPhase<=engine.request_phase;
        inFlightDemands[0]<=advertise;
        for(Integer i=1;i<6;i=i+1) inFlightDemands[i]<=inFlightDemands[i-1];
    endrule
    rule capture_grant;
        granted<=grant;grantedPhase<=grantPhase;
    endrule
    rule drive_grant;
`ifdef DAM_PHASED_READS
        engine.read_grant(granted,grantedPhase);
`else
        engine.read_grant(granted,engine.request_phase);
`endif
    endrule
`else
    rule account_credit;
        UInt#(33) next=zeroExtend(credits)+(grant ? 1 : 0)-(spent ? 1 : 0);
        if(next>zeroExtend(UInt#(32)'(maxBound))) $fatal(1,"queued IO credit overflow/underflow");
        credits<=truncate(next);
    endrule
    rule drive_grant;
`ifdef RAMULATOR_IO
        engine.read_grant(True,engine.request_phase);
`else
        engine.read_grant(credits!=0,engine.request_phase);
`endif
    endrule
`endif
`ifdef SYNTHESIS
`define QUEUED_IO_EXTERNAL
`elsif ADDRESS_STREAM_EXTERNAL_MEMORY
`define QUEUED_IO_EXTERNAL
`elsif RAMULATOR_IO
`define QUEUED_IO_EXTERNAL
`endif
`ifndef QUEUED_IO_EXTERNAL
    FIFOF#(PrefetchOrder) local_issued_q <- mkSizedFIFOF(4);
    Reg#(UInt#(3)) local_issued_cnt <- mkReg(0);
    PulseWire local_issued_enq <- mkPulseWire;
    PulseWire local_issued_deq <- mkPulseWire;
    PulseWire local_req_issued <- mkPulseWire;
    rule count_local_issued;
        local_issued_cnt <= local_issued_cnt + (local_issued_enq ? 1 : 0) - (local_issued_deq ? 1 : 0);
    endrule
`endif
    Get#(AddressRequest) requests=interface Get;
        method ActionValue#(AddressRequest) get;
            let reqOrder = engine.request_order;
            let req <- engine.request.get;
`ifndef DAM_SPLIT_LOWER
`ifndef RAMULATOR_IO
            spent.send;
`endif
`endif
`ifndef QUEUED_IO_EXTERNAL
            local_issued_q.enq(reqOrder);
            local_issued_enq.send;
            local_req_issued.send;
`endif
            return req;
        endmethod
    endinterface;
`ifndef QUEUED_IO_EXTERNAL
    let memory <- mkAddressStreamFileWithIdentity(requests,engine.response,True,
        engine.request_file_id,engine.request_scalar_metadata);
    Reg#(Bool) fileStarted <- mkReg(False);
    rule start_file (!fileStarted);
        memory.configure(tagged Valid defaultAddressStreamCfg());fileStarted<=True;
    endrule
`endif
    rule route_output;
        let bits<-engine.output_stream.get;
        output_fifo.enq(bits);
    endrule
    interface ReconfigurableIOUnit_IFC control;
`ifdef QUEUED_IO_EXTERNAL
        interface request=requests;
`else
        // The local adapter is the sole request consumer.
        interface Get request;
            method ActionValue#(AddressRequest) get if(False);return ?;endmethod
        endinterface
`endif
        interface response=engine.response;
        method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg,StreamID sid);
            $fatal(1,"queued prefetch uses programmed descriptors, never destructive reconfiguration");
        endmethod
        method Bool all_outputs_end_token_dequeued=engine.done;
        method Bool offchip_read_credit_wanted=
`ifdef DAM_SPLIT_LOWER
            wanted;
`else
            engine.request_ready && credits<4;
`endif
`ifdef DAM_PHASED_READS
        method Bit#(8) read_credit_phase=
`ifdef DAM_SPLIT_LOWER
            wantedPhase;
`else
            engine.request_phase;
`endif
        method Action read_credit_grant_phase(Bit#(8) p);grantPhase<=p;endmethod
`endif
        method Bool offchip_write_credit_wanted=False;
        method Action offchip_read_credit_grant(Bool g);grant<=g;endmethod
        method Action offchip_write_credit_grant(Bool g);noAction;endmethod
    endinterface
    method Action write_config(PrefetchDescriptor d);engine.write_config(d);endmethod
    method Action start();engine.start;endmethod
    interface store_context=engine.store_context;
    method Bool has_unissued=engine.has_unissued;
    method Bool request_is_ooo=engine.request_is_ooo;
    method Bool in_order_ready=engine.in_order_ready;
    method Maybe#(StreamID) last_ooo_sid=engine.last_ooo_sid;
    method Maybe#(StreamID) highest_loaded_sid_after(PrefetchOrder exec_order, Bit#(MAX_STREAM_IDS_PER_TYPE) loaded)=engine.highest_loaded_sid_after(exec_order, loaded);
`ifndef QUEUED_IO_EXTERNAL
    method Bool can_rewind=engine.can_rewind && local_issued_cnt == 0;
`else
    method Bool can_rewind=engine.can_rewind;
`endif
    method ActionValue#(Maybe#(PrefetchOrder)) rewind_sid(StreamID sid, UInt#(16) count); let r <- engine.rewind_sid(sid, count); return r; endmethod
    interface triggers=engine.triggers;
    method Maybe#(StreamID) trigger_owner=engine.trigger_owner;
    method Maybe#(LocalPortID) trigger_port0=engine.trigger_port0;
    method Maybe#(LocalPortID) trigger_port1=engine.trigger_port1;
    method Action storage_space(UInt#(32) available);engine.storage_space(available);endmethod
    method PrefetchOrder request_order=engine.request_order;
    method UInt#(16) request_quota=engine.request_quota;
    method Maybe#(UInt#(16)) request_ooo_quota=engine.request_ooo_quota;
    method Bool issued(PrefetchOrder order)=engine.issued(order);
`ifndef QUEUED_IO_EXTERNAL
    interface Get local_issued;
        method ActionValue#(PrefetchOrder) get;
            let o = local_issued_q.first;
            local_issued_q.deq;
            local_issued_deq.send;
            return o;
        endmethod
    endinterface
    method UInt#(32) local_issued_pending = zeroExtend(local_issued_cnt);
    method Bool local_issued_now = local_req_issued;
`else
    interface Get local_issued;
        method ActionValue#(PrefetchOrder) get if(False);return 0;endmethod
    endinterface
    method UInt#(32) local_issued_pending = 0;
    method Bool local_issued_now = False;
`endif
    method Bit#(MAX_STREAM_IDS_PER_TYPE) empty_pending_orders = engine.empty_pending_orders;
    method PrefetchOrder trigger_order = engine.trigger_order;
    method Action trigger_ctx_room(Bool ok); engine.trigger_ctx_room(ok); endmethod
`ifdef QUEUED_IO_EXTERNAL
`undef QUEUED_IO_EXTERNAL
`endif
endmodule
endpackage
