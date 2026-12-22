`ifdef HYBRID_STREAMING_SETUP
package HybridVCSourceEndpoint;
import FIFOF::*;
import SpecialFIFOs::*;
import RWire::*;
import ConfigReg::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import HybridVCProtocol::*;
import HybridVCTypes::*;

interface HybridSourceEndpoint;
    // Optional once, before any control or data traffic; otherwise constructor identity.
    method Action set_location(Location location);
    method Action open(Location target, GlobalPortID target_port, UInt#(8) request_ctr, HybridCounter age, Bool route_yx);
    // Preserve legacy raw scheduler forwarding; Terminate does not acquire,
    // cancel or otherwise mutate a transport connection.
    method Action forward_termination(Location target, GlobalPortID target_port, UInt#(8) request_ctr, Bool route_yx);
    method Bool idle;
    method Bool can_put;
    method Action put(ChannelMessageBits payload);
    interface SendCommit#(HybridDataFlit) data_out;
    // True only when this source's existing router injection FIFO is empty.
    method Action injection_drained(Bool empty);
    interface FIFOF#(HybridControl) setup_commands;
    interface FIFOF#(HybridControl) setup_events;
    interface FIFOF#(HybridControl) network_in;
    interface FIFOF#(HybridControl) network_out;
    interface SendCommit#(ChannelMessageBits) response;
endinterface

module mkHybridSourceEndpoint#(Location initial_location, PortID source_port)(HybridSourceEndpoint);
    Reg#(Maybe#(Location)) relocated <- mkConfigReg(tagged Invalid);
    Location here=fromMaybe(initial_location,relocated);
    FIFOF#(HybridDataFlit) stage <- mkPipelineFIFOF;
    FIFOF#(HybridControl) incoming <- mkSizedFIFOF(2);
    FIFOF#(HybridControl) outgoing <- mkSizedFIFOF(2);
    FIFOF#(HybridControl) unused_commands <- mkSizedFIFOF(2);
    FIFOF#(HybridControl) unused_events <- mkSizedFIFOF(2);
    FIFOF#(ChannelMessageBits) responses <- mkSizedFIFOF(2);
    Reg#(HybridConnectionKey) key <- mkRegU;
    Reg#(HybridCounter) generation <- mkReg(0);
    Reg#(HybridCounter) admitted <- mkReg(0);
    Reg#(UInt#(8)) ctr <- mkReg(0);
    Reg#(Bool) active <- mkReg(False);
    Reg#(Bool) ended <- mkReg(False);
    Reg#(Bool) close_sent <- mkReg(False);
    Wire#(Bool) drained <- mkDWire(False);
    rule close_request(active && ended && !close_sent && !stage.notEmpty && drained);
        outgoing.enq(HybridControl {tag:HCloseRequest,key:key,setup_id:0,
            mode_epoch:0,count:admitted,age:0,allocation_epoch:0,vc:0,target:key.target,
            waiter:here,request_ctr:ctr,private_possible:False,upgrade:False,reverse_path:False,
            target_upper:hybridUpper(key.target),waiter_upper:hybridUpper(here)});
        close_sent<=True;
    endrule
    rule receive;
        let c=incoming.first; incoming.deq;
        if(active && c.key==key && c.tag==HCloseResponse) begin
            if(!ended || !close_sent || c.count!=admitted || c.mode_epoch!=0) begin
                $display("FATAL streaming source premature completion");$finish(1);
            end else active<=False;
        end
    endrule
    method Action set_location(Location location) if(!isValid(relocated) && !active && generation==0);
        relocated<=tagged Valid location;
    endmethod
    method Action open(Location target,GlobalPortID target_port,UInt#(8) request_ctr,HybridCounter age,Bool route_yx)
        if(!active && !stage.notEmpty && !responses.notEmpty);
        if(generation==maxBound) begin $display("FATAL streaming generation overflow");$finish(1);end
        let k=HybridConnectionKey {source:here,source_port:source_port,target:target,
            target_port:target_port,generation:generation+1,route_yx:route_yx};
        key<=k; generation<=generation+1; admitted<=0; ctr<=request_ctr;
        active<=True; ended<=False; close_sent<=False;
        // Admission acknowledgement, not target activation. All payload remains
        // protected by hop credits until the frontier obtains target readiness.
        responses.enq(pack(ChannelMessage {id:target_port,body:tagged Tag_Response
            ChannelMessageResponseType {responder_location:target,requester_port:source_port}}));
    endmethod
    method Action forward_termination(Location target,GlobalPortID target_port,UInt#(8) request_ctr,Bool route_yx);
        let k=HybridConnectionKey {source:here,source_port:source_port,target:target,
            target_port:target_port,generation:generation,route_yx:route_yx};
        outgoing.enq(HybridControl {tag:HEndpointTerminate,key:k,setup_id:0,mode_epoch:0,count:0,
            age:0,allocation_epoch:0,vc:0,target:target,waiter:here,request_ctr:request_ctr,
            private_possible:False,upgrade:False,reverse_path:False,
            target_upper:hybridUpper(target),waiter_upper:hybridUpper(here)});
    endmethod
    method Bool idle=!active;
    method Bool can_put=active && !ended && stage.notFull;
    method Action put(ChannelMessageBits payload) if(active && !ended && stage.notFull);
        if(admitted==maxBound) begin $display("FATAL streaming sequence overflow");$finish(1);end
        stage.enq(HybridDataFlit {key:key,mode_epoch:0,sequence_number:admitted,
            allocation_epoch:0,vc:0,private_mode:True,request_ctr:ctr,payload:payload});
        admitted<=admitted+1;
        ChannelMessage cm=unpack(payload);
        case(cm.body) matches tagged Tag_EndToken: ended<=True; default:noAction; endcase
    endmethod
    interface SendCommit data_out;
        method HybridDataFlit dataout=stage.first;
        method Action ack; if(stage.notEmpty) stage.deq; endmethod
    endinterface
    method Action injection_drained(Bool empty);drained<=empty;endmethod
    interface setup_commands=unused_commands;
    interface setup_events=unused_events;
    interface network_in=incoming;
    interface network_out=outgoing;
    interface SendCommit response;
        method ChannelMessageBits dataout=responses.first;
        method Action ack; if(responses.notEmpty) responses.deq; endmethod
    endinterface
endmodule
endpackage

`else
package HybridVCSourceEndpoint;
import FIFOF::*;
import SpecialFIFOs::*;
import RWire::*;
import ConfigReg::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import HybridVCProtocol::*;
import HybridVCTypes::*;

interface HybridSourceEndpoint;
    // Optional once, before any control or data traffic; otherwise constructor identity.
    method Action set_location(Location location);
    method Action open(Location target, GlobalPortID target_port, UInt#(8) request_ctr, HybridCounter age, Bool route_yx);
    // Preserve legacy raw scheduler forwarding; Terminate does not acquire,
    // cancel or otherwise mutate a transport connection.
    method Action forward_termination(Location target, GlobalPortID target_port, UInt#(8) request_ctr, Bool route_yx);
    method Bool idle;
    method Bool can_put;
    method Action put(ChannelMessageBits payload);
    interface SendCommit#(HybridDataFlit) data_out;
    // True only when this source's existing router injection FIFO is empty.
    method Action injection_drained(Bool empty);
    interface FIFOF#(HybridControl) setup_commands;
    interface FIFOF#(HybridControl) setup_events;
    interface FIFOF#(HybridControl) network_in;
    interface FIFOF#(HybridControl) network_out;
    interface SendCommit#(ChannelMessageBits) response;
endinterface

// One payload stage; metadata queues contain only compact wire encodings.
// Ordered class-2 waiter cancellation retires retries before attempt reuse.
module mkHybridSourceEndpoint#(Location initial_location, PortID source_port)(HybridSourceEndpoint);
    Reg#(Maybe#(Location)) relocated <- mkConfigReg(tagged Invalid);
    Location here=fromMaybe(initial_location,relocated);
    HybridSource life <- mkHybridSource;
    FIFOF#(HybridDataFlit) stage <- mkPipelineFIFOF;
    FIFOF#(HybridControl) commands <- mkSizedFIFOF(2);
    FIFOF#(HybridControl) events <- mkSizedFIFOF(2);
    FIFOF#(HybridControl) incoming <- mkSizedFIFOF(2);
    FIFOF#(HybridControl) outgoing <- mkSizedFIFOF(2);
    FIFOF#(Tuple3#(GlobalPortID,Location,PortID)) responses <- mkSizedFIFOF(2);
    Reg#(HybridConnectionKey) key <- mkRegU;
    Reg#(UInt#(8)) ctr <- mkReg(0);
    Reg#(HybridContextID) context_id <- mkReg(0);
    Reg#(HybridAttempt) attempt <- mkReg(0);
    Reg#(Bool) active_attempt <- mkReg(False);
    Reg#(Bool) retry_pending <- mkReg(False);
    Reg#(UInt#(8)) deferred <- mkReg(0);
    Reg#(Maybe#(Tuple2#(Location, Bool))) waiter <- mkReg(tagged Invalid);
    Reg#(Bool) arm_pending <- mkReg(False);
    Reg#(Maybe#(Bool)) mode_pending <- mkReg(tagged Invalid);
    Reg#(Bool) waiter_cancel_sent <- mkReg(False);
    Reg#(HybridVCID) first_vc <- mkReg(0);
    Reg#(Bool) endpoint_seen <- mkReg(False);
    Reg#(Bool) grant_seen <- mkConfigReg(False);
    Reg#(Bool) fence_sent <- mkReg(False);
    Reg#(Bool) close_sent <- mkReg(False);
    Reg#(Bool) close_done <- mkReg(False);
    Reg#(Bool) cancel_sent <- mkReg(False);
    Wire#(Bool) drained <- mkDWire(False);

    function HybridControl message(HybridControlTag tag);
        HybridControl c = emptyHybridControl;
        c.tag=tag; c.key=key; c.setup_id=attempt; c.mode_epoch=life.epoch;
        c.vc=first_vc; c.target=key.target; c.target_upper=hybridUpper(key.target);
        c.waiter_upper=hybridUpper(here); c.request_ctr=ctr; c.context_id=context_id;
        c.private_possible=life.is_private;
        return c;
    endfunction
    function HybridDataFlit marker(HybridDataKind kind);
        return HybridDataFlit {key:key,mode_epoch:life.epoch,
            sequence_number:life.boundary,setup_id:attempt,
            vc:life.is_private ? first_vc : fromInteger(valueOf(HybridPrivateVCs)),
            private_mode:life.is_private,kind:kind,payload:0};
    endfunction

    rule mode_notification (mode_pending matches tagged Valid .private_mode);
        let c = message(HInitialMode);
        c.private_possible=private_mode;
        outgoing.enq(c);
        mode_pending <= tagged Invalid;
    endrule
    rule arm_waiter (arm_pending);
        if (waiter matches tagged Valid {.location, .w_upper} &&& !life.closing) begin
            let c=message(HArm); c.target=location; c.waiter=location;
            c.target_upper=w_upper; c.waiter_upper=w_upper;
            commands.enq(c);
        end
        arm_pending <= False;
    endrule
    rule delay_deferred (deferred != 0);
        if (life.closing || life.idle) deferred <= 0;
        else begin
            deferred <= deferred - 1;
            if (deferred == 1) retry_pending <= True;
        end
    endrule
    rule issue_retry (retry_pending && !isValid(waiter));
        if (!life.closing && !life.idle) begin
            let c=message(HSetup);
            c.target=here; c.setup_id=attempt+1; c.upgrade=True;
            commands.enq(c);
            attempt <= attempt+1;
            active_attempt <= True;
        end
        retry_pending <= False;
    endrule
    rule process_setup;
        let c=events.first;
        events.deq;
        Bool source_matches=c.key.source==here && c.key.source_port==source_port;
        Bool connection_matches=hybridConnectionID(c.key)==hybridConnectionID(key);
        if (!life.idle && source_matches && c.setup_id==attempt &&
            (c.tag==HRetry || connection_matches)) begin
            case (c.tag)
                HCommit, HFallback, HDeferred: if (active_attempt) begin
                    active_attempt <= False;
                    if (!c.upgrade) begin
                        life.mode_ready(key.generation,c.tag==HCommit);
                        mode_pending <= tagged Valid (c.tag==HCommit);
                    end
                    if (c.tag==HCommit) begin
                        first_vc <= c.vc;
                        if (c.upgrade) life.upgrade_ready(key.generation,life.epoch);
                    end else if (c.tag==HFallback) begin
                        waiter <= tagged Valid tuple2(c.waiter, c.waiter_upper);
                        arm_pending <= !life.closing;
                        waiter_cancel_sent <= False;
                    end else if (!life.closing) begin
                        // No router entry was allocated. Source retains the
                        // complete request and retries after bounded backoff.
                        deferred <= 16 + zeroExtend(source_port);
                    end
                end
                HRetry: if (!active_attempt && !waiter_cancel_sent) begin
                    waiter <= tagged Invalid;
                    if (!life.closing && !life.is_private && !life.fencing)
                        retry_pending <= True;
                end
                HWaiterCancelAck: if (waiter_cancel_sent) begin
                    waiter <= tagged Invalid;
                    waiter_cancel_sent <= False;
                end
                HCancelAck: if (cancel_sent && close_done && life.closing)
                    life.close_ack(key.generation,life.epoch);
                default: noAction;
            endcase
        end
    endrule
    // Credit return and payload admission are independent events, merged by
    // the source ledger. Each message is consumed once, even while closing.
    rule process_grant (incoming.first.tag==HGrant);
        let c=incoming.first;
        incoming.deq;
        if (!life.idle && hybridConnectionID(c.key)==hybridConnectionID(key)) begin
            life.grant(key.generation,c.mode_epoch,c.count);
            grant_seen <= True;
        end
    endrule
    rule process_network (incoming.first.tag!=HGrant);
        let c=incoming.first;
        incoming.deq;
        if (!life.idle && hybridConnectionID(c.key)==hybridConnectionID(key)) begin
            case (c.tag)
                HEndpointResponse: if (!endpoint_seen) begin
                    life.endpoint_ready(key.generation);
                    endpoint_seen <= True;
                    responses.enq(tuple3(key.target_port,key.target,source_port));
                end
                HFenceResponse: if (fence_sent) life.fence_ack(key.generation,c.mode_epoch);
                HCloseResponse: if (close_sent && c.mode_epoch==life.epoch) close_done <= True;
                default: noAction;
            endcase
        end
    endrule
    // Markers append to the same FIFO after admission has stopped; pipeline
    // replacement puts them after a payload dequeued in this cycle as well.
    // They use the old route/VC and consume no end-to-end payload credit.
    rule send_fence (life.fencing && grant_seen && !fence_sent && !isValid(mode_pending));
        stage.enq(marker(HFenceMarker));
        fence_sent <= True;
    endrule
    rule send_close (life.closing && !close_sent && !isValid(mode_pending));
        stage.enq(marker(HCloseMarker));
        close_sent <= True;
    endrule
    rule cancel_waiter (life.closing && isValid(waiter) && !waiter_cancel_sent && !arm_pending);
        let {location, w_upper}=fromMaybe(?,waiter);
        let c=message(HWaiterCancel); c.target=location; c.waiter=location;
        c.target_upper=w_upper; c.waiter_upper=w_upper;
        commands.enq(c);
        waiter_cancel_sent <= True;
    endrule
    rule cleanup (life.closing && close_done && !active_attempt && !cancel_sent &&
                  !isValid(waiter) && !arm_pending && !retry_pending);
        let c=message(HCancel); c.target=here; c.target_upper=hybridUpper(here);
        commands.enq(c);
        cancel_sent <= True;
    endrule

    method Action set_location(Location location)
        if (!isValid(relocated) && life.idle && life.generation==0 && !outgoing.notEmpty && !commands.notEmpty);
        relocated <= tagged Valid location;
    endmethod
    // request_age carries the route's context_id (default 0 for flat/unconfigured callers).
    method Action open(Location target, GlobalPortID target_port, UInt#(8) request_ctr, HybridCounter request_age, Bool route_yx)
        if (life.idle && !stage.notEmpty && !responses.notEmpty && !isValid(mode_pending) &&
            !arm_pending && !isValid(waiter) && !commands.notEmpty && !events.notEmpty &&
            !incoming.notEmpty && !outgoing.notEmpty && !retry_pending && deferred==0);
        HybridGeneration generation=life.generation+1;
        HybridContextID ctx=truncate(request_age);
        HybridConnectionKey k=HybridConnectionKey {source:here,source_port:source_port,
            target:target,target_port:target_port,generation:generation,route_yx:route_yx};
        HybridControl c=emptyHybridControl;
        c.tag=HSetup; c.key=k; c.setup_id=attempt+1; c.target=here; c.context_id=ctx;
        c.target_upper=hybridUpper(here); c.waiter_upper=hybridUpper(here);
        commands.enq(c);
        c.tag=HEndpointRequest; c.target=target; c.target_upper=hybridUpper(target); c.request_ctr=request_ctr; outgoing.enq(c);
        life.open(generation);
        key<=k; ctr<=request_ctr; context_id<=ctx; attempt<=attempt+1;
        active_attempt<=True; retry_pending<=False; deferred<=0;
        endpoint_seen<=False; grant_seen<=False; fence_sent<=False; close_sent<=False;
        close_done<=False; cancel_sent<=False; waiter_cancel_sent<=False;
    endmethod
    method Bool idle=life.idle;
    method Action forward_termination(Location target,GlobalPortID target_port,UInt#(8) request_ctr,Bool route_yx);
        HybridControl c=emptyHybridControl;
        c.tag=HEndpointTerminate;
        c.key=HybridConnectionKey {source:here,source_port:source_port,
            target:target,target_port:target_port,generation:life.generation,route_yx:route_yx};
        c.target=target; c.target_upper=hybridUpper(target); c.waiter_upper=hybridUpper(here); c.request_ctr=request_ctr;
        outgoing.enq(c);
    endmethod
    method Bool can_put=life.can_send && stage.notFull;
    method Action put(ChannelMessageBits payload) if (life.can_send && stage.notFull);
        ChannelMessage cm=unpack(payload);
        Bool end_token=False;
        case (cm.body) matches tagged Tag_EndToken: end_token=True; default: noAction; endcase
        HybridDataFlit f=marker(HData);
        f.payload=payload;
        stage.enq(f);
        life.admit(end_token);
    endmethod
    interface SendCommit data_out;
        method HybridDataFlit dataout=stage.first;
        method Action ack; if (stage.notEmpty) stage.deq; endmethod
    endinterface
    method Action injection_drained(Bool empty); drained<=empty; endmethod
    interface setup_commands=commands;
    interface setup_events=events;
    interface network_in=incoming;
    interface network_out=outgoing;
    interface SendCommit response;
        method ChannelMessageBits dataout if (responses.notEmpty);
            match {.port,.responder,.requester}=responses.first;
            return pack(ChannelMessage {id:port,body:tagged Tag_Response
                ChannelMessageResponseType {responder_location:responder,requester_port:requester}});
        endmethod
        method Action ack; if (responses.notEmpty) responses.deq; endmethod
    endinterface
endmodule
endpackage
`endif
