package HybridVCAllocation;
import Vector::*;
import HybridVCTypes::*;
import HybridVCProtocol::*;

typedef struct { HybridVCID vc; }
    HybridVCReservation deriving (Bits, Eq, FShow);
typedef struct { HybridBinding binding; Bool committed; }
    HybridAllocation deriving (Bits, Eq, FShow);

typedef struct { HybridSourceID source; HybridAttempt ticket; }
    HybridWakeupOffer deriving (Bits, Eq, FShow);

interface HybridAllocationBank#(numeric type private_vcs);
    method ActionValue#(Maybe#(HybridVCReservation)) reserve(HybridConnectionKey owner, HybridAttempt attempt);
    method Action commit(HybridConnectionKey owner, HybridAttempt attempt, HybridVCID next_vc);
    method Action rollback(HybridConnectionKey owner, HybridAttempt attempt);
    method Maybe#(HybridBinding) binding(HybridVCID vc);
    method Maybe#(HybridVCReservation) lookup(HybridConnectionKey owner, HybridAttempt attempt);
    method Action cleanup(HybridConnectionKey owner, HybridAttempt attempt);
    method Bool available;
    method Action offer(HybridSourceID source, HybridAttempt ticket);
    method Action cancel_offer(HybridSourceID source, HybridAttempt ticket);
endinterface

// One bank per directional ingress. A transaction has at most one reservation
// here; its identity is unchanged at subsequent hops. No allocation epochs.
module mkHybridAllocationBank(HybridAllocationBank#(private_vcs))
    provisos (Add#(1, spare, private_vcs), Add#(private_vcs, rest, HybridPrivateVCs));
    Vector#(private_vcs, Reg#(Maybe#(HybridAllocation))) slots <- replicateM(mkReg(tagged Invalid));

    Reg#(Maybe#(HybridWakeupOffer)) wakeup <- mkReg(tagged Invalid);

    method ActionValue#(Maybe#(HybridVCReservation)) reserve(HybridConnectionKey owner, HybridAttempt attempt);
        Maybe#(HybridVCReservation) result = tagged Invalid;
        Bool found = False;
        let id = hybridTransaction(owner,attempt);
        for (Integer i=0; i<valueOf(private_vcs); i=i+1)
            if (slots[i] matches tagged Valid .a &&& a.binding.owner.connection == id.connection) begin
                found = True;
                if (a.binding.owner == id)
                    result = tagged Valid HybridVCReservation {vc:fromInteger(i)};
            end
        Bool offered=False;
        if (wakeup matches tagged Valid .w)
            offered=w.source==id.connection.source && attempt==w.ticket+1;
        for (Integer i=0; i<valueOf(private_vcs); i=i+1)
            if (!found && !isValid(slots[i]) && (!isValid(wakeup) || offered)) begin
                found = True;
                slots[i] <= tagged Valid HybridAllocation {
                    binding:HybridBinding {owner:id,next_vc:0},committed:False};
                result = tagged Valid HybridVCReservation {vc:fromInteger(i)};
                if (offered) wakeup <= tagged Invalid;
            end
        return result;
    endmethod
    method Action commit(HybridConnectionKey owner, HybridAttempt attempt, HybridVCID next_vc);
        for (Integer i=0; i<valueOf(private_vcs); i=i+1)
            if (slots[i] matches tagged Valid .a &&& a.binding.owner == hybridTransaction(owner,attempt)) begin
                if (a.committed && a.binding.next_vc != next_vc) begin
                    $display("FATAL inconsistent hybrid allocation commit"); $finish(1);
                end else begin
                    HybridAllocation updated = a;
                    updated.committed = True;
                    updated.binding.next_vc = next_vc;
                    slots[i] <= tagged Valid updated;
                end
            end
    endmethod
    method Action rollback(HybridConnectionKey owner, HybridAttempt attempt);
        for (Integer i=0; i<valueOf(private_vcs); i=i+1)
            if (slots[i] matches tagged Valid .a &&& a.binding.owner == hybridTransaction(owner,attempt) &&& !a.committed)
                slots[i] <= tagged Invalid;
    endmethod
    method Maybe#(HybridBinding) binding(HybridVCID vc);
        Maybe#(HybridBinding) result = tagged Invalid;
        for (Integer i=0; i<valueOf(private_vcs); i=i+1)
            if (vc == fromInteger(i) &&& slots[i] matches tagged Valid .a &&& a.committed)
                result = tagged Valid a.binding;
        return result;
    endmethod
    method Bool available;
        Bool free = False;
        for (Integer i=0; i<valueOf(private_vcs); i=i+1) free = free || !isValid(slots[i]);
        return free && !isValid(wakeup);
    endmethod
    // A notification reserves the next admission opportunity until its owner
    // retries or cancels. New arrivals cannot perpetually overtake a waiter.
    method Action offer(HybridSourceID source, HybridAttempt ticket) if (!isValid(wakeup));
        wakeup <= tagged Valid HybridWakeupOffer {source:source,ticket:ticket};
    endmethod
    method Action cancel_offer(HybridSourceID source, HybridAttempt ticket);
        if (wakeup matches tagged Valid .w &&& w.source==source &&& w.ticket==ticket)
            wakeup <= tagged Invalid;
    endmethod
    method Maybe#(HybridVCReservation) lookup(HybridConnectionKey owner, HybridAttempt attempt);
        Maybe#(HybridVCReservation) result = tagged Invalid;
        for (Integer i=0; i<valueOf(private_vcs); i=i+1)
            if (slots[i] matches tagged Valid .a &&& a.binding.owner == hybridTransaction(owner,attempt))
                result = tagged Valid HybridVCReservation {vc:fromInteger(i)};
        return result;
    endmethod
    // Only after the data router acknowledged an identity-matched, drained unbind.
    method Action cleanup(HybridConnectionKey owner, HybridAttempt attempt);
        for (Integer i=0; i<valueOf(private_vcs); i=i+1)
            if (slots[i] matches tagged Valid .a &&& a.binding.owner == hybridTransaction(owner,attempt))
                slots[i] <= tagged Invalid;
    endmethod
endmodule

// Queue capacity is local even when the enclosing generic interface carries a
// larger topology parameter. Pointers have a distinct null code (31).
typedef TMin#(capacity,HybridPendingConnections) HybridLocalPendingSlots#(numeric type capacity);
typedef Bit#(5) HybridPendingIndex;
typedef UInt#(TLog#(HybridMeshPorts)) HybridMeshDirIndex;
typedef struct {
    HybridSourceID source;
    HybridAttempt setup_id;
    HybridMeshDirIndex direction;
    Bool valid;
    Bool armed;
    HybridPendingIndex next;
    HybridPendingIndex previous;
} HybridPendingEntry deriving (Bits, Eq, FShow);

interface HybridPendingQueue#(numeric type capacity);
    method Bool can_enq(HybridSourceID source);
    method Bool contains(HybridSourceID source);
    method Action enq(HybridPending request);
    method ActionValue#(HybridPending) oldest;
    method UInt#(5) count;
    method Maybe#(HybridPending) eligible(Bit#(HybridMeshPorts) available);
    method Bit#(HybridMeshPorts) armed_directions;
    method Action arm(HybridSourceID source, HybridAttempt setup_id);
    method Action remove(HybridSourceID source, HybridAttempt setup_id);
    method Action cancel(HybridSourceID source, HybridAttempt setup_id);
endinterface

module mkHybridPendingQueue(HybridPendingQueue#(capacity))
    provisos (Add#(1, spare, capacity));
    if (valueOf(HybridPendingConnections) > 20 || valueOf(HybridPendingConnections) < 1)
        error("Hybrid pending pool must have 1..20 local entries");
    HybridPendingEntry empty = HybridPendingEntry {source:unpack(0),setup_id:0,
        direction:0,valid:False,armed:False,next:31,previous:31};
    Reg#(Vector#(HybridLocalPendingSlots#(capacity),HybridPendingEntry)) entries <- mkReg(replicate(empty));
    Reg#(Vector#(HybridMeshPorts,HybridPendingIndex)) heads <- mkReg(replicate(31));
    Reg#(Vector#(HybridMeshPorts,HybridPendingIndex)) tails <- mkReg(replicate(31));
    Reg#(UInt#(5)) used <- mkReg(0);
    Reg#(HybridMeshDirIndex) turn <- mkReg(0);

    function HybridPending requestOf(HybridPendingEntry e);
        return HybridPending {source:e.source,setup_id:e.setup_id,
            incoming:unpack(zeroExtend(pack(e.direction))),armed:e.armed};
    endfunction
    function Maybe#(HybridPendingIndex) select(Bit#(HybridMeshPorts) available, Bool require_armed);
        Maybe#(HybridPendingIndex) result = tagged Invalid;
        for (Integer off=0;off<valueOf(HybridMeshPorts);off=off+1) begin
            UInt#(4) sum = zeroExtend(turn) + fromInteger(off);
            HybridMeshDirIndex d = truncate(sum >= fromInteger(valueOf(HybridMeshPorts)) ? sum - fromInteger(valueOf(HybridMeshPorts)) : sum);
            let index = heads[d];
            if (!isValid(result) && available[d] == 1 && index != 31 &&
                (!require_armed || entries[index].armed))
                result = tagged Valid index;
        end
        return result;
    endfunction
    function Action unlink(HybridPendingIndex index);
        action
            let e = entries[index];
            Vector#(HybridLocalPendingSlots#(capacity),HybridPendingEntry) next = entries;
            Vector#(HybridMeshPorts,HybridPendingIndex) h = heads;
            Vector#(HybridMeshPorts,HybridPendingIndex) t = tails;
            if (e.previous == 31) h[e.direction] = e.next;
            else next[e.previous].next = e.next;
            if (e.next == 31) t[e.direction] = e.previous;
            else next[e.next].previous = e.previous;
            next[index] = empty;
            entries <= next;
            heads <= h;
            tails <= t;
            used <= used - 1;
            turn <= e.direction == fromInteger(valueOf(HybridMeshPorts) - 1) ? 0 : e.direction + 1;
        endaction
    endfunction
    function Action erase(HybridSourceID source, HybridAttempt attempt);
        action
            Maybe#(HybridPendingIndex) found = tagged Invalid;
            for (Integer i=0;i<valueOf(HybridLocalPendingSlots#(capacity));i=i+1)
                if (entries[i].valid && entries[i].source == source && entries[i].setup_id == attempt)
                    found = tagged Valid fromInteger(i);
            if (found matches tagged Valid .index) unlink(index);
        endaction
    endfunction

    method Bool can_enq(HybridSourceID source);
        Bool room = used < fromInteger(valueOf(HybridLocalPendingSlots#(capacity)));
        for (Integer i=0;i<valueOf(HybridLocalPendingSlots#(capacity));i=i+1)
            room = room || (entries[i].valid && entries[i].source == source);
        return room;
    endmethod
    method Bool contains(HybridSourceID source);
        Bool found = False;
        for (Integer i=0;i<valueOf(HybridLocalPendingSlots#(capacity));i=i+1)
            found = found || (entries[i].valid && entries[i].source == source);
        return found;
    endmethod
    method Action enq(HybridPending request);
        Vector#(HybridLocalPendingSlots#(capacity),HybridPendingEntry) next = entries;
        Vector#(HybridMeshPorts,HybridPendingIndex) h = heads;
        Vector#(HybridMeshPorts,HybridPendingIndex) t = tails;
        Maybe#(HybridPendingIndex) duplicate = tagged Invalid;
        Maybe#(HybridPendingIndex) vacant = tagged Invalid;
        for (Integer i=0;i<valueOf(HybridLocalPendingSlots#(capacity));i=i+1) begin
            if (entries[i].valid && entries[i].source == request.source)
                duplicate = tagged Valid fromInteger(i);
            if (!isValid(vacant) && !entries[i].valid) vacant = tagged Valid fromInteger(i);
        end
        if (request.incoming == HLocal) begin
            $display("FATAL local direction in hybrid pending pool"); $finish(1);
        end else if (duplicate matches tagged Valid .index) begin
            if (entries[index].setup_id != request.setup_id) begin
                $display("FATAL hybrid waiter identity replaced without retirement"); $finish(1);
            end
        end else if (vacant matches tagged Valid .index) begin
            HybridMeshDirIndex d = unpack(truncate(pack(request.incoming)));
            next[index] = HybridPendingEntry {source:request.source,setup_id:request.setup_id,
                direction:d,valid:True,armed:request.armed,next:31,previous:t[d]};
            if (t[d] == 31) h[d] = index;
            else next[t[d]].next = index;
            t[d] = index;
            entries <= next;
            heads <= h;
            tails <= t;
            used <= used + 1;
        end else begin
            $display("FATAL hybrid pending pool enqueued without admission"); $finish(1);
        end
    endmethod
    method ActionValue#(HybridPending) oldest if (isValid(select('1,False)));
        let index = fromMaybe(?,select('1,False));
        let request = requestOf(entries[index]);
        unlink(index);
        return request;
    endmethod
    method UInt#(5) count = used;
    method Bit#(HybridMeshPorts) armed_directions;
        Bit#(HybridMeshPorts) mask=0;
        for (Integer d=0;d<valueOf(HybridMeshPorts);d=d+1)
            mask[d]=pack(heads[d]!=31 && entries[heads[d]].armed);
        return mask;
    endmethod
    method Maybe#(HybridPending) eligible(Bit#(HybridMeshPorts) available);
        Maybe#(HybridPending) result = tagged Invalid;
        if (select(available,True) matches tagged Valid .index)
            result = tagged Valid requestOf(entries[index]);
        return result;
    endmethod
    method Action arm(HybridSourceID source, HybridAttempt attempt);
        Vector#(HybridLocalPendingSlots#(capacity),HybridPendingEntry) next = entries;
        for (Integer i=0;i<valueOf(HybridLocalPendingSlots#(capacity));i=i+1)
            if (entries[i].valid && entries[i].source == source && entries[i].setup_id == attempt)
                next[i].armed = True;
        entries <= next;
    endmethod
    method Action remove(HybridSourceID source, HybridAttempt attempt); erase(source,attempt); endmethod
    method Action cancel(HybridSourceID source, HybridAttempt attempt); erase(source,attempt); endmethod
endmodule
endpackage
