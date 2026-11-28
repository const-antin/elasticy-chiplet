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

// Self-starting reads have all addresses at instruction-programming time.
// Their input scheduler is independent of network readiness and output order.
function Bool staticIORead(Maybe#(ReconfigurableIOUnitConfig) io);
    Bool yes=False;
    if (io matches tagged Valid .ic &&& normalizeAddressStreamCfg(ic) matches tagged Valid .c)
        yes = addressStreamReads(c) && c.start == tagged Self;
`ifdef USE_CACHE_MEMORY
    yes=False;
`endif
    return yes;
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
    // path handles writes, literals and data-dependent IO; it has only a
    // compact eight-transfer window, not a second deep prefetch store.
    Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits)) load_inputs <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits)) load_outputs <- replicateM(mkPipelineFIFOF);
    let queued_io <- mkQueuedIOPrefetch(load_outputs);
    let io1=queued_io.control;
    let execution_io <- mkReconfigurableIOUnitWithWindow(internal_fifos[0],internal_fifos[1],output_id,0,True);
    let mu1 <- mkReconfigurableMetaUnit(internal_fifos[2],internal_fifos[3],output_id,2);
    let mu2 <- mkReconfigurableMetaUnit(internal_fifos[3],internal_fifos[4],output_id,3);
    let mu3 <- mkReconfigurableMetaUnit(internal_fifos[4],internal_fifos[5],output_id,4);
    Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits)) pmu_inputs <- replicateM(mkPipelineFIFOF);
    let pmu1 <- mkMemoryUnitWithPoolPolicy(pmu_inputs,internal_fifos[2],output_id,
        unpack(zeroExtend(pack(memory_location.x))),
        unpack(zeroExtend(pack(memory_location.y))),1,unpack(neighbor_flags_bits),False);

    // One external request port, ordered responses. The ownership FIFO stores
    // one BIT per read, not data. Capacity covers both engines' in-flight
    // windows (256 + 8); both streams preserve response order independently.
    FIFOF#(AddressRequest) memory_request_queue <- mkSizedFIFOF(2);
    FIFOF#(Bool) response_owners <- mkSizedFIFOF(512);
    FIFOF#(Tile) response_stage <- mkPipelineFIFOF;
    (* descending_urgency="queue_execution_request, queue_prefetch_request" *)
    rule queue_execution_request;
        let req <- execution_io.request.get;
        memory_request_queue.enq(req);
        if (!req.write) response_owners.enq(False);
    endrule
    rule queue_prefetch_request;
        let req <- io1.request.get;
        if (req.write) $fatal(1,"Prefetch descriptor attempted a write");
        memory_request_queue.enq(req);
        response_owners.enq(True);
    endrule
    rule response_to_prefetch (response_owners.first);
        io1.response.put(response_stage.first);
        response_stage.deq; response_owners.deq;
    endrule
    rule response_to_execution (!response_owners.first);
        execution_io.response.put(response_stage.first);
        response_stage.deq; response_owners.deq;
    endrule

    // Existing PMU ring pages and payload SRAM. Only descriptors are queued.
    FIFOF#(UInt#(TLog#(MAX_STREAM_IDS_PER_TYPE))) loaded_order <- mkSizedFIFOF(valueOf(MAX_STREAM_IDS_PER_TYPE));
    Reg#(Bool) shared_input_started <- mkReg(False);
    Reg#(LocalPortID) shared_input_port <- mkReg(0);
    Reg#(UInt#(16)) shared_quota <- mkReg(0);
    Reg#(UInt#(16)) shared_context_writes <- mkReg(0);
    function Bool sharedEnd(ChannelMessageBits bits);
        ChannelMessage m=unpack(bits);
        return case(m.body) matches tagged Tag_EndToken: True; default: False; endcase;
    endfunction
    function Bool producer_drained();
        Bool empty=True;
        for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1)
            empty=empty && !load_outputs[p].notEmpty;
        return empty;
    endfunction

`ifdef IO_ASYNC_DIAGNOSTICS
    Reg#(Maybe#(Bit#(256))) diag_previous_group <- mkReg(tagged Invalid);
    rule diagnostic_group_state (isValid(id) || isValid(output_id));
        Bit#(256) state=zeroExtend(pack(tuple8(id,output_id,shared_input_started,!io1.all_outputs_end_token_dequeued,
            shared_input_started,pmu1.shared_stream.occupied,pmu1.shared_stream.input_closed,
            tuple4(output_active,output_prefetched,io1.offchip_read_credit_wanted,oc_rd_grant_w))));
        if(diag_previous_group != tagged Valid state) begin
            let t <- $time;
            $display("ASYNC_GROUP cc=%0d x=%0d y=%0d load_sid=%0d out_sid=%0d active=%0d pending=%0d started=%0d occupied=%0d closed=%0d out_active=%0d out_prefetched=%0d want=%0d grant=%0d",
                t/10,active_location.x,active_location.y,fromMaybe(unpack(0),id).sid.id,
                fromMaybe(unpack(0),output_id).sid.id,pack(shared_input_started),pack(!io1.all_outputs_end_token_dequeued),
                pack(shared_input_started),pmu1.shared_stream.occupied,pack(pmu1.shared_stream.input_closed),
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
        pmu1.shared_stream.begin_stream;
        loaded_order.enq(d.order);
        id<=tagged Valid GlobalPortID{sid:d.sid,pid:0};
        shared_input_port<=port;shared_input_started<=True;
        shared_quota<=d.quota;shared_context_writes<=0;
`ifdef IO_PMU_TRACE
        let ticks<-$time;
        $display("DB_STATE cycle=%0d config=%0d event=input_config",ticks/10,d.sid.id);
`endif
    endrule
    for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1) begin
        rule shared_store (shared_input_started && shared_input_port==fromInteger(p)
            && (shared_quota==0 || shared_context_writes<shared_quota
                || pmu1.shared_stream.occupied<zeroExtend(shared_quota)
                || sharedEnd(load_outputs[p].first)));
            ChannelMessage cm=unpack(load_outputs[p].first);
            if(cm.id.sid!=fromMaybe(?,id).sid) $fatal(1,"Prefetch input SID mismatch");
            case(cm.body) matches
                tagged Tag_Data {.data,.st,.tst}: begin
                    case(data) matches
                        tagged Tag_Tile .tile: begin
                            pmu1.shared_stream.put_tile.put(PMUTaggedTile{t:tile,st:st,t_st:tst,et:0});
                            if(shared_context_writes<shared_quota) shared_context_writes<=shared_context_writes+1;
                        end
                        default: $fatal(1,"Prefetch input must be a tile");
                    endcase
                end
                tagged Tag_EndToken: pmu1.shared_stream.close_stream;
                default: $fatal(1,"Unexpected prefetch input message");
            endcase
`ifdef IO_PMU_TRACE
            let ticks<-$time;
            $display("DB_STORE cycle=%0d config=%0d port=%0d end=%0d occupied=%0d",ticks/10,
                cm.id.sid.id,p,pack(sharedEnd(load_outputs[p].first)),pmu1.shared_stream.occupied);
`endif
            load_outputs[p].deq;
        endrule
        // Network traffic always belongs to the execution context. It never
        // traverses the future prefetch context's IO input or selected lane.
        rule execution_to_pmu (output_active && !output_shared && !output_reconfiguring);
            pmu_inputs[p].enq(internal_fifos[1][p].first);
            internal_fifos[1][p].deq;
        endrule
        rule execution_bypass (output_active && output_shared && !output_reconfiguring);
            internal_fifos[2][p].enq(internal_fifos[1][p].first);
            internal_fifos[1][p].deq;
        endrule
        rule shared_drain (output_active && output_prefetched && output_shared && !shared_output_closed
            && !output_reconfiguring && shared_output_port==fromInteger(p)
            && loaded_order.first==output_order);
            let tile<-pmu1.shared_stream.get_tile.get;
            internal_fifos[2][p].enq(pack(ChannelMessage{body:tagged Tag_Data tuple3(tagged Tag_Tile tile.t,tile.st,tile.t_st),id:fromMaybe(?,output_id)}));
        endrule
        rule shared_replay_input (output_active && output_prefetched && !output_shared && !shared_output_closed
            && !output_reconfiguring && replay_input_port==fromInteger(p)
            && loaded_order.first==output_order);
            let tile<-pmu1.shared_stream.get_tile.get;
            pmu_inputs[p].enq(pack(ChannelMessage{body:tagged Tag_Data tuple3(tagged Tag_Tile tile.t,tile.st,tile.t_st),id:fromMaybe(?,output_id)}));
        endrule
        rule shared_end (output_active && output_prefetched && output_shared && !shared_output_closed
            && !output_reconfiguring && shared_output_port==fromInteger(p)
            && loaded_order.first==output_order && pmu1.shared_stream.end_ready);
            pmu1.shared_stream.retire_end; loaded_order.deq; shared_output_closed<=True;
            internal_fifos[2][p].enq(pack(ChannelMessage{body:tagged Tag_EndToken,id:fromMaybe(?,output_id)}));
        endrule
        rule shared_replay_end (output_active && output_prefetched && !output_shared && !shared_output_closed
            && !output_reconfiguring && replay_input_port==fromInteger(p)
            && loaded_order.first==output_order && pmu1.shared_stream.end_ready);
            pmu1.shared_stream.retire_end; loaded_order.deq; shared_output_closed<=True;
            pmu_inputs[p].enq(pack(ChannelMessage{body:tagged Tag_EndToken,id:fromMaybe(?,output_id)}));
        endrule
    end
    rule finish_prefetch (shared_input_started && pmu1.shared_stream.input_closed);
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
        Bool exec_read=execution_io.offchip_read_credit_wanted;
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
        pmu_read=pmu_read && oc_grant_phase=='1 && !exec_read && !load_matches;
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
    (* preempts="start_prefetch, snapshot_credit_wants" *)
    rule snapshot_credit_wants;
`ifdef DAM_PHASED_READS
        Bit#(8) phase='1;
        if (io1.offchip_read_credit_wanted) phase=io1.read_credit_phase;
        if (execution_io.offchip_read_credit_wanted && execution_io.read_credit_phase<phase)
            phase=execution_io.read_credit_phase;
        rg_oc_rd_phase[1]<=phase;
`endif
        rg_oc_rd_want[1]<=io1.offchip_read_credit_wanted || execution_io.offchip_read_credit_wanted || pmu1.offchip_read_credit_wanted;
        rg_oc_wr_want[1]<=execution_io.offchip_write_credit_wanted || pmu1.offchip_write_credit_wanted;
    endrule
    function Bool execution_drained();
        Bool empty=True;
        for(Integer stage=0;stage<=valueOf(NUM_STAGES);stage=stage+1)
            for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1)
                empty=empty && !internal_fifos[stage][p].notEmpty;
        for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1)
            empty=empty && !input_fifos[p].notEmpty && !pmu_inputs[p].notEmpty
                && input_handshakes[p].ready_for_new_data && !input_handshakes[p].has_response;
        return empty;
    endfunction
    Bool output_complete=(output_shared ? shared_output_closed : pmu1.all_outputs_end_token_dequeued)
        && (!output_prefetched || shared_output_closed)
        && execution_io.all_outputs_end_token_dequeued
        && mu1.all_outputs_end_token_dequeued && mu2.all_outputs_end_token_dequeued && mu3.all_outputs_end_token_dequeued;
    rule sample_spill_completion (spill_completion!=output_complete);
        spill_completion<=output_complete;
    endrule
    rule retire_output (output_active && output_complete && execution_drained()
        && transport_idle_wire && input_transport_idle_wire);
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
        if (scheduler.delivery_port() matches tagged Valid .p)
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
        let d <- scheduler.get_delivery();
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

    rule forward if (!reconfiguring);
        if (configured) begin
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
                if (input_fifos[i].notEmpty &&& internal_fifos[0][i].notFull) begin
                    let raw_msg = input_fifos[i].first;
                    let cm = as_channel_message(raw_msg);
                    ChannelMessageBits enq_msg = raw_msg;
                    if (cm.body matches tagged Tag_Data .d &&& isValid(output_id) &&& cm.id.sid == output_id.Valid.sid) begin // TODO: This will at some point also have to include Tag_EndToken
                        enq_msg = pack(ChannelMessage { body: tagged Tag_Data d, id: cm.id });
                    end else if (cm.body matches tagged Tag_EndToken) begin // TODO: This will at some point also have to include Tag_EndToken
                        enq_msg = pack(ChannelMessage { body: tagged Tag_EndToken, id: cm.id });
                    end
                    
                    internal_fifos[0][i].enq(enq_msg);
                    input_fifos[i].deq;
                end
            end
        end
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
    rule activate_output_context (!output_active && transport_idle_wire &&& pending_config matches tagged Valid .cfg);
        Bool prefetched=staticIORead(cfg.io1);
        Bool direct=prefetched && !isValid(cfg.pmu1);
        LocalPortID ring_out=0;
        LocalPortID replay_in=0;
        if(cfg.io1 matches tagged Valid .ic &&& normalizeAddressStreamCfg(ic) matches tagged Valid .c
           &&& c.direction matches tagged Read .r) begin
            ring_out=r.output_idx; replay_in=r.output_idx;
        end
        if(cfg.pmu1 matches tagged Valid .pc &&& pc matches tagged Tag_Bufferize .b) begin
            direct=prefetched && b.passthrough;
            if(direct) ring_out=zeroExtend(b.data_output_idx);
        end
        output_id<=tagged Valid GlobalPortID{sid:cfg.id,pid:0};
        output_order<=zeroExtend(cfg.order_index);
        output_prefetched<=prefetched;output_shared<=direct;
        shared_output_port<=ring_out;replay_input_port<=replay_in;
        shared_output_closed<=!prefetched;
        execution_io.set_new_config(prefetched ? tagged Invalid : cfg.io1,cfg.id);
        pmu1.set_new_config(direct ? tagged Invalid : cfg.pmu1);
        mu1.set_new_config(cfg.mu1,cfg.id);mu2.set_new_config(cfg.mu2,cfg.id);mu3.set_new_config(cfg.mu3,cfg.id);
        targets<=cfg.targets;
        for(Integer p=0;p<valueOf(NUM_PORTS);p=p+1) begin
            input_handshakes[p].reconfigure(GlobalPortID{sid:cfg.id,pid:fromInteger(p)});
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
        for (Integer p = 0; p < valueOf(NUM_PORTS); p = p + 1) begin
            input_handshakes[p].set_location(new_location);
            output_handshakes[p].set_location(new_location);
        end
    endmethod

    method Action write_config(ReconfigurableIO_3META_PMU_Config cfg, Bool ready);
        location_locked <= True;
        scheduler.write_config(cfg, ready);
        if(cfg.placement matches tagged Valid .loc &&& loc==active_location) begin
            if(staticIORead(cfg.io1)) begin
                // Resolve legacy file-backed ragged metadata once while programming,
                // just as the previous IO wrapper did at activation. The new
                // queued issue path must not silently use unresolved extents.
                let resolved <- resolveAddressStreamConfig(fromMaybe(?,cfg.io1));
                let stream=fromMaybe(?,resolved);
                Bit#(8) phase='1;
`ifdef DAM_PHASED_CONFIG
                if(cfg.io1 matches tagged Valid (tagged Tag_PhasedAddressStream .p)) phase=p.phase;
`endif
                UInt#(16) quota=0;
                if(cfg.pmu1 matches tagged Valid .pc &&& pc matches tagged Tag_Bufferize .b
                   &&& b.passthrough && (b.storage_limit>>16)==32'h8000) begin
                    UInt#(16) limit=truncate(b.storage_limit);
                    if(limit==0 || zeroExtend(limit)>UInt#(32)'(fromInteger(valueOf(MAX_ENTRIES))))
                        $fatal(1,"Invalid prefetch quota");
                    if(zeroExtend(limit)<UInt#(32)'(fromInteger(valueOf(MAX_ENTRIES)))) quota=limit;
                end
                queued_io.write_config(PrefetchDescriptor{order:zeroExtend(cfg.order_index),stream:stream,sid:cfg.id,phase:phase,quota:quota});
            end
        end
    endmethod
    method Action start();
        location_locked <= True;
        scheduler.start();
        queued_io.start();
    endmethod
    method Bool is_finished() = transport_idle_wire && scheduler.is_finished()
        && input_transport_idle_wire && done_sent && !output_active && !isValid(pending_config)
        && io1.all_outputs_end_token_dequeued && !loaded_order.notEmpty
        && !memory_request_queue.notEmpty && !response_owners.notEmpty && !response_stage.notEmpty;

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
