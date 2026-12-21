package OrdinaryHybridVCSetup;
import Vector::*;
import FIFOF::*;
import RWire::*;
import ConfigReg::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import HybridVCTypes::*;
import HybridVCProtocol::*;
import HybridVCAllocation::*;
import HybridVCSetupPending::*;

interface OrdinaryHybridSetupNode#(numeric type pending_capacity);
    // Optional once before any setup/control is accepted.
    method Action set_location(Location location);
    // Program per-link route demand for context ctx before traffic starts.
    method Action set_ctx_demand(HybridDirection incoming, HybridContextID ctx, HybridContextRemaining count);
    interface Vector#(3, FIFOF#(HybridControl)) network_in;
    interface Vector#(3, FIFOF#(HybridControl)) network_out;
    interface Vector#(4, FIFOF#(HybridControl)) source_commands;
    interface Vector#(4, FIFOF#(HybridControl)) source_events;
    interface SendCommit#(HybridBindingUpdate) binding_update;
endinterface

function Location ordinary_hybridStep(Location here, Location target, Bool reverse_path);
    Location next = here;
    case (hybridRoute(here, target, reverse_path))
        HNorth: next.y = here.y - 1;
        HSouth: next.y = here.y + 1;
        HWest: next.x = here.x - 1;
        HEast: next.x = here.x + 1;
        default: next = here;
    endcase
    return next;
endfunction

function HybridControl ordinary_setupReverse(HybridControl c, Location here, HybridControlTag tag);
    c.tag = tag;
    c.reverse_path = True;
    c.target = ordinary_hybridStep(here, c.key.source, !c.key.route_yx);
`ifdef HYBRID_HIERARCHICAL
    let route = hybridRoute(here, c.key.source, !c.key.route_yx);
    c.target_upper = (route == HGateway);
`else
    c.target_upper = False;
`endif
    return c;
endfunction

// The pending pool is locally bounded at 20, independently of source count.
// Exhaustion returns HDeferred and rolls back the prefix; it never blocks
// route cleanup behind a setup waiting for table space.
// A continuation cannot leave this queue until the data router acknowledges
// the corresponding metadata update. No payload storage is allocated here.
typedef struct {
    HybridBindingUpdate update;
    HybridControl continuation;
} OrdinaryHybridSetupUpdate deriving (Bits, Eq, FShow);

module mkOrdinaryHybridSetupNodeWithPending#(Location initial_location,
        HybridSetupPending#(pending_capacity) pending)(OrdinaryHybridSetupNode#(pending_capacity))
    provisos (Add#(1, spare, pending_capacity));
    Reg#(Maybe#(Location)) relocated <- mkConfigReg(tagged Invalid);
    Location here=fromMaybe(initial_location,relocated);
    Vector#(3, FIFOF#(HybridControl)) inputs <- replicateM(mkSizedFIFOF(valueOf(HybridControlDepth)));
    Vector#(3, FIFOF#(HybridControl)) outputs <- replicateM(mkSizedFIFOF(valueOf(HybridControlDepth)));
    Vector#(4, FIFOF#(HybridControl)) commands <- replicateM(mkSizedFIFOF(2));
    Vector#(4, FIFOF#(HybridControl)) events <- replicateM(mkSizedFIFOF(2));
    Vector#(4, HybridAllocationBank#(HybridPrivateVCs)) banks <- replicateM(mkHybridAllocationBank);
    Vector#(2, FIFOF#(OrdinaryHybridSetupUpdate)) updates <- replicateM(mkSizedFIFOF(1));
    Vector#(2, Reg#(Bool)) applied <- replicateM(mkReg(False));
    Vector#(2, RWire#(OrdinaryHybridSetupUpdate)) update_heads <- replicateM(mkRWire);
    // Capture the class selected by the public handshake. Re-evaluating
    // reverse_update in the acknowledgement rule can select a different
    // class when an already-applied reverse continuation departs while a
    // forward cleanup is acknowledged in the same cycle.
    RWire#(Bool) binding_acked <- mkRWire;
    for (Integer cls = 0; cls < 2; cls = cls + 1)
        rule snapshot_update;
            update_heads[cls].wset(updates[cls].first);
        endrule
    Bool reverse_update = isValid(update_heads[1].wget) && !applied[1];
    Bool forward_update = isValid(update_heads[0].wget) && !applied[0];

    // The public ACK is always-ready. Apply its unconditional local metadata
    // work in a rule, avoiding a method/rule scheduling cycle with allocation
    // readers. These assertions require every accepted pulse to be serviced.
    (* fire_when_enabled, no_implicit_conditions *)
    rule acknowledge_binding (binding_acked.wget matches tagged Valid .reverse_class);
        if (reverse_class) begin
            let op = fromMaybe(?, update_heads[1].wget);
            for (Integer d = 0; d < valueOf(4); d = d + 1)
                if (op.update.incoming == unpack(fromInteger(d))) begin
                    if (op.update.change matches tagged Install .binding)
                        banks[d].commit(op.continuation.key, op.continuation.setup_id,
                                        binding.next_vc);
                    else banks[d].cleanup(op.continuation.key, op.continuation.setup_id);
                end
            applied[1] <= True;
        end else begin
            let op = fromMaybe(?, update_heads[0].wget);
            for (Integer d = 0; d < valueOf(4); d = d + 1)
                if (op.update.incoming == unpack(fromInteger(d)))
                    banks[d].cleanup(op.continuation.key, op.continuation.setup_id);
            applied[0] <= True;
        end
    endrule

    for (Integer p = 0; p < 4; p = p + 1) begin
        rule source_forward (commands[p].first.tag == HSetup || commands[p].first.tag == HCancel);
            let c = commands[p].first;
            if (c.key.target == here && !hybridUpper(c.key.target)) begin
                c.tag = c.tag == HSetup ? HCommit : HCancelAck;
                c.vc = 0;
                events[p].enq(c);
            end else begin
                c.target = ordinary_hybridStep(here, c.key.target, c.key.route_yx);
`ifdef HYBRID_HIERARCHICAL
                c.target_upper = (hybridRoute(here, c.key.target, c.key.route_yx) == HGateway);
`else
                c.target_upper = False;
`endif
                c.reverse_path = False;
                outputs[0].enq(c);
            end
            commands[p].deq;
        endrule
        rule source_arm (commands[p].first.tag == HArm || commands[p].first.tag == HWaiterCancel);
            let c = commands[p].first;
            c.target = c.waiter;
            c.target_upper = c.waiter_upper;
            c.reverse_path = False;
            outputs[2].enq(c);
            commands[p].deq;
        endrule
        // Completion is retained at the source without any forward injection
        // dependency. Endpoint handles stale generation/attempt filtering.
        rule source_reverse (inputs[1].first.key.source == here &&
                             !hybridUpper(inputs[1].first.key.source) &&
                             inputs[1].first.key.source_port == fromInteger(p));
            events[p].enq(inputs[1].first);
            inputs[1].deq;
        endrule
        rule source_retry ((inputs[2].first.tag == HRetry || inputs[2].first.tag == HWaiterCancelAck) &&
                           inputs[2].first.key.source == here &&
                           !hybridUpper(inputs[2].first.key.source) &&
                           inputs[2].first.key.source_port == fromInteger(p));
            events[p].enq(inputs[2].first);
            inputs[2].deq;
        endrule
    end

    for (Integer d = 0; d < valueOf(4); d = d + 1) begin
        rule setup (inputs[0].first.tag == HSetup &&
                    hybridRoute(here, inputs[0].first.key.source, !inputs[0].first.key.route_yx) == unpack(fromInteger(d)));
            let c = inputs[0].first;
            Maybe#(HybridVCReservation) reservation=tagged Invalid;
            Bool ctx_blocked = banks[d].blocked_by_earlier_ctx(c.context_id);
            Bool yield_to_waiter = pending.armed_directions[d]==1 && pending.armed_min_ctx[d] <= c.context_id && banks[d].available;
            if (!ctx_blocked && !yield_to_waiter) reservation <- banks[d].reserve(c.key, c.setup_id, c.context_id);
            if (reservation matches tagged Valid .r) begin
                if (here == c.key.target && !hybridUpper(c.key.target)) begin
                    let reply = ordinary_setupReverse(c, here, HCommit);
                    reply.vc = r.vc;
                    // Install locally, then depart toward the previous hop.
                    // A self-addressed reverse packet would create a bounded
                    // output -> input -> continuation -> output dependency.
                    updates[1].enq(OrdinaryHybridSetupUpdate {
                        update: HybridBindingUpdate {incoming: unpack(fromInteger(d)), vc: r.vc,
                            change: tagged Install HybridBinding {owner:hybridTransaction(c.key,c.setup_id),next_vc:r.vc}},
                        continuation: reply });
                end else begin
                    c.target = ordinary_hybridStep(here, c.key.target, c.key.route_yx);
`ifdef HYBRID_HIERARCHICAL
                    c.target_upper = (hybridRoute(here, c.key.target, c.key.route_yx) == HGateway);
`else
                    c.target_upper = False;
`endif
                    outputs[0].enq(c);
                end
            end else begin
                c.waiter = here;
                c.waiter_upper = False;
                let source = hybridConnectionID(c.key).source;
                if (!yield_to_waiter && pending.can_enq(source)) begin
                    pending.enq(HybridPending {source:source,setup_id:c.setup_id,
                        incoming:unpack(fromInteger(d)),context_id:c.context_id,armed:False});
                    outputs[1].enq(ordinary_setupReverse(c,here,HFallback));
                end else outputs[1].enq(ordinary_setupReverse(c,here,HDeferred));
            end
            inputs[0].deq;
        endrule

        rule reverse_commit (inputs[1].first.tag == HCommit &&
                    hybridRoute(here, inputs[1].first.key.source, !inputs[1].first.key.route_yx) == unpack(fromInteger(d)));
            let c = inputs[1].first;
            let reservation = banks[d].lookup(c.key, c.setup_id);
            let reply = ordinary_setupReverse(c, here, HCommit);
            if (reservation matches tagged Valid .r) begin
                reply.vc = r.vc;
                updates[1].enq(OrdinaryHybridSetupUpdate {
                    update: HybridBindingUpdate {incoming: unpack(fromInteger(d)), vc: r.vc,
                        change: tagged Install HybridBinding {owner:hybridTransaction(c.key,c.setup_id),next_vc:c.vc}},
                    continuation: reply });
            end else begin
                $display("HYBRID_SETUP_COMMIT_WITHOUT_RESERVATION loc=(%0d,%0d) d=%0d setup_id=%0d key=", here.x, here.y, d, c.setup_id, fshow(c.key));
                outputs[1].enq(reply);
            end
            inputs[1].deq;
        endrule

        rule reverse_fallback ((inputs[1].first.tag == HFallback || inputs[1].first.tag == HDeferred) &&
                    hybridRoute(here, inputs[1].first.key.source, !inputs[1].first.key.route_yx) == unpack(fromInteger(d)));
            let c = inputs[1].first;
            banks[d].rollback(c.key, c.setup_id);
            outputs[1].enq(ordinary_setupReverse(c, here, c.tag));
            inputs[1].deq;
        endrule

        rule cleanup (inputs[0].first.tag == HCancel &&
                    hybridRoute(here, inputs[0].first.key.source, !inputs[0].first.key.route_yx) == unpack(fromInteger(d)));
            let c = inputs[0].first;
            pending.cancel(hybridConnectionID(c.key).source, c.setup_id);
            banks[d].cancel_offer(hybridConnectionID(c.key).source,c.setup_id);
            banks[d].release_ctx(c.context_id);
            let reservation = banks[d].lookup(c.key, c.setup_id);
            if (here == c.key.target && !hybridUpper(c.key.target)) c = ordinary_setupReverse(c, here, HCancelAck);
            else begin
                c.target = ordinary_hybridStep(here, c.key.target, c.key.route_yx);
`ifdef HYBRID_HIERARCHICAL
                c.target_upper = (hybridRoute(here, c.key.target, c.key.route_yx) == HGateway);
`else
                c.target_upper = False;
`endif
            end
            if (reservation matches tagged Valid .r) begin
                let op = OrdinaryHybridSetupUpdate {
                    update: HybridBindingUpdate {incoming: unpack(fromInteger(d)), vc:r.vc, change:tagged Remove hybridTransaction(c.key,c.setup_id)},
                    continuation: c };
                if (c.tag == HCancelAck) updates[1].enq(op);
                else updates[0].enq(op);
            end else if (c.tag == HCancelAck) outputs[1].enq(c);
            else outputs[0].enq(c);
            inputs[0].deq;
        endrule
    end

    rule reverse_cancel_ack (inputs[1].first.tag == HCancelAck &&
                             (inputs[1].first.key.source != here || hybridUpper(inputs[1].first.key.source)));
        outputs[1].enq(ordinary_setupReverse(inputs[1].first, here, HCancelAck));
        inputs[1].deq;
    endrule
    rule arm (inputs[2].first.tag == HArm);
        let c = inputs[2].first;
        pending.arm(hybridConnectionID(c.key).source, c.setup_id);
        inputs[2].deq;
    endrule
    // Ordered with prior Arm on class 2 and with prior Retry on its return
    // path. Its ACK retires every old waiter notification before ticket reuse.
    rule waiter_cancel (inputs[2].first.tag == HWaiterCancel);
        let c = inputs[2].first;
        pending.cancel(hybridConnectionID(c.key).source,c.setup_id);
        for (Integer d=0;d<valueOf(4);d=d+1)
            banks[d].cancel_offer(hybridConnectionID(c.key).source,c.setup_id);
        c.tag = HWaiterCancelAck;
        c.target = c.key.source;
        c.target_upper = hybridUpper(c.key.source);
        c.reverse_path = False;
        outputs[2].enq(c);
        inputs[2].deq;
    endrule
    Bit#(HybridMeshPorts) available = 0;
    Vector#(HybridMeshPorts, Bool) has_active_ctx = replicate(False);
    Vector#(HybridMeshPorts, HybridContextID) min_active_ctx = replicate(0);
    for (Integer d = 0; d < valueOf(4); d = d + 1) begin
        available[d] = pack(banks[d].available);
        has_active_ctx[d] = banks[d].has_active_ctx;
        min_active_ctx[d] = banks[d].min_active_ctx;
    end
    let eligible = pending.eligible_for_ctx(available, has_active_ctx, min_active_ctx);
    rule retry (isValid(eligible));
        if (eligible matches tagged Valid .p) begin
            HybridControl c = emptyHybridControl;
            c.tag = HRetry;
            c.key.source = p.source.location;
            c.key.source_port = p.source.port;
            c.setup_id = p.setup_id;
            c.target = p.source.location;
            c.target_upper = hybridUpper(p.source.location);
            outputs[2].enq(c);
            pending.remove(p.source,p.setup_id);
            for (Integer d=0;d<valueOf(4);d=d+1)
                if (p.incoming==unpack(fromInteger(d))) banks[d].offer(p.source,p.setup_id);
        end
    endrule
    for (Integer cls = 0; cls < 2; cls = cls + 1)
        rule continue_applied (applied[cls]);
            outputs[cls].enq(updates[cls].first.continuation);
            updates[cls].deq;
            applied[cls] <= False;
        endrule

    // Metadata acknowledgement never needs network-output space. Each class
    // owns its continuation slot until it can forward; reverse work retains
    // independent storage when class 0 is backpressured.

    method Action set_location(Location location) if(!isValid(relocated));
        relocated<=tagged Valid location;
    endmethod
    method Action set_ctx_demand(HybridDirection incoming, HybridContextID ctx, HybridContextRemaining count);
        for (Integer d = 0; d < valueOf(4); d = d + 1)
            if (incoming == unpack(fromInteger(d)))
                banks[d].set_ctx_demand(ctx, count);
    endmethod
    interface network_in = inputs;
    interface network_out = outputs;
    interface source_commands = commands;
    interface source_events = events;
    interface SendCommit binding_update;
        method HybridBindingUpdate dataout if (reverse_update || forward_update);
            if (reverse_update) return fromMaybe(?, update_heads[1].wget).update;
            else return fromMaybe(?, update_heads[0].wget).update;
        endmethod
        method Action ack;
            if (reverse_update || forward_update)
                binding_acked.wset(reverse_update);
        endmethod
    endinterface
endmodule

module mkOrdinaryHybridSetupNode#(Location initial_location)(OrdinaryHybridSetupNode#(pending_capacity))
    provisos (Add#(1, spare, pending_capacity));
    HybridSetupPending#(pending_capacity) pending <- mkHybridSetupPending;
    let node <- mkOrdinaryHybridSetupNodeWithPending(initial_location, pending);
    return node;
endmodule
endpackage
