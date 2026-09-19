package HybridVCAllocation;
import Vector::*;
import HybridVCTypes::*;
import HybridVCProtocol::*;

typedef struct {
    HybridVCID vc;
    HybridCounter allocation_epoch;
} HybridVCReservation deriving (Bits, Eq, FShow);

typedef struct {
    HybridBinding binding;
    HybridCounter setup_id;
    Bool committed;
} HybridAllocation deriving (Bits, Eq, FShow);

interface HybridAllocationBank#(numeric type private_vcs);
    method ActionValue#(Maybe#(HybridVCReservation)) reserve(
        HybridConnectionKey owner, HybridCounter setup_id);
    method Action commit(HybridConnectionKey owner, HybridCounter setup_id,
        HybridVCID next_vc, HybridCounter next_allocation_epoch);
    method Action rollback(HybridConnectionKey owner, HybridCounter setup_id);
    method Action free_vc(HybridConnectionKey owner, HybridCounter allocation_epoch, Bool data_empty);
    method Maybe#(HybridBinding) binding(HybridVCID vc);
    method Maybe#(HybridVCReservation) lookup(HybridConnectionKey owner, HybridCounter setup_id);
    method Action cleanup(HybridConnectionKey owner, HybridCounter setup_id);
    method Bool available;
endinterface

// Each instance owns exactly one directional ingress's private banks. It has
// no knowledge of availability at other routers. Caller separately queues a
// failed request and rolls back its prefix before waking the source transport.
module mkHybridAllocationBank(HybridAllocationBank#(private_vcs))
    provisos (Add#(1, spare, private_vcs), Add#(private_vcs, rest, HybridPrivateVCs));
    Vector#(private_vcs, Reg#(Maybe#(HybridAllocation))) slots <- replicateM(mkReg(tagged Invalid));
    Vector#(private_vcs, Reg#(HybridCounter)) epochs <- replicateM(mkReg(0));

    method ActionValue#(Maybe#(HybridVCReservation)) reserve(HybridConnectionKey owner, HybridCounter attempt);
        Maybe#(HybridVCReservation) result = tagged Invalid;
        Bool existing_owner = False;
        for (Integer i = 0; i < valueOf(private_vcs); i = i + 1)
            if (slots[i] matches tagged Valid .allocation &&& allocation.binding.owner == owner) begin
                existing_owner = True;
                if (allocation.setup_id == attempt)
                    result = tagged Valid HybridVCReservation {
                        vc: fromInteger(i), allocation_epoch: allocation.binding.allocation_epoch };
            end
        Bool allocated = existing_owner;
        for (Integer i = 0; i < valueOf(private_vcs); i = i + 1)
            if (!allocated && !isValid(slots[i])) begin
                allocated = True;
                if (epochs[i] == maxBound) begin
                    $display("FATAL hybrid allocation epoch overflow"); $finish(1);
                end else begin
                    let next_epoch = epochs[i] + 1;
                    epochs[i] <= next_epoch;
                    slots[i] <= tagged Valid HybridAllocation {
                        binding: HybridBinding {owner: owner, allocation_epoch: next_epoch,
                            next_vc: 0, next_allocation_epoch: 0},
                        setup_id: attempt, committed: False };
                    result = tagged Valid HybridVCReservation {
                        vc: fromInteger(i), allocation_epoch: next_epoch };
                end
            end
        return result;
    endmethod
    method Action commit(HybridConnectionKey owner, HybridCounter attempt,
        HybridVCID next_vc, HybridCounter next_epoch);
        for (Integer i = 0; i < valueOf(private_vcs); i = i + 1)
            if (slots[i] matches tagged Valid .a &&& a.binding.owner == owner &&& a.setup_id == attempt) begin
                if (a.committed && (a.binding.next_vc != next_vc ||
                                    a.binding.next_allocation_epoch != next_epoch)) begin
                    $display("FATAL inconsistent hybrid allocation commit"); $finish(1);
                end else begin
                    HybridAllocation updated = a;
                    updated.committed = True;
                    updated.binding.next_vc = next_vc;
                    updated.binding.next_allocation_epoch = next_epoch;
                    slots[i] <= tagged Valid updated;
                end
            end
    endmethod
    method Action rollback(HybridConnectionKey owner, HybridCounter attempt);
        for (Integer i = 0; i < valueOf(private_vcs); i = i + 1)
            if (slots[i] matches tagged Valid .a &&& a.binding.owner == owner &&&
                a.setup_id == attempt &&& !a.committed)
                slots[i] <= tagged Invalid;
    endmethod
    method Action free_vc(HybridConnectionKey owner, HybridCounter e, Bool empty);
        for (Integer i = 0; i < valueOf(private_vcs); i = i + 1)
            if (slots[i] matches tagged Valid .a &&& a.binding.owner == owner &&&
                a.binding.allocation_epoch == e) begin
                if (!empty) begin
                    $display("FATAL release before hybrid data drain"); $finish(1);
                end else slots[i] <= tagged Invalid;
            end
    endmethod
    method Maybe#(HybridBinding) binding(HybridVCID vc);
        Maybe#(HybridBinding) result = tagged Invalid;
        for (Integer i = 0; i < valueOf(private_vcs); i = i + 1)
            if (vc == fromInteger(i) &&& slots[i] matches tagged Valid .a &&& a.committed)
                result = tagged Valid a.binding;
        return result;
    endmethod
    method Bool available;
        Bool free = False;
        for (Integer i = 0; i < valueOf(private_vcs); i = i + 1)
            free = free || !isValid(slots[i]);
        return free;
    endmethod
    method Maybe#(HybridVCReservation) lookup(HybridConnectionKey owner, HybridCounter attempt);
        Maybe#(HybridVCReservation) result = tagged Invalid;
        for (Integer i = 0; i < valueOf(private_vcs); i = i + 1)
            if (slots[i] matches tagged Valid .a &&& a.binding.owner == owner &&& a.setup_id == attempt)
                result = tagged Valid HybridVCReservation {vc: fromInteger(i), allocation_epoch: a.binding.allocation_epoch};
        return result;
    endmethod
    // Caller acknowledges data-router unbind (including its drain checks) first.
    method Action cleanup(HybridConnectionKey owner, HybridCounter attempt);
        for (Integer i = 0; i < valueOf(private_vcs); i = i + 1)
            if (slots[i] matches tagged Valid .a &&& a.binding.owner == owner &&& a.setup_id == attempt)
                slots[i] <= tagged Invalid;
    endmethod
endmodule

typedef struct {
    HybridConnectionKey key;
    HybridCounter setup_id;
    HybridCounter age;
    HybridDirection incoming;
    Bool armed;
    HybridControl control;
} HybridPending deriving (Bits, Eq, FShow);

interface HybridPendingQueue#(numeric type capacity);
    method Bool can_enq(HybridConnectionKey key);
    method Action enq(HybridPending request);
    method ActionValue#(HybridPending) oldest;
    method Action cancel(HybridConnectionKey key);
    method UInt#(TLog#(TAdd#(capacity, 1))) count;
    method Maybe#(HybridPending) eligible(Bit#(4) available);
    method Action arm(HybridConnectionKey key, HybridCounter setup_id);
    method Action remove(HybridConnectionKey key, HybridCounter setup_id);
    method Action cancel_through(HybridConnectionKey key, HybridCounter setup_id);
endinterface

module mkHybridPendingQueue(HybridPendingQueue#(capacity))
    provisos (Add#(1, spare, capacity));
    Vector#(capacity, Reg#(Maybe#(HybridPending))) entries <- replicateM(mkReg(tagged Invalid));
    Maybe#(UInt#(TMax#(1, TLog#(capacity)))) winner = tagged Invalid;
    HybridPending best = ?;
    UInt#(TLog#(TAdd#(capacity, 1))) occupancy = 0;
    for (Integer i = 0; i < valueOf(capacity); i = i + 1)
        if (entries[i] matches tagged Valid .candidate) begin
            occupancy = occupancy + 1;
            if (!isValid(winner) || candidate.age < best.age ||
                (candidate.age == best.age && pack(candidate.key) < pack(best.key))) begin
                winner = tagged Valid fromInteger(i);
                best = candidate;
            end
        end
    method Bool can_enq(HybridConnectionKey key);
        Bool space = occupancy < fromInteger(valueOf(capacity));
        for (Integer i = 0; i < valueOf(capacity); i = i + 1)
            if (entries[i] matches tagged Valid .e &&& e.key == key) space = True;
        return space;
    endmethod
    method Action enq(HybridPending request);
        Bool found = False;
        for (Integer i = 0; i < valueOf(capacity); i = i + 1)
            if (entries[i] matches tagged Valid .e &&& e.key == request.key) begin
                found = True;
                if (request.setup_id > e.setup_id) begin
                    // Preserve age even if an internal attempt number changes.
                    HybridPending updated = e;
                    updated.setup_id = request.setup_id;
                    updated.incoming = request.incoming;
                    updated.armed = request.armed;
                    updated.control = request.control;
                    updated.control.age = e.age;
                    entries[i] <= tagged Valid updated;
                end
            end
        for (Integer i = 0; i < valueOf(capacity); i = i + 1)
            if (!found && !isValid(entries[i])) begin
                found = True;
                entries[i] <= tagged Valid request;
            end
        if (!found) begin
            $display("FATAL hybrid pending queue overflow: admission contract violated"); $finish(1);
        end
    endmethod
    method ActionValue#(HybridPending) oldest if (isValid(winner));
        for (Integer i = 0; i < valueOf(capacity); i = i + 1)
            if (fromMaybe(?, winner) == fromInteger(i)) entries[i] <= tagged Invalid;
        return best;
    endmethod
    method Action cancel(HybridConnectionKey key);
        for (Integer i = 0; i < valueOf(capacity); i = i + 1)
            if (entries[i] matches tagged Valid .e &&& e.key == key)
                entries[i] <= tagged Invalid;
    endmethod
    method UInt#(TLog#(TAdd#(capacity, 1))) count = occupancy;
    method Maybe#(HybridPending) eligible(Bit#(4) available);
        Maybe#(HybridPending) result = tagged Invalid;
        HybridPending selected = ?;
        for (Integer i = 0; i < valueOf(capacity); i = i + 1)
            if (entries[i] matches tagged Valid .e &&& e.armed) begin
                Bool free = False;
                for (Integer d = 0; d < 4; d = d + 1)
                    free = free || (e.incoming == unpack(fromInteger(d)) && available[d] == 1);
                if (free && (!isValid(result) || e.age < selected.age ||
                    (e.age == selected.age && pack(e.key) < pack(selected.key)))) begin
                    selected = e;
                    result = tagged Valid e;
                end
            end
        return result;
    endmethod
    method Action arm(HybridConnectionKey key, HybridCounter attempt);
        for (Integer i = 0; i < valueOf(capacity); i = i + 1)
            if (entries[i] matches tagged Valid .e &&& e.key == key &&& e.setup_id == attempt) begin
                HybridPending updated = e;
                updated.armed = True;
                entries[i] <= tagged Valid updated;
            end
    endmethod
    method Action remove(HybridConnectionKey key, HybridCounter attempt);
        for (Integer i = 0; i < valueOf(capacity); i = i + 1)
            if (entries[i] matches tagged Valid .e &&& e.key == key &&& e.setup_id == attempt)
                entries[i] <= tagged Invalid;
    endmethod
    method Action cancel_through(HybridConnectionKey key, HybridCounter attempt);
        for (Integer i = 0; i < valueOf(capacity); i = i + 1)
            if (entries[i] matches tagged Valid .e &&& e.key == key &&& e.setup_id <= attempt)
                entries[i] <= tagged Invalid;
    endmethod
endmodule
endpackage
