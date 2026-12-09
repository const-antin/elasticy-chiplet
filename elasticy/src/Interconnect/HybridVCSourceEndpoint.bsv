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
    method Action open(Location target, GlobalPortID target_port, UInt#(8) request_ctr, HybridCounter age);
    // Preserve legacy raw scheduler forwarding; Terminate does not acquire,
    // cancel or otherwise mutate a transport connection.
    method Action forward_termination(Location target, GlobalPortID target_port, UInt#(8) request_ctr);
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
    method Action open(Location target,GlobalPortID target_port,UInt#(8) request_ctr,HybridCounter age)
        if(!active && !stage.notEmpty && !responses.notEmpty);
        if(generation==maxBound) begin $display("FATAL streaming generation overflow");$finish(1);end
        let k=HybridConnectionKey {source:here,source_port:source_port,target:target,
            target_port:target_port,generation:generation+1};
        key<=k; generation<=generation+1; admitted<=0; ctr<=request_ctr;
        active<=True; ended<=False; close_sent<=False;
        // Admission acknowledgement, not target activation. All payload remains
        // protected by hop credits until the frontier obtains target readiness.
        responses.enq(pack(ChannelMessage {id:target_port,body:tagged Tag_Response
            ChannelMessageResponseType {responder_location:target,requester_port:source_port}}));
    endmethod
    method Action forward_termination(Location target,GlobalPortID target_port,UInt#(8) request_ctr);
        let k=HybridConnectionKey {source:here,source_port:source_port,target:target,
            target_port:target_port,generation:generation};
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
    method Action open(Location target, GlobalPortID target_port, UInt#(8) request_ctr, HybridCounter age);
    // Preserve legacy raw scheduler forwarding; Terminate does not acquire,
    // cancel or otherwise mutate a transport connection.
    method Action forward_termination(Location target, GlobalPortID target_port, UInt#(8) request_ctr);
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

// One payload stage, matching the legacy source NIC. All other storage below
// holds only management metadata. Original endpoint readiness and path setup
// are independent; only their conjunction permits payload admission.
module mkHybridSourceEndpoint#(Location initial_location, PortID source_port)(HybridSourceEndpoint);
    Reg#(Maybe#(Location)) relocated <- mkConfigReg(tagged Invalid);
    Location here=fromMaybe(initial_location,relocated);
    HybridSource life <- mkHybridSource;
    FIFOF#(HybridDataFlit) stage <- mkPipelineFIFOF;
    FIFOF#(HybridControl) commands <- mkSizedFIFOF(2);
    FIFOF#(HybridControl) events <- mkSizedFIFOF(2);
    FIFOF#(HybridControl) incoming <- mkSizedFIFOF(2);
    FIFOF#(HybridControl) outgoing <- mkSizedFIFOF(2);
    FIFOF#(ChannelMessageBits) responses <- mkSizedFIFOF(2);
    Reg#(HybridConnectionKey) key <- mkRegU;
    Reg#(HybridCounter) age <- mkReg(0);
    Reg#(UInt#(8)) ctr <- mkReg(0);
    Reg#(HybridCounter) attempt <- mkReg(0);
    Reg#(Bool) active_attempt <- mkReg(False);
    Reg#(Bool) retry_pending <- mkReg(False);
    Reg#(UInt#(7)) retry_delay <- mkReg(0);
    Reg#(Maybe#(HybridControl)) arm_pending <- mkReg(tagged Invalid);
    Reg#(Maybe#(HybridControl)) mode_pending <- mkReg(tagged Invalid);
    Reg#(HybridVCID) first_vc <- mkReg(0);
    Reg#(HybridCounter) first_epoch <- mkReg(0);
    Reg#(Bool) endpoint_seen <- mkReg(False);
    Reg#(Bool) fence_sent <- mkReg(False);
    Reg#(Bool) close_sent <- mkReg(False);
    Reg#(Bool) close_done <- mkReg(False);
    Reg#(Bool) cancel_sent <- mkReg(False);
    Wire#(Bool) drained <- mkDWire(False);

    function HybridControl message(HybridControlTag tag);
        return HybridControl { tag:tag, key:key, setup_id:attempt,
            mode_epoch:life.epoch, count:life.boundary, age:age,
            allocation_epoch:first_epoch, vc:first_vc, target:key.target,
            waiter:here, request_ctr:ctr, private_possible:life.is_private,
            upgrade:False, reverse_path:False,
            target_upper:hybridUpper(key.target), waiter_upper:hybridUpper(here) };
    endfunction

    rule mode_notification (mode_pending matches tagged Valid .c);
        outgoing.enq(c);
        mode_pending <= tagged Invalid;
    endrule
    rule arm_waiter (arm_pending matches tagged Valid .c);
        // Closing instead cleans the full route; no new upgrade is needed.
        if (!life.closing) commands.enq(c);
        arm_pending <= tagged Invalid;
    endrule
    rule count_retry_delay (retry_delay != 0);
        retry_delay <= retry_delay - 1;
    endrule
    rule issue_retry (retry_pending && retry_delay == 0);
        if (!life.closing && !life.idle) begin
            if (attempt == maxBound) begin
                $display("FATAL hybrid setup attempt overflow"); $finish(1);
            end else begin
                let c = message(HSetup);
                c.target = here; c.setup_id = attempt + 1; c.upgrade = True;
                commands.enq(c);
                attempt <= attempt + 1;
                active_attempt <= True;
            end
        end
        retry_pending <= False;
    endrule
    rule process_setup;
        let c = events.first;
        events.deq;
        if (!life.idle && c.key == key && c.setup_id == attempt) begin
            case (c.tag)
                HCommit, HFallback: if (active_attempt) begin
                    active_attempt <= False;
                    if (!c.upgrade) begin
                        life.mode_ready(key.generation, c.tag == HCommit);
                        let m = c; m.tag = HInitialMode; m.target = key.target;
                        m.private_possible = c.tag == HCommit;
                        mode_pending <= tagged Valid m;
                    end
                    if (c.tag == HCommit) begin
                        first_vc <= c.vc;
                        first_epoch <= c.allocation_epoch;
                        if (c.upgrade) life.upgrade_ready(key.generation, life.epoch);
                    end else if (!life.closing) begin
                        if (c.waiter == here) begin
                            // Local waiting queue was full. Keep end-to-end
                            // payload progress while retrying private setup.
                            retry_pending <= True;
                            retry_delay <= 64;
                        end else begin
                            let a = c; a.tag = HArm; a.target = c.waiter; a.target_upper = c.waiter_upper;
                            arm_pending <= tagged Valid a;
                        end
                    end
                end
                HRetry: if (!active_attempt && !life.closing && !life.is_private && !life.fencing)
                    retry_pending <= True;
                HCancelAck: if (cancel_sent && close_done && life.closing)
                    life.close_ack(key.generation, life.epoch, life.boundary);
                default: noAction;
            endcase
        end
    endrule
    // Grant reception must not inherit fence/close state-write conflicts:
    // cumulative credits and a payload admission execute in the same cycle.
    rule process_grant (incoming.first.tag == HGrant);
        let c = incoming.first;
        incoming.deq;
        if (!life.idle && c.key == key)
            life.grant(key.generation, c.mode_epoch, c.count);
    endrule
    rule process_network (incoming.first.tag != HGrant);
        let c = incoming.first;
        incoming.deq;
        if (!life.idle && c.key == key) begin
            case (c.tag)
                HEndpointResponse: if (!endpoint_seen) begin
                    life.endpoint_ready(key.generation);
                    endpoint_seen <= True;
                    responses.enq(pack(ChannelMessage { id:key.target_port,
                        body:tagged Tag_Response ChannelMessageResponseType {
                            responder_location:key.target, requester_port:source_port }}));
                end
                HFenceResponse: if (fence_sent)
                    life.fence_ack(key.generation, c.mode_epoch, c.count);
                HCloseResponse: if (close_sent && c.mode_epoch == life.epoch && c.count == life.boundary)
                    close_done <= True;
                default: noAction;
            endcase
        end
    endrule
    rule send_fence (life.fencing && !fence_sent && !stage.notEmpty && drained && !isValid(mode_pending));
        outgoing.enq(message(HFenceRequest));
        fence_sent <= True;
    endrule
    rule send_close (life.closing && !close_sent && !stage.notEmpty && drained && !isValid(mode_pending));
        outgoing.enq(message(HCloseRequest));
        close_sent <= True;
    endrule
    rule cleanup (life.closing && close_done && !active_attempt && !cancel_sent);
        let c = message(HCancel); c.target = here;
        commands.enq(c);
        cancel_sent <= True;
    endrule

    method Action set_location(Location location)
        if(!isValid(relocated) && life.idle && life.generation==0 && !outgoing.notEmpty && !commands.notEmpty);
        relocated<=tagged Valid location;
    endmethod
    method Action open(Location target, GlobalPortID target_port, UInt#(8) request_ctr, HybridCounter request_age)
        if (life.idle && !stage.notEmpty && !responses.notEmpty && !isValid(mode_pending) && !isValid(arm_pending));
        HybridCounter generation = life.generation + 1;
        HybridConnectionKey k = HybridConnectionKey {source:here, source_port:source_port,
            target:target, target_port:target_port, generation:generation};
        HybridControl c = HybridControl {tag:HSetup, key:k, setup_id:1,
            mode_epoch:0, count:0, age:request_age, allocation_epoch:0, vc:0,
            target:here, waiter:here, request_ctr:request_ctr,
            private_possible:False, upgrade:False, reverse_path:False,
            target_upper:hybridUpper(here), waiter_upper:hybridUpper(here)};
        commands.enq(c);
        c.tag = HEndpointRequest; c.target = target; c.target_upper = hybridUpper(target); outgoing.enq(c);
        life.open(generation);
        key <= k; age <= request_age; ctr <= request_ctr; attempt <= 1;
        active_attempt <= True; retry_pending <= False; retry_delay <= 0;
        endpoint_seen <= False; fence_sent <= False; close_sent <= False;
        close_done <= False; cancel_sent <= False;
    endmethod
    method Bool idle = life.idle;
    method Action forward_termination(Location target,GlobalPortID target_port,UInt#(8) request_ctr);
        let k=HybridConnectionKey{source:here,source_port:source_port,target:target,
            target_port:target_port,generation:life.generation};
        outgoing.enq(HybridControl{tag:HEndpointTerminate,key:k,setup_id:0,
            mode_epoch:0,count:0,age:0,allocation_epoch:0,vc:0,target:target,
            waiter:here,request_ctr:request_ctr,private_possible:False,upgrade:False,reverse_path:False,
            target_upper:hybridUpper(target),waiter_upper:hybridUpper(here)});
    endmethod
    method Bool can_put = life.can_send && stage.notFull;
    method Action put(ChannelMessageBits payload) if (life.can_send && stage.notFull);
        ChannelMessage cm = unpack(payload);
        Bool end_token = False;
        case (cm.body) matches tagged Tag_EndToken: end_token = True; default: noAction; endcase
        stage.enq(HybridDataFlit {key:key, mode_epoch:life.epoch,
            sequence_number:life.boundary, allocation_epoch:life.is_private ? first_epoch : 0,
            vc:life.is_private ? first_vc : fromInteger(valueOf(HybridPrivateVCs)),
            private_mode:life.is_private, payload:payload});
        life.admit(end_token);
    endmethod
    interface SendCommit data_out;
        method HybridDataFlit dataout = stage.first;
        method Action ack; if (stage.notEmpty) stage.deq; endmethod
    endinterface
    method Action injection_drained(Bool empty); drained <= empty; endmethod
    interface setup_commands = commands;
    interface setup_events = events;
    interface network_in = incoming;
    interface network_out = outgoing;
    interface SendCommit response;
        method ChannelMessageBits dataout = responses.first;
        method Action ack; if (responses.notEmpty) responses.deq; endmethod
    endinterface
endmodule
endpackage

`endif
