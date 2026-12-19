import QueuedIOPrefetch::*;
import IOPrefetchIssue::*;
import Types::*; import Parameters::*;
import ConfigReg::*;
import Vector::*; import List::*;
import ReconfigurableMetaUnit::*;
import ReconfigurableIOUnit::*;
import AddressStream::*;
import AddressStreamFile::*;
import ReconfigurableMemoryUnit::*;
import PMUTypes::*;
import PMUSpillPort::*;
`ifdef USE_CACHE_MEMORY
import ClientServer::*;
import CacheTypes::*;
import CacheImports::*;
`endif
import Configs::*;
import FIFOF::*;
import SpecialFIFOs::*;
import MemoryBackendIfc::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Reconfigurable_Any::*;
import InterconnectTypes::*;
import HandshakeTypes::*;
import HandshakeInput::*;
import HandshakeOutput::*;
import ConfigReg::*;
import Connectable::*;
import GetPut::*;
import Scheduler::*;
import SchedulerImport::*;
import IOPrefetchScheduler::*;
import FIFONto1::*;
// State typedef moved to Reconfigurable_Any.bsv

function ChannelMessage as_channel_message(ChannelMessageBits data);
    return unpack(data);
endfunction

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_RECONFIGURABLE_IO_3META_PMU 1
`define DEBUG_RECONFIGURABLE_IO_3META_PMU_DISPLAY(args) (`DEBUG_RECONFIGURABLE_IO_3META_PMU != 0 ? $display args : noAction)

typedef 5 NUM_STAGES;
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;

// Every IO read uses the same loader. Self walks immediately; dynamic starts
// wait for their compact trigger, independently of the older output context.
function Bool prefetchIORead(Maybe#(ReconfigurableIOUnitConfig) io);
    Bool yes=False;
    if (io matches tagged Valid .ic &&& normalizeAddressStreamCfg(ic) matches tagged Valid .c)
        yes = addressStreamReads(c);
`ifdef USE_CACHE_MEMORY
    yes=False;
`endif
    return yes;
endfunction

// Trace the configured pipeline's external inputs backwards. A Self reader
// can share this group with a later-arriving metadata/reference stream. An
// idle handshake is not evidence that such a stream has sent its End.
function Bit#(NUM_PORTS) ioPortMask(Vector#(NUM_PORTS, Maybe#(LocalPortID)) ports);
    Bit#(NUM_PORTS) mask=0;
    for(Integer i=0;i<valueOf(NUM_PORTS);i=i+1)
        if(ports[i] matches tagged Valid .p) mask[p]=1;
    return mask;
endfunction

function Bit#(NUM_PORTS) ioAuxiliaryInputs(ReconfigurableIO_3META_PMU_Config cfg);
    Bit#(NUM_PORTS) needed=0;
    for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1)
        if(isValid(cfg.targets[p])) needed[p]=1;
    Vector#(3,Maybe#(ReconfigurableMetaUnitConfig)) metas=newVector;
    metas[0]=cfg.mu3;metas[1]=cfg.mu2;metas[2]=cfg.mu1;
    for(Integer m=0;m<3;m=m+1)
        if(metas[m] matches tagged Valid .mc) begin
            match {.ins,.outs}=decodeMetaUnitIndices(mc);
            needed=(needed & ~ioPortMask(outs)) | ioPortMask(ins);
        end
    if(cfg.pmu1 matches tagged Valid .pc) begin
        Bit#(NUM_PORTS) ins=0;Bit#(NUM_PORTS) outs=0;
        case(pc) matches
            tagged Tag_Bufferize .b: begin
                ins[b.data_input_idx]=1;outs[b.data_output_idx]=1;
                if(!b.passthrough && b.repeat_cfg.count == 0) begin
                    if(b.token_input_idx matches tagged Valid .p) ins[p]=1;
                    if(b.token_output_idx matches tagged Valid .p) outs[p]=1;
                end
            end
            tagged Tag_Shuffle .s: begin
                ins[s.data_input_idx]=1;ins[s.index_input_idx]=1;
                outs[s.data_output_idx]=1;outs[s.index_output_idx]=1;
            end
            tagged Tag_RetileTranspose .rt: begin
                ins[rt.data_input_idx]=1;
                outs[rt.data_output_idx]=1;
            end
        endcase
        needed=(needed & ~outs) | ins;
    end
    if(cfg.io1 matches tagged Valid .ic) begin
        match {.triggers,.produced}=decodeIOUnitIndices(ic);
        // Trigger lifetime is owned by queued_io.issued; only other ingress
        // lanes need explicit End tracking in this execution pipeline.
        needed=needed & ~ioPortMask(produced) & ~ioPortMask(triggers);
    end
    return needed;
endfunction

// GetPortResponse and PublicOutputHandshake are defined in HandshakeTypes.

interface ReconfigurableIO_3META_PMU;
    interface PMUSpillEndpoint spill_port;
    // Memory attachment for hardware; define ADDRESS_STREAM_EXTERNAL_MEMORY
    // to use the same external connection in Bluesim. SYNTHESIS selects it.
    interface Get#(AddressRequest) memory_requests;
    interface Put#(Tile) memory_responses;
    method Action set_location(Location new_location);
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recvs;
    interface Vector#(NUM_PORTS, SendCommit#(DataWithPTarget)) sends;
    interface Vector#(NUM_PORTS, GetPortResponse) get_port_responses;
    interface Vector#(NUM_PORTS, PublicOutputHandshake) public_output_handshakes;
    interface Vector#(NUM_PORTS, Put#(RequestChannel)) scheduler_requests;
    method Action transport_idle(Bool idle);
    method Action context_transport_idle(Bool input_idle, Bool output_idle);

    method Action write_config(ReconfigurableIO_3META_PMU_Config cfg, Bool ready);
    method Action start();
    method Bool is_finished();

    (* always_ready *)
    method Bool offchip_read_credit_wanted();
    (* always_ready *)
    method Bit#(2) offchip_read_occ_tier();
`ifdef DAM_PHASED_READS
    method Bit#(8) offchip_read_phase;
    method Action offchip_read_grant_phase(Bit#(8) phase);
`endif
    (* always_ready *)
    method Bool offchip_write_credit_wanted();
    (* always_ready, always_enabled *)
    method Action offchip_read_credit_grant(Bool g);
    (* always_ready, always_enabled *)
    method Action offchip_write_credit_grant(Bool g);
    (* always_ready *)
    method Bool reconfig_applied();
endinterface

(* synthesize *)
module mkReconfigurableIO_3META_PMU#(Location location, Location memory_location, Bit#(4) neighbor_flags_bits)(ReconfigurableIO_3META_PMU);

    Reg#(Maybe#(Location)) relocated_location <- mkConfigReg(tagged Invalid);
    Reg#(Bool) location_locked <- mkReg(False);
    Location active_location = fromMaybe(location, relocated_location);

    let scheduler <- mkIOPMUScheduler(location);
    let input_scheduler <- mkIOPMUScheduler(location);
    Reg#(Maybe#(ReconfigurableIO_3META_PMU_Config)) input_pending <- mkReg(tagged Invalid);
    Reg#(Maybe#(StreamID)) input_owner <- mkReg(tagged Invalid);
    Reg#(PrefetchOrder) input_order <- mkReg(0);
    Reg#(Bool) input_prefetched <- mkReg(False);
    Reg#(Bool) input_active <- mkReg(False);
    Reg#(Bit#(NUM_PORTS)) input_auxiliary_mask <- mkReg(0);
    Vector#(NUM_PORTS,Reg#(Bool)) input_auxiliary_ended <- replicateM(mkReg(False));
    Reg#(Maybe#(LocalPortID)) input_trigger0 <- mkReg(tagged Invalid);
    Reg#(Maybe#(LocalPortID)) input_trigger1 <- mkReg(tagged Invalid);

    Wire#(Bool) oc_rd_grant_w <- mkDWire(False);
    Wire#(Bool) oc_wr_grant_w <- mkDWire(False);

    /****** Internal Pipeline ******/
    Vector#(TAdd#(NUM_STAGES, 1), Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits))) internal_fifos <- replicateM(replicateM(mkPipelineFIFOF));

    /****** IO Interfaces ******/
    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessageBits)) frominterconnect_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessageBits);
    // Requests merged in from the fabric ingress plus this group's own
    // scheduler-flushed requests, feeding each port's handshake.
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) handshake_input_fifos <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) input_fifos <- replicateM(mkPipelineFIFOF);
    // Keep the four ingress rules independent. Only scheduler control
    // traffic is arbitrated onto the scheduler's single request input.
    FIFO_Nto1_IFC#(NUM_PORTS, RequestChannel) scheduler_request_arbiter <- mkFairFIFO_Nto1;

    // Hybrid control enters the existing per-port arbiter independently of data.
    function Put#(RequestChannel) scheduler_request_port(Integer p);
        return interface Put;
            method Action put(RequestChannel request);
                scheduler_request_arbiter.inputs_fifo[p].enq(request);
            endmethod
        endinterface;
    endfunction

    function mkHandshakeTest(Integer i) = actionvalue
        let x <- mkInputHandshake(handshake_input_fifos[i], input_fifos[i], location);
        return x;
    endactionvalue;
    Vector#(NUM_PORTS, InputHandshake_IFC) input_handshakes <- genWithM(mkHandshakeTest);

    // Data into output: output_fifo -> output_units -> output_handshakes
    let output_fifo = internal_fifos[5];
    Vector#(NUM_PORTS, OutputHandshake_IFC) output_handshakes <- replicateM(mkOutputHandshake(location));

    // Default True keeps legacy callers unchanged. Hybrid wrappers include
    // bridge staging, remote arrival-close, and allocation cleanup here.
    Wire#(Bool) transport_idle_wire <- mkDWire(True);
    Wire#(Bool) input_transport_idle_wire <- mkDWire(True);
    rule drive_output_transport_idle;
        for (Integer p = 0; p < valueOf(NUM_PORTS); p = p + 1)
            output_handshakes[p].transport_idle(transport_idle_wire);
    endrule

    /****** Independent producer and execution contexts ******/
    Reg#(Vector#(NUM_PORTS, Maybe#(TargetLoc))) targets <- mkReg(replicate(tagged Invalid));
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);
    Reg#(Maybe#(GlobalPortID)) output_id <- mkReg(tagged Invalid);
    Reg#(Maybe#(ReconfigurableIO_3META_PMU_Config)) pending_config <- mkReg(tagged Invalid);
    Reg#(Bool) output_active <- mkReg(False);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(Bool) done_sent <- mkReg(True);
    Reg#(Bool) output_prefetched <- mkReg(False);
    Vector#(NUM_PORTS,Reg#(Bool)) output_auxiliary_pending <- replicateM(mkReg(False));
    Reg#(Bool) output_shared <- mkReg(False);
    Reg#(Bool) shared_output_closed <- mkReg(True);
    Reg#(LocalPortID) shared_output_port <- mkReg(0);
    Reg#(LocalPortID) replay_input_port <- mkReg(0);
    Reg#(UInt#(TLog#(MAX_STREAM_IDS_PER_TYPE))) output_order <- mkReg(0);
    PulseWire output_reconfiguring <- mkPulseWire;
    PulseWire reconfiguring <- mkPulseWire;
    PulseWire reconfig_applied_pulse <- mkPulseWire;
    Reg#(Bool) spill_completion <- mkReg(True);

    // The prefetch engine remains inside this IO group. The execution IO
    // path handles writes and literals; it has only a
    // compact eight-transfer window, not a second deep prefetch store.
    FIFOF#(ChannelMessageBits) load_output <- mkPipelineFIFOF;
    let queued_io <- mkQueuedIOPrefetch(load_output);
    let io1=queued_io.control;
    let execution_io <- mkReconfigurableIOUnitWithWindow(internal_fifos[0],internal_fifos[1],output_id,0,True);
    let mu1 <- mkReconfigurableMetaUnit(internal_fifos[2],internal_fifos[3],output_id,2);
    let mu2 <- mkReconfigurableMetaUnit(internal_fifos[3],internal_fifos[4],output_id,3);
    let mu3 <- mkReconfigurableMetaUnit(internal_fifos[4],internal_fifos[5],output_id,4);
    Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits)) pmu_inputs <- replicateM(mkPipelineFIFOF);
    let pmu1 <- mkMemoryUnitWithPoolPolicy(pmu_inputs,internal_fifos[2],output_id,
        unpack(zeroExtend(pack(memory_location.x))),
        unpack(zeroExtend(pack(memory_location.y))),1,unpack(neighbor_flags_bits),False);

    // One request port arbitrates the unified reader and the writer. Every
    // read response belongs to the unified loader; there is no legacy read
    // response path or duplicate response-ownership queue in regular-PMU mode.
    FIFOF#(AddressRequest) memory_request_queue <- mkSizedFIFOF(2);
    FIFOF#(Tile) response_stage <- mkPipelineFIFOF;
    rule queue_execution_request;
        let req <- execution_io.request.get;
        memory_request_queue.enq(req);
`ifndef USE_CACHE_MEMORY
        if (!req.write) $fatal(1,"Read escaped the unified IO loader");
`endif
    endrule
    Vector#(MAX_STREAM_IDS_PER_TYPE, Reg#(UInt#(32))) order_issued <- replicateM(mkReg(0));
    Reg#(UInt#(32)) pages_reserved <- mkReg(0);
    PulseWire pw_prefetch_issued <- mkPulseWire;
    Wire#(Bool) w_can_rewind_base <- mkDWire(False);
    Reg#(Bit#(MAX_STREAM_IDS_PER_TYPE)) issued_nonzero <- mkReg(0);
    Reg#(Bit#(MAX_STREAM_IDS_PER_TYPE)) issued_context_orders <- mkReg(0);
    // Existing PMU ring pages and payload SRAM. Only descriptors are queued.
    Reg#(Bit#(MAX_STREAM_IDS_PER_TYPE)) loaded_orders <- mkReg(0);
    Reg#(Bit#(MAX_STREAM_IDS_PER_TYPE)) non_prefetch_pending[2] <- mkCReg(2, 0);
    Vector#(NUM_PORTS, Reg#(Bool)) pmu_input_is_prefetch <- replicateM(mkReg(False));
    Reg#(Bool) shared_input_started <- mkReg(False);
    Reg#(Bool) shared_input_end_sent <- mkReg(False);
    Reg#(LocalPortID) shared_input_port <- mkReg(0);
    function Bool sharedEnd(ChannelMessageBits bits);
        ChannelMessage m=unpack(bits);
        return case(m.body) matches tagged Tag_EndToken: True; default: False; endcase;
    endfunction
    function Bool producer_drained() = !load_output.notEmpty;
    function Bool pmu_inputs_empty();
        Bool empty=True;
        for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1)
            empty=empty && !pmu_inputs[p].notEmpty;
        return empty;
    endfunction
    function Bool pmu_inputs_prefetch_empty();
        Bool empty=True;
        for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1)
            empty=empty && !(pmu_inputs[p].notEmpty && pmu_input_is_prefetch[p]);
        return empty;
    endfunction

    (* descending_urgency="queue_prefetch_request, queue_local_prefetch_reserve, queue_execution_request" *)
    rule queue_prefetch_request;
        let req <- io1.request.get;
        pmu1.fifo_context.reserve;
        pw_prefetch_issued.send();
        let current=queued_io.request_order;
        let prev=order_issued[current];
        if ((prev & fromInteger(valueOf(FRAMES_PER_SET) - 1)) == 0)
            pages_reserved <= pages_reserved + 1;
        order_issued[current] <= prev + 1;
        Bit#(MAX_STREAM_IDS_PER_TYPE) inz=issued_nonzero; inz[current]=1; issued_nonzero<=inz;
        Bit#(MAX_STREAM_IDS_PER_TYPE) ico=issued_context_orders; ico[current]=1; issued_context_orders<=ico;
        if (req.write) $fatal(1,"Prefetch descriptor attempted a write");
`ifdef RAMULATOR_IO
        UInt#(32) occ_live = pmu1.fifo_context.occupied_and_reserved;
        req.occ_tier = (occ_live < 64) ? 2'd0 : ((occ_live < 256) ? 2'd1 : ((occ_live < 512) ? 2'd2 : 2'd3));
`endif
        memory_request_queue.enq(req);
    endrule
    rule queue_local_prefetch_reserve;
        let current <- queued_io.local_issued.get;
        pmu1.fifo_context.reserve;
        pw_prefetch_issued.send();
        let prev=order_issued[current];
        if ((prev & fromInteger(valueOf(FRAMES_PER_SET) - 1)) == 0)
            pages_reserved <= pages_reserved + 1;
        order_issued[current] <= prev + 1;
        Bit#(MAX_STREAM_IDS_PER_TYPE) inz=issued_nonzero; inz[current]=1; issued_nonzero<=inz;
        Bit#(MAX_STREAM_IDS_PER_TYPE) ico=issued_context_orders; ico[current]=1; issued_context_orders<=ico;
    endrule
`ifdef USE_CACHE_MEMORY
    rule response_to_execution;
        execution_io.response.put(response_stage.first);response_stage.deq;
    endrule
`else
    rule response_to_prefetch;
        io1.response.put(response_stage.first);response_stage.deq;
    endrule
`endif

    rule prefetch_capacity;
        UInt#(32) local_pend = queued_io.local_issued_pending;
        UInt#(32) raw_room = pmu1.fifo_context.available;
        UInt#(32) room = raw_room > local_pend ? raw_room - local_pend : 0;
        UInt#(32) quota = zeroExtend(queued_io.request_quota);
        UInt#(32) live = pmu1.fifo_context.occupied_and_reserved + local_pend;
        PrefetchOrder req_ord = queued_io.request_order;
        // Per-order issued minus released for the active output context tracks
        // exact live + in-flight tiles for req_ord, preventing quota deadlock
        // when OOO streams hold >= quota tiles in PMU.
        UInt#(32) issued_req = order_issued[req_ord] + local_pend;
        UInt#(32) released_req = (output_active && output_prefetched && !shared_output_closed && req_ord == output_order)
            ? pmu1.fifo_context.output_released : 0;
        UInt#(32) own_exact = issued_req > released_req ? issued_req - released_req : 0;
        UInt#(32) own = min(live, own_exact);
        Bit#(MAX_STREAM_IDS_PER_TYPE) active_ctx_mask = loaded_orders | issued_context_orders | queued_io.empty_pending_orders;
        UInt#(32) active_ctx_cnt = zeroExtend(countOnes(active_ctx_mask)) + local_pend;
        UInt#(32) max_ctxs = fromInteger(valueOf(MAX_FIFO_CONTEXTS));
        Bool is_new_ctx = (active_ctx_mask[req_ord] == 0);
        // Reserve at least 1 context slot for triggerOrder so OOO streams
        // cannot fill all MAX_FIFO_CONTEXTS slots and starve/fatal triggerOrder.
        Bool ctx_limit_hit = is_new_ctx && (queued_io.request_is_ooo
            ? (active_ctx_cnt + 1 >= max_ctxs)
            : (active_ctx_cnt >= max_ctxs));
        Bool non_prefetch_exec = output_active && !output_prefetched;
        Bit#(MAX_STREAM_IDS_PER_TYPE) npp_cur = non_prefetch_pending[0];
        PrefetchOrder earliest_non_prefetch = 0;
        for (Integer o = valueOf(MAX_STREAM_IDS_PER_TYPE) - 1; o >= 0; o = o - 1) begin
            if (npp_cur[o] == 1)
                earliest_non_prefetch = fromInteger(o);
        end
        Bool non_prefetch_ahead = non_prefetch_exec || (npp_cur != 0 && earliest_non_prefetch < req_ord);
        Bool is_speculative = queued_io.request_is_ooo || non_prefetch_ahead;
        UInt#(32) pages_alloc = pmu1.fifo_context.pages_allocated;
        UInt#(32) pages_used = pages_reserved + local_pend;
        UInt#(32) free_pages = (pages_alloc > pages_used) ? (pages_alloc - pages_used) : 0;
        UInt#(32) ord_mod = order_issued[req_ord] & fromInteger(valueOf(FRAMES_PER_SET) - 1);
        UInt#(32) rem_in_cur_page = (ord_mod == 0) ? 0 : (fromInteger(valueOf(FRAMES_PER_SET)) - ord_mod);
        UInt#(32) rem_safe = (rem_in_cur_page > local_pend) ? (rem_in_cur_page - local_pend) : 0;
        UInt#(32) page_room = rem_safe + free_pages * fromInteger(valueOf(FRAMES_PER_SET));
        room = min(room, page_room);
        if(ctx_limit_hit || pmu1.fifo_context.ooo_drop_pending) begin
            room = 0;
        end else if(is_speculative) begin
            case(queued_io.request_ooo_quota) matches
                tagged Invalid: room = 0;
                tagged Valid .oq: begin
                    if(oq != 0) begin
                        UInt#(32) oq32 = zeroExtend(oq);
                        room = min(room, own < oq32 ? oq32 - own : 0);
                    end else if(quota != 0) begin
                        // Valid 0: inherit in-order prefetch_quota policy.
                        room = min(room, own < quota ? quota - own : 0);
                    end
                end
            endcase
        end else begin
            if(quota != 0) room = min(room, own < quota ? quota - own : 0);
        end
        queued_io.storage_space(room);
        queued_io.trigger_ctx_room(active_ctx_mask[queued_io.trigger_order] == 1 || active_ctx_cnt < max_ctxs);
        Bool want_reservation = queued_io.has_unissued
            && (!is_speculative || (isValid(queued_io.request_ooo_quota) && !ctx_limit_hit));
        pmu1.fifo_context.reservation_demand(want_reservation);
        pmu1.fifo_context.in_order_demand(queued_io.in_order_ready && !non_prefetch_ahead);
        pmu1.fifo_context.ooo_victim(non_prefetch_exec
            ? queued_io.highest_loaded_sid_after(output_order, loaded_orders & issued_nonzero)
            : (non_prefetch_ahead
                ? queued_io.highest_loaded_sid_after(earliest_non_prefetch, loaded_orders & issued_nonzero)
                : queued_io.last_ooo_sid));
        w_can_rewind_base <= queued_io.can_rewind && producer_drained() && pmu_inputs_prefetch_empty();
    endrule

    rule drive_can_rewind;
        pmu1.fifo_context.set_can_rewind(w_can_rewind_base && !pw_prefetch_issued && !queued_io.local_issued_now);
    endrule

    Reg#(Bool) ooo_tail_drop_inited <- mkConfigReg(False);
    rule init_ooo_tail_drop (!ooo_tail_drop_inited);
        Bool en = True;
`ifdef NO_OOO_TAIL_DROP
        en = False;
`else
`ifndef SYNTHESIS
        Bool disable_arg <- $test$plusargs("no-ooo-tail-drop");
        if (disable_arg) en = False;
`endif
`endif
        pmu1.fifo_context.set_ooo_tail_drop(en);
        ooo_tail_drop_inited <= True;
    endrule
    (* descending_urgency = "drop_ooo_tail_on_pressure, queue_prefetch_request" *)
    rule drop_ooo_tail_on_pressure (ooo_tail_drop_inited && queued_io.can_rewind && producer_drained() && pmu_inputs_prefetch_empty());
        let dropped <- pmu1.fifo_context.drop_ooo_tail_page();
        if (tpl_2(dropped) != 0) begin
            let rewound <- queued_io.rewind_sid(tpl_1(dropped), tpl_2(dropped));
            if (rewound matches tagged Valid .ro) begin
                UInt#(32) prev = order_issued[ro];
                UInt#(32) drop32 = zeroExtend(tpl_2(dropped));
                UInt#(32) next_issued = prev > drop32 ? prev - drop32 : 0;
                order_issued[ro] <= next_issued;
                if (next_issued == 0) begin
                    Bit#(MAX_STREAM_IDS_PER_TYPE) inz = issued_nonzero;
                    inz[ro] = 0;
                    issued_nonzero <= inz;
                end
            end
        end
    endrule

`ifdef IO_ASYNC_DIAGNOSTICS
    Reg#(Maybe#(Bit#(256))) diag_previous_group <- mkReg(tagged Invalid);
    rule diagnostic_group_state (isValid(id) || isValid(output_id));
        Bit#(256) state=zeroExtend(pack(tuple8(id,output_id,shared_input_started,!io1.all_outputs_end_token_dequeued,
            shared_input_started,pmu1.fifo_context.occupied_and_reserved,pmu1.fifo_context.input_closed,
            tuple4(output_active,output_prefetched,io1.offchip_read_credit_wanted,oc_rd_grant_w))));
        if(diag_previous_group != tagged Valid state) begin
            let t <- $time;
            $display("ASYNC_GROUP cc=%0d x=%0d y=%0d load_sid=%0d out_sid=%0d active=%0d pending=%0d started=%0d occupied=%0d closed=%0d out_active=%0d out_prefetched=%0d want=%0d grant=%0d",
                t/10,active_location.x,active_location.y,fromMaybe(unpack(0),id).sid.id,
                fromMaybe(unpack(0),output_id).sid.id,pack(shared_input_started),pack(!io1.all_outputs_end_token_dequeued),
                pack(shared_input_started),pmu1.fifo_context.occupied_and_reserved,pack(pmu1.fifo_context.input_closed),
                pack(output_active),pack(output_prefetched),pack(io1.offchip_read_credit_wanted),pack(oc_rd_grant_w));
            diag_previous_group <= tagged Valid state;
        end
    endrule
`endif
    // Store ownership follows returned-stream descriptors, not the newest
    // request phase. Starting the next address walk never touches this state.
    rule start_prefetch (!shared_input_started);
        let d <- queued_io.store_context.get;
        LocalPortID port=0;
        if(d.stream.direction matches tagged Read .r) port=r.output_idx;
        pmu1.fifo_context.configure_input(GlobalPortID{sid:d.sid,pid:zeroExtend(port)});
        Bit#(MAX_STREAM_IDS_PER_TYPE) lo=loaded_orders;lo[d.order]=1;loaded_orders<=lo;
        id<=tagged Valid GlobalPortID{sid:d.sid,pid:0};
        shared_input_port<=port;shared_input_started<=True;shared_input_end_sent<=False;
`ifdef IO_PMU_TRACE
        let ticks<-$time;
        $display("DB_STATE cycle=%0d config=%0d event=input_config",ticks/10,d.sid.id);
`endif
    endrule
    rule switch_prefetch (shared_input_started && !shared_input_end_sent && pmu_inputs_prefetch_empty()
        && load_output.notEmpty && isValid(id)
        && as_channel_message(load_output.first).id.sid != fromMaybe(?,id).sid);
        let d <- queued_io.store_context.get;
        LocalPortID port=0;
        if(d.stream.direction matches tagged Read .r) port=r.output_idx;
        pmu1.fifo_context.configure_input(GlobalPortID{sid:d.sid,pid:zeroExtend(port)});
        Bit#(MAX_STREAM_IDS_PER_TYPE) lo=loaded_orders;lo[d.order]=1;loaded_orders<=lo;
        id<=tagged Valid GlobalPortID{sid:d.sid,pid:0};
        shared_input_port<=port;
`ifdef IO_PMU_TRACE
        let ticks<-$time;
        $display("DB_STATE cycle=%0d config=%0d event=input_switch",ticks/10,d.sid.id);
`endif
    endrule
    for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1) begin
        rule shared_store (shared_input_started && !shared_input_end_sent && shared_input_port==fromInteger(p)
            && as_channel_message(load_output.first).id.sid==fromMaybe(?,id).sid);
            ChannelMessage cm=unpack(load_output.first);
            pmu_inputs[p].enq(load_output.first);load_output.deq;
            pmu_input_is_prefetch[p]<=True;
            if(sharedEnd(pack(cm))) shared_input_end_sent<=True;
        endrule
        // Network traffic always belongs to the execution context. It never
        // traverses the future prefetch context's IO input or selected lane.
        rule execution_to_pmu (output_active && !output_shared && !output_reconfiguring);
            pmu_inputs[p].enq(internal_fifos[1][p].first);
            internal_fifos[1][p].deq;
            pmu_input_is_prefetch[p]<=False;
        endrule
        rule execution_bypass (output_active && output_shared && !output_reconfiguring);
            internal_fifos[2][p].enq(internal_fifos[1][p].first);
            internal_fifos[1][p].deq;
        endrule
    end
    rule retire_stored_output (output_active && output_prefetched && !shared_output_closed
        && loaded_orders[output_order]==1 && pmu1.fifo_context.output_closed);
        Bit#(MAX_STREAM_IDS_PER_TYPE) lo=loaded_orders;lo[output_order]=0;loaded_orders<=lo;
        Bit#(MAX_STREAM_IDS_PER_TYPE) ico=issued_context_orders;ico[output_order]=0;issued_context_orders<=ico;
        Bit#(MAX_STREAM_IDS_PER_TYPE) inz=issued_nonzero;inz[output_order]=0;issued_nonzero<=inz;
        order_issued[output_order] <= 0;
        shared_output_closed<=True;
    endrule
    rule finish_prefetch (shared_input_started && shared_input_end_sent && pmu1.fifo_context.input_closed);
        shared_input_started<=False;
`ifdef IO_PMU_TRACE
        let ticks<-$time;
        $display("DB_STATE cycle=%0d config=%0d event=input_closed",ticks/10,fromMaybe(?,id).sid.id);
`endif
    endrule

    // Earlier execution work wins contention inside this physical IO group.
    // The chiplet's existing phase-aware arbiter remains above this port.
`ifdef DAM_PHASED_READS
    Wire#(Bit#(8)) oc_grant_phase <- mkDWire('1);
    Reg#(Bit#(8)) rg_oc_rd_phase[2] <- mkCReg(2, '1);
`endif
    rule drive_io1_credit_grants;
        Bool pmu_read=pmu1.offchip_read_credit_wanted;
        `ifdef USE_CACHE_MEMORY
        Bool exec_read=execution_io.offchip_read_credit_wanted;
`else
        Bool exec_read=False;
`endif
`ifdef DAM_PHASED_READS
        // The returned tag belongs to the request sampled by the chiplet hub.
        // An execution context and a future load context can have different
        // phases; never tag both with the execution SID/order.
        // A returned grant answers an older sampled demand. Current demand may
        // already be deasserted to reserve room for this in-flight grant.
        // The issue engine still checks descriptor phase and actual capacity.
        // Phase 255 is the no-reader sentinel and must leave PMU reloads eligible.
        Bool load_matches=io1.read_credit_phase!='1 && io1.read_credit_phase==oc_grant_phase;
        exec_read=exec_read && execution_io.read_credit_phase==oc_grant_phase;
        pmu_read=pmu_read && (oc_grant_phase==0 || oc_grant_phase=='1);
        io1.read_credit_grant_phase(oc_grant_phase);
        execution_io.read_credit_grant_phase(oc_grant_phase);
`endif
        Bool pmu_write=pmu1.offchip_write_credit_wanted;
        pmu1.offchip_read_credit_grant(oc_rd_grant_w && pmu_read);
        execution_io.offchip_read_credit_grant(oc_rd_grant_w && !pmu_read && exec_read);
`ifdef DAM_PHASED_READS
        io1.offchip_read_credit_grant(oc_rd_grant_w && !pmu_read && !exec_read && load_matches);
`else
        io1.offchip_read_credit_grant(oc_rd_grant_w && !pmu_read && !exec_read);
`endif
        pmu1.offchip_write_credit_grant(oc_wr_grant_w && pmu_write);
        execution_io.offchip_write_credit_grant(oc_wr_grant_w && !pmu_write);
        io1.offchip_write_credit_grant(False);
    endrule
    Reg#(Bool) rg_oc_rd_want[2]<-mkCReg(2,False);
    Reg#(Bool) rg_oc_wr_want[2]<-mkCReg(2,False);
    Reg#(Bit#(2)) rg_oc_rd_tier[2]<-mkCReg(2,0);
    (* preempts="start_prefetch, snapshot_credit_wants" *)
    rule snapshot_credit_wants;
`ifdef DAM_PHASED_READS
        Bit#(8) phase='1;
        if (pmu1.offchip_read_credit_wanted) begin
            phase=0;
        end else begin
            if (io1.offchip_read_credit_wanted) phase=io1.read_credit_phase;
            if (execution_io.offchip_read_credit_wanted && execution_io.read_credit_phase<phase)
                phase=execution_io.read_credit_phase;
        end
        rg_oc_rd_phase[1]<=phase;
`endif
        rg_oc_rd_want[1]<=io1.offchip_read_credit_wanted || execution_io.offchip_read_credit_wanted || pmu1.offchip_read_credit_wanted;
        rg_oc_wr_want[1]<=execution_io.offchip_write_credit_wanted || pmu1.offchip_write_credit_wanted;
        UInt#(32) snap_occ=pmu1.fifo_context.occupied_and_reserved;
        rg_oc_rd_tier[1]<=(snap_occ<64) ? 2'd0 : ((snap_occ<256) ? 2'd1 : ((snap_occ<512) ? 2'd2 : 2'd3));
    endrule
    function Bool execution_drained();
        Bool empty=True;
        for(Integer stage=0;stage<=valueOf(NUM_STAGES);stage=stage+1)
            for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1)
                empty=empty && !internal_fifos[stage][p].notEmpty;
        for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1) begin
            empty=empty && (output_shared || !pmu_inputs[p].notEmpty || pmu_input_is_prefetch[p]);
            if(!output_prefetched) empty=empty && !input_fifos[p].notEmpty
                && input_handshakes[p].ready_for_new_data && !input_handshakes[p].has_response;
        end
        return empty;
    endfunction
    // Bypassed lanes have no operator tracking their End. Keep their output
    // context alive even when all instantiated operators already report done.
    Bool output_auxiliary_closed=True;
    for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1)
        output_auxiliary_closed=output_auxiliary_closed && !output_auxiliary_pending[p];
    Bool output_complete=output_auxiliary_closed && pmu1.all_outputs_end_token_dequeued
        && (!output_prefetched || shared_output_closed)
        && execution_io.all_outputs_end_token_dequeued
        && mu1.all_outputs_end_token_dequeued && mu2.all_outputs_end_token_dequeued && mu3.all_outputs_end_token_dequeued;
    rule sample_spill_completion (spill_completion!=output_complete);
        spill_completion<=output_complete;
    endrule
    rule retire_output (output_active && output_prefetched && output_complete && execution_drained()
        && transport_idle_wire);
        scheduler.put_done; output_active<=False;done_sent<=True;
`ifdef IO_PMU_TRACE
        let ticks<-$time;
        $display("DB_STATE cycle=%0d config=%0d event=output_retired",ticks/10,fromMaybe(?,output_id).sid.id);
`endif
    endrule

    function RecvCommit#(t) get_recv(RecvCommitToFIFOF#(t) x) = x.recv;
    function SendCommit#(DataWithPTarget) get_send(OutputHandshake_IFC x) = x.snd;
    function PublicOutputHandshake get_public_output_handshake(OutputHandshake_IFC x) = interface PublicOutputHandshake;
        method Action put_response(ResponseChannel response) = x.put_response(response);
        method ActionValue#(RequestChannel) get_next_request_to_scheduler() = x.get_next_request_to_scheduler();
        method Bool has_next_request_to_scheduler() = x.has_next_request_to_scheduler();
    endinterface;

    function GetPortResponse mkGetPortResponse(Integer i);
        return interface GetPortResponse;
            method ActionValue#(ResponseChannel) get_port_response();
                let f <- input_handshakes[i].get_response();
                return f;
            endmethod

            method Bool has_port_response() = input_handshakes[i].has_response();
        endinterface;
    endfunction

    function Bool is_scheduler_request(ChannelMessageBits raw);
        ChannelMessage cm = unpack(raw);
        case (cm.body) matches
            tagged Tag_Request ._: return True;
            tagged Tag_Terminate ._: return True;
            default: return False;
        endcase
    endfunction

    // Delivering a scheduler-flushed request to its port is split into two
    // rules (detect, then consume) rather than one: bsc's synthesis boundary
    // for the embedded scheduler marks delivery_port() (a peek) and
    // get_delivery() (the matching pop) as conflicting when both are called
    // from a single rule -- even though the call to get_delivery() is
    // guarded exactly on delivery_port() having matched, bsc's method-level
    // conflict check for a submodule instance does not treat that as proof
    // of safety. Caching the peeked port in a register and consuming it from
    // a separate rule one (or more) cycles later avoids ever calling both
    // methods in the same atomic action; delivery_port()'s value is stable
    // across cycles because the scheduler doesn't move its delivery_fifo
    // head until get_delivery() actually pops it.
    Reg#(Maybe#(PortID)) pending_delivery <- mkReg(tagged Invalid);

    rule detect_delivery if (!isValid(pending_delivery));
`ifndef SYNTHESIS
        // consume_delivery/consume_delivery_1/2/3 below hardcode ports
        // 0/1/2/3 literally (required so descending_urgency can name each
        // sibling rule statically) -- if NUM_PORTS ever grew past 4, ports
        // 4+ would silently never receive scheduler deliveries. This has no
        // real compile-time BSV static-assertion equivalent in use anywhere
        // in this repo (grepped for staticAssert/similar -- none), so this
        // is the earliest runtime check available: it fires on the very
        // first detect_delivery invocation in simulation, well before any
        // traffic could be lost to it.
        if (valueOf(NUM_PORTS) != 4)
            $display("FATAL: consume_delivery_0..3 hardcode NUM_PORTS==4, but NUM_PORTS=%0d", valueOf(NUM_PORTS));
`endif
        if (input_scheduler.delivery_port() matches tagged Valid .p)
            pending_delivery <= tagged Valid p;
    endrule

    // Per port, in priority order:
    //  1. a Tag_Request/Tag_Terminate arriving from the fabric on this same
    //     port -- feed it to the embedded scheduler instead of the
    //     handshake (it decides when to (re)configure and, later, feeds
    //     detect_delivery/consume_delivery below once this resource is
    //     configured for the right SID).
    //  2. plain data -- pass through to this port's handshake untouched.
    // Tag_Request/Tag_Terminate ride the ordinary per-port fabric ingress
    // (same as data) rather than a privileged VC (see vc_data_is_privileged
    // in VCInterconnect.bsv) -- HandshakeFabricBridge addresses them
    // directly to this group's own location, see Task 6. This is about
    // *routing*, not backpressure isolation: a request is only ever
    // reachable after every data flit ahead of it on the same port has been
    // forwarded. Under a well-formed handshake a request always precedes
    // its own data, but there is no structural defense against a
    // stuck/unmatched data flit blocking a request behind it. See
    // docs/superpowers/plans/2026-08-11-decentralized-group-scheduler-phase1.md's
    // "Known limitations, accepted for now" section (limitation 3) for the
    // planned follow-up.
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        // Explicitly guarded on notEmpty (rather than an unconditional rule
        // whose body no-ops when empty): an unconditional rule's CAN_FIRE is
        // always True, and since it shares handshake_input_fifos[i] with
        // consume_delivery, bsc's static conflict resolution picks it as the
        // "blocking" rule every cycle -- starving consume_delivery forever
        // even when this rule has nothing to do. Gating on notEmpty lets bsc
        // see this rule genuinely cannot fire when idle, freeing the cycle
        // for consume_delivery.
        rule merge_port_input if (frominterconnect_fifof[i].fifof.notEmpty);
            if (is_scheduler_request(frominterconnect_fifof[i].fifof.first)) begin
                let raw = frominterconnect_fifof[i].fifof.first;
                ChannelMessage cm = unpack(raw);
                case (cm.body) matches
                    tagged Tag_Request .r: scheduler_request_arbiter.inputs_fifo[i].enq(tagged Tag_Request RequestType {
                        request_id: cm.id, location: r.location, ctr: r.ctr,
                        requester_port: r.requester_port, target_location: r.target_location });
                    tagged Tag_Terminate .r: scheduler_request_arbiter.inputs_fifo[i].enq(tagged Tag_Terminate RequestType {
                        request_id: cm.id, location: r.location, ctr: r.ctr,
                        requester_port: r.requester_port, target_location: r.target_location });
                endcase
                frominterconnect_fifof[i].fifof.deq;
            end else if (handshake_input_fifos[i].notFull) begin
                handshake_input_fifos[i].enq(frominterconnect_fifof[i].fifof.first);
                frominterconnect_fifof[i].fifof.deq;
            end
        endrule
    end

    rule forward_scheduler_request if (scheduler_request_arbiter.out.notEmpty);
        scheduler.put_request(scheduler_request_arbiter.out.first);
        input_scheduler.put_request(scheduler_request_arbiter.out.first);
        scheduler_request_arbiter.out.deq;
    endrule

    // Consuming a scheduler-flushed delivery is done via one rule *per
    // port*, each gated on a statically-known port index (mirroring
    // merge_port_input's own per-port structure) -- NOT a single rule that
    // dynamically selects among handshake_input_fifos[0..3] at runtime based
    // on the delivered port. A single dynamically-indexed rule was tried
    // first (using a `case` on the runtime port value for both the notFull
    // check and the dispatch enq) and both compiled -- per the generated
    // .sched file -- to a condition requiring *all four* ports'
    // handshake_input_fifos to be simultaneously not-full, not just the
    // delivery's own target: bsc's derivation of a single rule's overall
    // firing condition, when it contains a call to an action method with an
    // implicit guard (enq requires notFull) selected by a *runtime* index,
    // does not derive the "only the selected index's guard matters"
    // implication the way it does for a call gated by a *static* (per
    // generated rule instance) index. That silently starved the whole
    // mechanism whenever any single one of the *other* three ports'
    // handshake_input_fifos happened to be full for any legitimate reason
    // (confirmed with a dedicated test driving sustained plain-data traffic
    // into a non-target port, which fills that port's FIFO and leaves it
    // full since nothing ever drains data delivered to a port with no open
    // channel) -- every earlier test scenario left the other three ports'
    // FIFOs trivially empty, which is what masked the bug until now.
    //
    // Splitting into one rule per statically-known port index, exactly like
    // merge_port_input, sidesteps the issue entirely: each generated rule
    // only ever references its own fixed handshake_input_fifos[i], so there
    // is no dynamic index for bsc to (mis)handle.
    //
    // Each rule's dispatch loop only ever touches its own port's
    // handshake_input_fifos[i], so it only genuinely conflicts with that
    // same port's merge_port_input instance -- not the other three ports'.
    // Force the intended priority explicitly: a scheduler hand-off (a rare,
    // one-shot event per dispatched slot) must always beat plain data
    // passthrough on the same port. This is safe -- delaying that port's
    // data by a cycle when both want to fire the same cycle is harmless
    // (FIFOF backpressure, no data loss).
    // (Defined after the merge_port_input loop: like preempts, bsc requires
    // rules named in a descending_urgency pragma -- other than the one it
    // annotates -- to already be textually defined.)
    function Action consume_delivery_action(Integer i) = action
        let d <- input_scheduler.get_delivery();
`ifndef SYNTHESIS
        if (tpl_1(d) != fromInteger(i))
            $display("FATAL: consume_delivery_action port mismatch: expected %0d, got delivery for port %0d", i, tpl_1(d));
`endif
        RequestType rq = tpl_2(d);
        ChannelMessage cm = ChannelMessage {
            body: tagged Tag_Request ChannelMessageRequestType {
                location: rq.location, ctr: rq.ctr,
                requester_port: rq.requester_port, target_location: rq.target_location },
            id: rq.request_id };
        handshake_input_fifos[i].enq(pack(cm));
        pending_delivery <= tagged Invalid;
    endaction;

    (* descending_urgency = "consume_delivery, merge_port_input" *)
    rule consume_delivery if (pending_delivery matches tagged Valid .p &&& p == 0
            &&& handshake_input_fifos[0].notFull);
        consume_delivery_action(0);
    endrule

    (* descending_urgency = "consume_delivery_1, merge_port_input_1" *)
    rule consume_delivery_1 if (pending_delivery matches tagged Valid .p &&& p == 1
            &&& handshake_input_fifos[1].notFull);
        consume_delivery_action(1);
    endrule

    (* descending_urgency = "consume_delivery_2, merge_port_input_2" *)
    rule consume_delivery_2 if (pending_delivery matches tagged Valid .p &&& p == 2
            &&& handshake_input_fifos[2].notFull);
        consume_delivery_action(2);
    endrule

    (* descending_urgency = "consume_delivery_3, merge_port_input_3" *)
    rule consume_delivery_3 if (pending_delivery matches tagged Valid .p &&& p == 3
            &&& handshake_input_fifos[3].notFull);
        consume_delivery_action(3);
    endrule

    for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1) begin
        rule forward_trigger0 (input_active && input_prefetched && input_fifos[p].notEmpty
            && queued_io.trigger_owner==input_owner && queued_io.trigger_port0==tagged Valid fromInteger(p));
            queued_io.triggers[0].put(input_fifos[p].first);input_fifos[p].deq;
        endrule
        rule forward_trigger1 (input_active && input_prefetched && input_fifos[p].notEmpty
            && queued_io.trigger_owner==input_owner && queued_io.trigger_port1==tagged Valid fromInteger(p));
            queued_io.triggers[1].put(input_fifos[p].first);input_fifos[p].deq;
        endrule
        // Only the trigger lanes belong to the address walker. Auxiliary PMU
        // references and metadata still follow the ordinary execution pipeline.
        rule forward_execution_input (!reconfiguring && input_active
            && (!input_prefetched || (input_trigger0!=tagged Valid fromInteger(p)
                && input_trigger1!=tagged Valid fromInteger(p)))
            && output_active && input_owner==tagged Valid fromMaybe(?,output_id).sid);
            ChannelMessage cm=unpack(input_fifos[p].first);
            if(cm.body==tagged Tag_EndToken) begin
                input_auxiliary_ended[p]<=True;
                output_auxiliary_pending[p]<=False;
            end
            internal_fifos[0][p].enq(input_fifos[p].first);input_fifos[p].deq;
        endrule
    end

    function Bool inputDrained();
        Bool empty=True;
        for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1)
            empty=empty && !input_fifos[p].notEmpty && input_handshakes[p].ready_for_new_data
                && !input_handshakes[p].has_response;
        return empty;
    endfunction
    rule discard_output_delivery;
        let ignored<-scheduler.get_delivery;
    endrule
    rule fetch_input (!input_active && !isValid(input_pending));
        let cfg<-input_scheduler.next_config.get;input_pending<=tagged Valid cfg;
    endrule
    rule activate_input (!input_active && input_transport_idle_wire && inputDrained()
                         &&& input_pending matches tagged Valid .cfg);
        for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1)
            input_handshakes[p].reconfigure(GlobalPortID{sid:cfg.id,pid:fromInteger(p)});
        input_owner<=tagged Valid cfg.id;input_order<=zeroExtend(cfg.order_index);
        input_prefetched<=prefetchIORead(cfg.io1);input_active<=True;input_pending<=tagged Invalid;
        input_auxiliary_mask<=ioAuxiliaryInputs(cfg);
        for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1) input_auxiliary_ended[p]<=False;
        Maybe#(LocalPortID) trigger0=tagged Invalid;
        Maybe#(LocalPortID) trigger1=tagged Invalid;
        if(cfg.io1 matches tagged Valid .ic &&& normalizeAddressStreamCfg(ic) matches tagged Valid .stream)
            case(stream.start) matches
                tagged Pulse .p:trigger0=tagged Valid p.input_idx;
                tagged IndexedPulse .p:trigger0=tagged Valid p.input_idx;
                tagged Address .p:trigger0=tagged Valid p.input_idx;
                tagged IndexedRange .k:begin trigger0=tagged Valid k.idx_in_idx;trigger1=tagged Valid k.len_in_idx;end
                default:noAction;
            endcase
        input_trigger0<=trigger0;input_trigger1<=trigger1;
    endrule
    // Network-fed contexts share the execution pipeline. Retire both sides at
    // the same output-transport boundary: otherwise B can open its input while
    // A still owns the output, making A wait on B's live input connection and
    // B wait on A's execution context. Off-chip prefetch keeps its independent
    // input-End retirement and can continue filling the same PMU SRAM.
    Bool auxiliary_inputs_closed=True;
    for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1)
        auxiliary_inputs_closed=auxiliary_inputs_closed && (input_auxiliary_mask[p]==0 || input_auxiliary_ended[p]);
    rule retire_input (input_active && input_prefetched && input_transport_idle_wire && inputDrained()
        && queued_io.issued(input_order) && auxiliary_inputs_closed);
        input_scheduler.put_done;input_active<=False;
    endrule
    rule retire_non_prefetch (output_active && !output_prefetched && input_active && !input_prefetched
        && input_owner==tagged Valid fromMaybe(?,output_id).sid
        && output_complete && execution_drained() && inputDrained()
        && transport_idle_wire && input_transport_idle_wire);
        scheduler.put_done; input_scheduler.put_done;
        output_active<=False; input_active<=False; done_sent<=True;
        Bit#(MAX_STREAM_IDS_PER_TYPE) npp = non_prefetch_pending[0];
        npp[output_order] = 0;
        non_prefetch_pending[0] <= npp;
`ifdef IO_PMU_TRACE
        let ticks<-$time;
        $display("DB_STATE cycle=%0d config=%0d event=output_retired",ticks/10,fromMaybe(?,output_id).sid.id);
`endif
    endrule

    // Ensure block tokens have priority over regular data messages
    rule attach_out if (!output_reconfiguring && output_active && isValid(output_id));
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (output_fifo[i].notEmpty &&& targets[i] matches tagged Valid .tgt) begin
                ChannelMessage out_cm = unpack(output_fifo[i].first);
                if (out_cm.body matches tagged Tag_Data .data &&& out_cm.id.sid == output_id.Valid.sid) begin
                    let element = pack(ChannelMessage { body: tagged Tag_Data data, id: tgt.gpid });
                    output_handshakes[i].rcv.datain(element);
                end else if (out_cm.body matches tagged Tag_EndToken) begin
                    output_handshakes[i].rcv.datain(pack(ChannelMessage { body: tagged Tag_EndToken, id: tgt.gpid }));
                end
            end
        end
    endrule

    // Drop messages once the output unit has acknowledged them (its recv.accept
    // goes high in the same cycle that send.ack is called downstream).
    // Also drain output FIFOs for ports whose target is Invalid (no downstream consumer).
    // Also drain stale messages that attach_out cannot process (wrong SID, wrong
    // message type, wrong pipeline stage) to prevent permanent pipeline blockage.
    rule accept_deq;
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (output_handshakes[i].rcv.accept()) begin
                if (output_fifo[i].notEmpty) begin
                    output_fifo[i].deq;
                end else begin
                    `DEBUG_RECONFIGURABLE_IO_3META_PMU_DISPLAY(("FATAL: Output fifo is empty, but it should not be"));
                end
            end else if (!isValid(targets[i]) && output_fifo[i].notEmpty) begin
                output_fifo[i].deq;
            end else if (output_fifo[i].notEmpty &&& isValid(output_id)) begin
                ChannelMessage out_cm = unpack(output_fifo[i].first);
                case (out_cm.body) matches
                    tagged Tag_Data .data:
                        if (out_cm.id.sid != output_id.Valid.sid)
                            output_fifo[i].deq;
                    // attach_out always processes Tag_EndToken (no sid gate,
                    // unlike Tag_Data) -- it is never "stale/unprocessable",
                    // so don't drain it here. Draining it before the real
                    // output_handshakes[i].rcv.accept() fires would pop it
                    // out of output_fifo after only a single datain() call,
                    // and since output_handshakes[i].rcv's input_wire is a
                    // DWire that must be held/re-presented every cycle until
                    // genuinely accepted, the end token would never be
                    // re-offered and could be silently lost.
                    tagged Tag_EndToken: noAction;
                    default: output_fifo[i].deq;
                endcase
            end
        end
    endrule

    rule fetch_execution (!output_active && !isValid(pending_config));
        let cfg<-scheduler.next_config.get;
        pending_config<=tagged Valid cfg;
    endrule
    (* preempts="activate_output_context, (sample_spill_completion, snapshot_credit_wants, attach_out, accept_deq)" *)
    rule activate_output_context (!output_active && transport_idle_wire &&& pending_config matches tagged Valid .cfg
        &&& (!prefetchIORead(cfg.io1) || loaded_orders[cfg.order_index]==1));
        Bool prefetched=prefetchIORead(cfg.io1);
        LocalPortID ring_out=0;
        LocalPortID replay_in=0;
        if(cfg.io1 matches tagged Valid .ic &&& normalizeAddressStreamCfg(ic) matches tagged Valid .c
           &&& c.direction matches tagged Read .r) begin
            ring_out=r.output_idx; replay_in=r.output_idx;
        end
        Bool pmu_consumes_io=False;
        Bool pmu_passthrough=False;
        if(cfg.pmu1 matches tagged Valid .pc) begin
            case(pc) matches
                tagged Tag_Bufferize .b: begin
                    pmu_consumes_io = (zeroExtend(b.data_input_idx) == ring_out);
                    pmu_passthrough = pmu_consumes_io && b.passthrough;
                end
                tagged Tag_Shuffle .s: begin
                    pmu_consumes_io = (zeroExtend(s.data_input_idx) == ring_out);
                end
                default: pmu_consumes_io = False;
            endcase
        end
        Bool replay = prefetched && pmu_consumes_io && !pmu_passthrough;
        Bool skip_pmu_cfg = !isValid(cfg.pmu1) || (prefetched && pmu_passthrough);
        Bool direct = skip_pmu_cfg;
        if(prefetched && pmu_passthrough &&& cfg.pmu1 matches tagged Valid (tagged Tag_Bufferize .b))
            ring_out=zeroExtend(b.data_output_idx);
        output_id<=tagged Valid GlobalPortID{sid:cfg.id,pid:0};
        output_order<=zeroExtend(cfg.order_index);
        output_prefetched<=prefetched;output_shared<=direct;
        shared_output_port<=ring_out;replay_input_port<=replay_in;
        shared_output_closed<=!prefetched;
        execution_io.set_new_config(prefetched ? tagged Invalid : cfg.io1,cfg.id);
        if(prefetched) pmu1.fifo_context.configure_output(GlobalPortID{sid:cfg.id,pid:zeroExtend(ring_out)},replay);
        pmu1.set_new_config(skip_pmu_cfg ? tagged Invalid : cfg.pmu1);
        mu1.set_new_config(cfg.mu1,cfg.id);mu2.set_new_config(cfg.mu2,cfg.id);mu3.set_new_config(cfg.mu3,cfg.id);
        targets<=cfg.targets;
        Bit#(NUM_PORTS) auxiliary=prefetched ? ioAuxiliaryInputs(cfg) : 0;
        for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1) begin
            output_auxiliary_pending[p]<=unpack(auxiliary[p]);
            output_handshakes[p].reconfigure(cfg.targets[p]);
        end
        pending_config<=tagged Invalid;output_active<=True;
        configured<=True;done_sent<=False;spill_completion<=False;
        output_reconfiguring.send;reconfiguring.send;reconfig_applied_pulse.send;
`ifdef IO_PMU_TRACE
        let ticks<-$time;
        $display("DB_STATE cycle=%0d config=%0d event=output_config",ticks/10,cfg.id.id);
`endif
    endrule

    method Action set_location(Location new_location)
        if (!location_locked && !isValid(relocated_location));
        location_locked <= True;
        relocated_location <= tagged Valid new_location;
        scheduler.set_location(new_location);
        input_scheduler.set_location(new_location);
        for (Integer p = 0; p < valueOf(NUM_PORTS); p = p + 1) begin
            input_handshakes[p].set_location(new_location);
            output_handshakes[p].set_location(new_location);
        end
    endmethod

    method Action write_config(ReconfigurableIO_3META_PMU_Config cfg, Bool ready);
        location_locked <= True;
        scheduler.write_config(cfg, ready);
        input_scheduler.write_config(cfg, ready);
        if(cfg.placement matches tagged Valid .loc &&& loc==active_location) begin
            if(prefetchIORead(cfg.io1)) begin
                // Resolve legacy file-backed ragged metadata once while programming,
                // just as the previous IO wrapper did at activation. The new
                // queued issue path must not silently use unresolved extents.
                let resolved <- resolveAddressStreamConfig(fromMaybe(?,cfg.io1));
                let stream=fromMaybe(?,resolved);
                Bit#(8) phase='1;
`ifdef DAM_PHASED_CONFIG
                if(cfg.io1 matches tagged Valid (tagged Tag_PhasedAddressStream .p)) phase=p.phase;
`endif
                UInt#(16) quota=stream.prefetch_quota;
                Maybe#(UInt#(16)) ooo_quota=stream.ooo_prefetch_quota;
                if(quota==0 &&& cfg.pmu1 matches tagged Valid .pc &&& pc matches tagged Tag_Bufferize .b
                   &&& b.passthrough && (b.storage_limit>>16)==32'h8000) begin
                    UInt#(16) limit=truncate(b.storage_limit);
                    if(limit==0 || zeroExtend(limit)>UInt#(32)'(fromInteger(valueOf(FIFO_MAX_ENTRIES))))
                        $fatal(1,"Invalid prefetch quota");
                    if(zeroExtend(limit)<UInt#(32)'(fromInteger(valueOf(FIFO_MAX_ENTRIES)))) quota=limit;
                end
                queued_io.write_config(PrefetchDescriptor{order:zeroExtend(cfg.order_index),stream:stream,sid:cfg.id,phase:phase,quota:quota,ooo_quota:ooo_quota});
            end else begin
                Bit#(MAX_STREAM_IDS_PER_TYPE) npp = non_prefetch_pending[1];
                npp[cfg.order_index] = 1;
                non_prefetch_pending[1] <= npp;
            end
        end
    endmethod
    method Action start();
        location_locked <= True;
        scheduler.start();input_scheduler.start();
`ifndef USE_CACHE_MEMORY
        pmu1.fifo_context.enable_reservations;
`endif
        queued_io.start();
    endmethod
    method Bool is_finished() = transport_idle_wire && scheduler.is_finished() && input_scheduler.is_finished()
        && input_transport_idle_wire && done_sent && !output_active && !isValid(pending_config)
        && io1.all_outputs_end_token_dequeued && loaded_orders==0
        && !memory_request_queue.notEmpty && !response_stage.notEmpty
        && !pmu1.has_remote_output();

    method Action transport_idle(Bool idle);
        transport_idle_wire <= idle;
        input_transport_idle_wire <= idle;
    endmethod

    method Action context_transport_idle(Bool input_idle, Bool output_idle);
        input_transport_idle_wire <= input_idle;
        transport_idle_wire <= output_idle;
    endmethod

    interface scheduler_requests = genWith(scheduler_request_port);
`ifdef DAM_PHASED_READS
    method offchip_read_phase = rg_oc_rd_phase[0];
    method Action offchip_read_grant_phase(Bit#(8) phase); oc_grant_phase <= phase; endmethod
`endif

    method Bool offchip_read_credit_wanted();
        return rg_oc_rd_want[0];
    endmethod
    method Bit#(2) offchip_read_occ_tier();
        return rg_oc_rd_tier[0];
    endmethod
    method Bool offchip_write_credit_wanted();
        return rg_oc_wr_want[0];
    endmethod
    method Action offchip_read_credit_grant(Bool g);
        oc_rd_grant_w <= g;
    endmethod
    method Action offchip_write_credit_grant(Bool g);
        oc_wr_grant_w <= g;
    endmethod
    method Bool reconfig_applied();
        return reconfig_applied_pulse;
    endmethod

    interface PMUSpillEndpoint spill_port;
            interface bfs_out_req_space = pmu1.pmu_out_req_space;
            interface bfs_out_rsp_space = pmu1.pmu_out_rsp_space;
            interface bfs_out_dealloc = pmu1.pmu_out_dealloc;
            interface bfs_out_upd = pmu1.pmu_out_upd;
            interface bfs_out_accum_ack = pmu1.pmu_out_accum_ack;
            interface bfs_out_req_data = pmu1.pmu_out_req_data;
            interface bfs_in_req_space = pmu1.pmu_in_req_space;
            interface bfs_in_rsp_space = pmu1.pmu_in_rsp_space;
            interface bfs_in_dealloc = pmu1.pmu_in_dealloc;
            interface bfs_in_upd = pmu1.pmu_in_upd;
            interface bfs_in_accum_ack = pmu1.pmu_in_accum_ack;
            interface bfs_in_req_data = pmu1.pmu_in_req_data;
            interface bfs_noc_out = pmu1.pmu_noc_out;
            interface bfs_noc_in = pmu1.pmu_noc_in;
            method Action print_pmu_stats() = pmu1.print_stats();
            method Bool offchip_read_credit_wanted() = pmu1.offchip_read_credit_wanted();
            method Bool offchip_write_credit_wanted() = pmu1.offchip_write_credit_wanted();
            method Action offchip_read_credit_grant(Bool g); noAction; endmethod
            method Action offchip_write_credit_grant(Bool g); noAction; endmethod
            method Bool has_remote_output() = pmu1.has_remote_output();
            method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(NUM_DIRS) cross_dirs) = pmu1.set_spill_origin(x, y, cross_dirs);
`ifdef USE_CACHE_MEMORY
            interface toL2 = pmu1.toL2;
`endif
            method Bool all_outputs_end_token_dequeued() = spill_completion;
    endinterface

    interface memory_requests = toGet(memory_request_queue);
    interface memory_responses = toPut(response_stage);
    interface recvs = map(get_recv, frominterconnect_fifof);
    interface sends = map(get_send, output_handshakes);
    interface get_port_responses = genWith(mkGetPortResponse);
    interface public_output_handshakes = map(get_public_output_handshake, output_handshakes);
endmodule
