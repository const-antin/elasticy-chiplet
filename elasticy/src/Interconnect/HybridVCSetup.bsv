package HybridVCSetup;
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import RWire::*;
import ConfigReg::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import HybridVCTypes::*;
import HybridVCProtocol::*;
import HybridVCAllocation::*;
import HybridVCSetupPending::*;

interface HybridSetupNode#(numeric type pending_capacity);
    // Optional once before any setup/control is accepted.
    method Action set_location(Location location);
    interface Vector#(3, FIFOF#(HybridControl)) network_in;
    interface Vector#(3, FIFOF#(HybridControl)) network_out;
    interface Vector#(4, FIFOF#(HybridControl)) source_commands;
    interface Vector#(4, FIFOF#(HybridControl)) source_events;
    interface SendCommit#(HybridBindingUpdate) binding_update;
endinterface

function Location hybridStep(Location here, Location target, Bool reverse_path);
    return hybridNextHop(here,target,reverse_path);
endfunction

function HybridControl setupReverse(HybridControl c, Location here, HybridControlTag tag);
    let route = hybridRoute(here, c.key.source, True);
    c.tag = tag;
    c.reverse_path = True;
    c.target = hybridStep(here, c.key.source, True);
    c.target_upper = (route == HGateway);
    return c;
endfunction

// Pending capacity is local metadata storage. When full, return fallback
// without registering a waiter; the source retries after a bounded delay.
// Never hold a failed setup ahead of route cleanup in class 0.
// A continuation cannot leave this queue until the data router acknowledges
// the corresponding metadata update. No payload storage is allocated here.
typedef struct {
    HybridBindingUpdate update;
    HybridControl continuation;
} HybridSetupUpdate deriving (Bits, Eq, FShow);

module mkHybridSetupNodeWithPending#(Location initial_location,
        HybridSetupPending#(pending_capacity) pending)(HybridSetupNode#(pending_capacity))
    provisos (Add#(1, spare, pending_capacity));
    Reg#(Maybe#(Location)) relocated <- mkConfigReg(tagged Invalid);
    Location here=fromMaybe(initial_location,relocated);
    // Keep ingress registered to break control/allocator scheduling loops.
    // An empty outgoing queue may forward a newly generated continuation in
    // this cycle. Capacity and the binding-ACK barrier remain unchanged.
    Vector#(3, FIFOF#(HybridControl)) inputs <- replicateM(mkSizedFIFOF(valueOf(HybridControlDepth)));
    Vector#(3, FIFOF#(HybridControl)) outputs <- replicateM(mkSizedBypassFIFOF(valueOf(HybridControlDepth)));
    Vector#(4, FIFOF#(HybridControl)) commands <- replicateM(mkSizedFIFOF(2));
    Vector#(4, FIFOF#(HybridControl)) events <- replicateM(mkSizedFIFOF(2));
    Vector#(HybridMeshPorts, HybridAllocationBank#(HybridPrivateVCs)) banks <- replicateM(mkHybridAllocationBank);
    Vector#(2, FIFOF#(HybridSetupUpdate)) updates <- replicateM(mkSizedFIFOF(1));
    Vector#(2, Reg#(Bool)) applied <- replicateM(mkReg(False));
    Vector#(2, RWire#(HybridSetupUpdate)) update_heads <- replicateM(mkRWire);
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
            for (Integer d = 0; d < valueOf(HybridMeshPorts); d = d + 1)
                if (op.update.incoming == unpack(fromInteger(d))) begin
                    if (op.update.binding matches tagged Valid .binding)
                        banks[d].commit(op.continuation.key, op.continuation.setup_id,
                                        binding.next_vc, binding.next_allocation_epoch);
                    else banks[d].cleanup(op.continuation.key, op.continuation.setup_id);
                end
            applied[1] <= True;
        end else begin
            let op = fromMaybe(?, update_heads[0].wget);
            for (Integer d = 0; d < valueOf(HybridMeshPorts); d = d + 1)
                if (op.update.incoming == unpack(fromInteger(d)))
                    banks[d].cleanup(op.continuation.key, op.continuation.setup_id);
            applied[0] <= True;
        end
    endrule

    for (Integer p = 0; p < 4; p = p + 1) begin
        rule source_forward (commands[p].first.tag == HSetup || commands[p].first.tag == HCancel);
            let c = commands[p].first;
            if (c.key.target == here) begin
                c.tag = c.tag == HSetup ? HCommit : HCancelAck;
                c.vc = 0;
                c.allocation_epoch = 0;
                events[p].enq(c);
            end else begin
                c.target = hybridStep(here, c.key.target, False);
                c.reverse_path = False;
                outputs[0].enq(c);
            end
            commands[p].deq;
        endrule
        rule source_arm (commands[p].first.tag == HArm);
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
                             inputs[1].first.key.source_port == fromInteger(p));
            events[p].enq(inputs[1].first);
            inputs[1].deq;
        endrule
        rule source_retry (inputs[2].first.tag == HRetry &&
                           inputs[2].first.key.source == here &&
                           inputs[2].first.key.source_port == fromInteger(p));
            events[p].enq(inputs[2].first);
            inputs[2].deq;
        endrule
    end

    for (Integer d = 0; d < valueOf(HybridMeshPorts); d = d + 1) begin
        rule setup (inputs[0].first.tag == HSetup &&
                    hybridRoute(here, inputs[0].first.key.source, True) == unpack(fromInteger(d)));
            let c = inputs[0].first;
            let reservation <- banks[d].reserve(c.key, c.setup_id);
            if (reservation matches tagged Valid .r) begin
                if (here == c.key.target) begin
                    let reply = setupReverse(c, here, HCommit);
                    reply.vc = r.vc;
                    reply.allocation_epoch = r.allocation_epoch;
                    // Install locally, then depart toward the previous hop.
                    // A self-addressed reverse packet would create a bounded
                    // output -> input -> continuation -> output dependency.
                    updates[1].enq(HybridSetupUpdate {
                        update: HybridBindingUpdate {incoming: unpack(fromInteger(d)), vc: r.vc,
                            binding: tagged Valid HybridBinding {owner: c.key, allocation_epoch: r.allocation_epoch,
                                next_vc: r.vc, next_allocation_epoch: r.allocation_epoch}},
                        continuation: reply });
                end else begin
                    c.target = hybridStep(here, c.key.target, False);
                    c.target_upper = (hybridRoute(here, c.key.target, False) == HGateway);
                    outputs[0].enq(c);
                end
            end else begin
                // A failed setup never waits at its own source, so that
                // address unambiguously denotes source-managed retry.
                c.waiter = c.key.source;
                c.waiter_upper = hybridUpper(c.key.source);
                if (pending.can_enq(c.key)) begin
                    c.waiter = here;
                    c.waiter_upper = False;
                    pending.enq(HybridPending {key: c.key, setup_id: c.setup_id, age: c.age,
                        incoming: unpack(fromInteger(d)), armed: False, control: c});
                end
                outputs[1].enq(setupReverse(c, here, HFallback));
            end
            inputs[0].deq;
        endrule

        rule reverse_commit (inputs[1].first.tag == HCommit &&
                    hybridRoute(here, inputs[1].first.key.source, True) == unpack(fromInteger(d)));
            let c = inputs[1].first;
            let reservation = banks[d].lookup(c.key, c.setup_id);
            let reply = setupReverse(c, here, HCommit);
            if (reservation matches tagged Valid .r) begin
                reply.vc = r.vc;
                reply.allocation_epoch = r.allocation_epoch;
                updates[1].enq(HybridSetupUpdate {
                    update: HybridBindingUpdate {incoming: unpack(fromInteger(d)), vc: r.vc,
                        binding: tagged Valid HybridBinding {owner: c.key, allocation_epoch: r.allocation_epoch,
                            next_vc: c.vc, next_allocation_epoch: c.allocation_epoch}},
                    continuation: reply });
            end else outputs[1].enq(reply);
            inputs[1].deq;
        endrule

        rule reverse_fallback (inputs[1].first.tag == HFallback &&
                    hybridRoute(here, inputs[1].first.key.source, True) == unpack(fromInteger(d)));
            let c = inputs[1].first;
            banks[d].rollback(c.key, c.setup_id);
            outputs[1].enq(setupReverse(c, here, HFallback));
            inputs[1].deq;
        endrule

        rule cleanup (inputs[0].first.tag == HCancel &&
                    hybridRoute(here, inputs[0].first.key.source, True) == unpack(fromInteger(d)));
            let c = inputs[0].first;
            pending.cancel_through(c.key, c.setup_id);
            let reservation = banks[d].lookup(c.key, c.setup_id);
            if (here == c.key.target) c = setupReverse(c, here, HCancelAck);
            else c.target = hybridStep(here, c.key.target, False);
            if (reservation matches tagged Valid .r) begin
                let op = HybridSetupUpdate {
                    update: HybridBindingUpdate {incoming: unpack(fromInteger(d)), vc: r.vc, binding: tagged Invalid},
                    continuation: c };
                if (c.tag == HCancelAck) updates[1].enq(op);
                else updates[0].enq(op);
            end else if (c.tag == HCancelAck) outputs[1].enq(c);
            else outputs[0].enq(c);
            inputs[0].deq;
        endrule
    end

    rule reverse_cancel_ack (inputs[1].first.tag == HCancelAck && inputs[1].first.key.source != here);
        outputs[1].enq(setupReverse(inputs[1].first, here, HCancelAck));
        inputs[1].deq;
    endrule
    rule arm (inputs[2].first.tag == HArm);
        let c = inputs[2].first;
        pending.arm(c.key, c.setup_id);
        inputs[2].deq;
    endrule
    Bit#(HybridMeshPorts) available = 0;
    for (Integer d = 0; d < valueOf(HybridMeshPorts); d = d + 1)
        available[d] = pack(banks[d].available);
    let eligible = pending.eligible(available);
    rule retry (isValid(eligible));
        if (eligible matches tagged Valid .p) begin
            let c = p.control;
            c.tag = HRetry;
            c.age = p.age;
            c.target = c.key.source;
            c.waiter = here;
            c.reverse_path = False;
            outputs[2].enq(c);
            pending.remove(p.key, p.setup_id);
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

module mkHybridSetupNode#(Location initial_location)(HybridSetupNode#(pending_capacity))
    provisos (Add#(1, spare, pending_capacity));
    HybridSetupPending#(pending_capacity) pending <- mkHybridSetupPending;
    let node <- mkHybridSetupNodeWithPending(initial_location, pending);
    return node;
endmodule
endpackage
