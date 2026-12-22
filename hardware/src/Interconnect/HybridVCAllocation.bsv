package HybridVCAllocation;
import Vector::*;
import RegFile::*;
import ConfigReg::*;
import HybridVCTypes::*;
import HybridVCProtocol::*;

typedef struct { HybridVCID vc; }
    HybridVCReservation deriving (Bits, Eq, FShow);
typedef struct { HybridBinding binding; Bool committed; HybridContextID context_id; }
    HybridAllocation deriving (Bits, Eq, FShow);

typedef struct { HybridSourceID source; HybridAttempt ticket; }
    HybridWakeupOffer deriving (Bits, Eq, FShow);

interface HybridAllocationBank#(numeric type private_vcs);
    method ActionValue#(Maybe#(HybridVCReservation)) reserve(HybridConnectionKey owner, HybridAttempt attempt, HybridContextID context_id);
    method Action commit(HybridConnectionKey owner, HybridAttempt attempt, HybridVCID next_vc);
    method Action rollback(HybridConnectionKey owner, HybridAttempt attempt);
    method Maybe#(HybridBinding) binding(HybridVCID vc);
    method Maybe#(HybridVCReservation) lookup(HybridConnectionKey owner, HybridAttempt attempt);
    method Action cleanup(HybridConnectionKey owner, HybridAttempt attempt);
    method Bool available;
    method Action offer(HybridSourceID source, HybridAttempt ticket);
    method Action cancel_offer(HybridSourceID source, HybridAttempt ticket);
    // Per-link context demand table preventing cross-context priority inversion.
    // All entries default to 0 (no gating) until programmed by config load.
    method Action set_ctx_demand(HybridContextID ctx, HybridContextRemaining count);
    method Action release_ctx(HybridContextID ctx);
    method Bool blocked_by_earlier_ctx(HybridContextID ctx);
    method Bool has_active_ctx;
    method HybridContextID min_active_ctx;
endinterface

// One bank per directional ingress. A transaction has at most one reservation
// here; its identity is unchanged at subsequent hops. No allocation epochs.
module mkHybridAllocationBank(HybridAllocationBank#(private_vcs))
    provisos (Add#(1, spare, private_vcs), Add#(private_vcs, rest, HybridPrivateVCs));
    Vector#(private_vcs, Reg#(Maybe#(HybridAllocation))) slots <- replicateM(mkReg(tagged Invalid));

    Reg#(Maybe#(HybridWakeupOffer)) wakeup <- mkReg(tagged Invalid);
    // Compact per-link context demand state: one RegFile for full 6-bit counts
    // plus four 32-bit threshold bitmasks (count >= 1, 2, 3, 4) so headroom
    // gating (`free_vcs > earlier_unreserved`) is exact for HybridPrivateVCs=4
    // using O(1) bit ops with zero extra RegFile read ports.
    RegFile#(HybridContextID, HybridContextRemaining) ctx_remaining <- mkRegFileFull;
    Reg#(Bit#(HybridContextCount)) ctx_nonzero <- mkConfigReg(0);
    Reg#(Bit#(HybridContextCount)) ctx_ge2 <- mkConfigReg(0);
    Reg#(Bit#(HybridContextCount)) ctx_ge3 <- mkConfigReg(0);
    Reg#(Bit#(HybridContextCount)) ctx_ge4 <- mkConfigReg(0);

    function UInt#(3) free_vc_count();
        UInt#(3) n = 0;
        for (Integer i = 0; i < valueOf(private_vcs); i = i + 1)
            if (!isValid(slots[i])) n = n + 1;
        return n;
    endfunction

    function Tuple2#(Bool, HybridContextID) blocking_ctx_info();
        UInt#(3) free_vcs = free_vc_count();
        UInt#(3) cum_demand = 0;
        UInt#(3) cum_held = 0;
        Bool blocked = False;
        HybridContextID min_block = 0;
        if (free_vcs > 0 && ctx_nonzero != 0) begin
            for (Integer c = 0; c < valueOf(HybridContextCount); c = c + 1) begin
                UInt#(3) d_c = (ctx_nonzero[c] == 1 ? 1 : 0)
                             + (ctx_ge2[c]     == 1 ? 1 : 0)
                             + (ctx_ge3[c]     == 1 ? 1 : 0)
                             + (ctx_ge4[c]     == 1 ? 1 : 0);
                UInt#(4) next_d = zeroExtend(cum_demand) + zeroExtend(d_c);
                cum_demand = (next_d >= 4) ? 4 : truncate(next_d);
                for (Integer i = 0; i < valueOf(private_vcs); i = i + 1)
                    if (slots[i] matches tagged Valid .a &&& a.context_id == fromInteger(c))
                        cum_held = cum_held + 1;
                UInt#(4) lhs = zeroExtend(cum_demand);
                UInt#(4) rhs = zeroExtend(free_vcs) + zeroExtend(cum_held);
                if (!blocked && lhs >= rhs) begin
                    blocked = True;
                    min_block = fromInteger(c);
                end
            end
        end
        return tuple2(blocked, min_block);
    endfunction

    method ActionValue#(Maybe#(HybridVCReservation)) reserve(HybridConnectionKey owner, HybridAttempt attempt, HybridContextID context_id);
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
                    binding:HybridBinding {owner:id,next_vc:0},committed:False,context_id:context_id};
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
    method Action set_ctx_demand(HybridContextID ctx, HybridContextRemaining count);
        ctx_remaining.upd(ctx, count);
        Bit#(HybridContextCount) bit_mask = 1 << ctx;
        ctx_nonzero <= (count >= 1) ? (ctx_nonzero | bit_mask) : (ctx_nonzero & (~bit_mask));
        ctx_ge2     <= (count >= 2) ? (ctx_ge2     | bit_mask) : (ctx_ge2     & (~bit_mask));
        ctx_ge3     <= (count >= 3) ? (ctx_ge3     | bit_mask) : (ctx_ge3     & (~bit_mask));
        ctx_ge4     <= (count >= 4) ? (ctx_ge4     | bit_mask) : (ctx_ge4     & (~bit_mask));
    endmethod
    method Action release_ctx(HybridContextID ctx);
        Bit#(HybridContextCount) bit_mask = 1 << ctx;
        if ((ctx_nonzero & bit_mask) != 0) begin
            let cur = ctx_remaining.sub(ctx);
            let nxt = (cur > 0) ? (cur - 1) : 0;
            ctx_remaining.upd(ctx, nxt);
            ctx_nonzero <= (nxt >= 1) ? (ctx_nonzero | bit_mask) : (ctx_nonzero & (~bit_mask));
            ctx_ge2     <= (nxt >= 2) ? (ctx_ge2     | bit_mask) : (ctx_ge2     & (~bit_mask));
            ctx_ge3     <= (nxt >= 3) ? (ctx_ge3     | bit_mask) : (ctx_ge3     & (~bit_mask));
            ctx_ge4     <= (nxt >= 4) ? (ctx_ge4     | bit_mask) : (ctx_ge4     & (~bit_mask));
        end
    endmethod
    method Bool blocked_by_earlier_ctx(HybridContextID ctx);
        let {blocked, min_block} = blocking_ctx_info();
        return blocked && (ctx > min_block);
    endmethod
    method Bool has_active_ctx = tpl_1(blocking_ctx_info());
    method HybridContextID min_active_ctx = tpl_2(blocking_ctx_info());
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
    HybridContextID context_id;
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
    method Maybe#(HybridPending) eligible_for_ctx(
        Bit#(HybridMeshPorts) available,
        Vector#(HybridMeshPorts, Bool) has_active_ctx,
        Vector#(HybridMeshPorts, HybridContextID) min_active_ctx);
    method Bit#(HybridMeshPorts) armed_directions;
    method Vector#(HybridMeshPorts, HybridContextID) armed_min_ctx;
    method Action arm(HybridSourceID source, HybridAttempt setup_id);
    method Action remove(HybridSourceID source, HybridAttempt setup_id);
    method Action cancel(HybridSourceID source, HybridAttempt setup_id);
endinterface

module mkHybridPendingQueue(HybridPendingQueue#(capacity))
    provisos (Add#(1, spare, capacity));
    if (valueOf(HybridPendingConnections) > 20 || valueOf(HybridPendingConnections) < 1)
        error("Hybrid pending pool must have 1..20 local entries");
    HybridPendingEntry empty = HybridPendingEntry {source:unpack(0),setup_id:0,
        direction:0,context_id:0,valid:False,armed:False,next:31,previous:31};
    Reg#(Vector#(HybridLocalPendingSlots#(capacity),HybridPendingEntry)) entries <- mkReg(replicate(empty));
    Reg#(Vector#(HybridMeshPorts,HybridPendingIndex)) heads <- mkReg(replicate(31));
    Reg#(Vector#(HybridMeshPorts,HybridPendingIndex)) tails <- mkReg(replicate(31));
    Reg#(UInt#(5)) used <- mkReg(0);
    Reg#(HybridMeshDirIndex) turn <- mkReg(0);

    function HybridPending requestOf(HybridPendingEntry e);
        return HybridPending {source:e.source,setup_id:e.setup_id,
            incoming:unpack(zeroExtend(pack(e.direction))),context_id:e.context_id,armed:e.armed};
    endfunction
    function Maybe#(HybridPendingIndex) select_with_ctx(
            Bit#(HybridMeshPorts) available, Bool require_armed,
            Vector#(HybridMeshPorts, Bool) has_active_ctx,
            Vector#(HybridMeshPorts, HybridContextID) min_active_ctx);
        // Static-direction O(N) priority scan (zero dynamic Vector updates -> <1s in BSC).
        Vector#(HybridMeshPorts, Maybe#(HybridPendingIndex)) per_dir = replicate(tagged Invalid);
        for (Integer d = 0; d < valueOf(HybridMeshPorts); d = d + 1) begin
            Maybe#(HybridPendingIndex) cand = tagged Invalid;
            if (available[d] == 1) begin
                let h = heads[d];
                if (h != 31) begin
                    let he = entries[h];
                    if ((!require_armed || he.armed) &&
                        (!has_active_ctx[d] || he.context_id <= min_active_ctx[d]))
                        cand = tagged Valid h;
                end
                for (Integer i = 0; i < valueOf(HybridLocalPendingSlots#(capacity)); i = i + 1) begin
                    let e = entries[i];
                    if (!isValid(cand) && e.valid && e.direction == fromInteger(d) &&
                        (!require_armed || e.armed) &&
                        (!has_active_ctx[d] || e.context_id <= min_active_ctx[d]))
                        cand = tagged Valid fromInteger(i);
                end
            end
            per_dir[d] = cand;
        end
        Maybe#(HybridPendingIndex) result = tagged Invalid;
        for (Integer off = 0; off < valueOf(HybridMeshPorts); off = off + 1) begin
            UInt#(4) sum = zeroExtend(turn) + fromInteger(off);
            HybridMeshDirIndex d = truncate(sum >= fromInteger(valueOf(HybridMeshPorts)) ? sum - fromInteger(valueOf(HybridMeshPorts)) : sum);
            if (!isValid(result) && isValid(per_dir[d])) result = per_dir[d];
        end
        return result;
    endfunction
    function Maybe#(HybridPendingIndex) select(Bit#(HybridMeshPorts) available, Bool require_armed);
        return select_with_ctx(available, require_armed, replicate(False), replicate(0));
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
                direction:d,context_id:request.context_id,
                valid:True,armed:request.armed,next:31,previous:t[d]};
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
        for (Integer d=0;d<valueOf(HybridMeshPorts);d=d+1) begin
            Bool any_armed = False;
            for (Integer i=0;i<valueOf(HybridLocalPendingSlots#(capacity));i=i+1)
                if (entries[i].valid && entries[i].direction == fromInteger(d) && entries[i].armed)
                    any_armed = True;
            mask[d]=pack(any_armed);
        end
        return mask;
    endmethod
    method Vector#(HybridMeshPorts, HybridContextID) armed_min_ctx;
        Vector#(HybridMeshPorts, HybridContextID) mins = replicate(maxBound);
        for (Integer d = 0; d < valueOf(HybridMeshPorts); d = d + 1) begin
            HybridContextID best = maxBound;
            for (Integer i = 0; i < valueOf(HybridLocalPendingSlots#(capacity)); i = i + 1)
                if (entries[i].valid && entries[i].direction == fromInteger(d) && entries[i].armed &&
                    entries[i].context_id < best)
                    best = entries[i].context_id;
            mins[d] = best;
        end
        return mins;
    endmethod
    method Maybe#(HybridPending) eligible(Bit#(HybridMeshPorts) available);
        Maybe#(HybridPending) result = tagged Invalid;
        if (select(available,True) matches tagged Valid .index)
            result = tagged Valid requestOf(entries[index]);
        return result;
    endmethod
    method Maybe#(HybridPending) eligible_for_ctx(
            Bit#(HybridMeshPorts) available,
            Vector#(HybridMeshPorts, Bool) has_active_ctx,
            Vector#(HybridMeshPorts, HybridContextID) min_active_ctx);
        Maybe#(HybridPending) result = tagged Invalid;
        if (select_with_ctx(available, True, has_active_ctx, min_active_ctx) matches tagged Valid .index)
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
