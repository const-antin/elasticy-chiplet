package HybridVCSetupPending;
import Vector::*;
import HybridVCTypes::*;
import HybridVCProtocol::*;
import HybridVCAllocation::*;

// Setup only uses these five queue operations. Each leaf is a separately
// synthesized 16-record metadata table, not an inlined capacity-wide vector.
interface HybridSetupPending#(numeric type capacity);
    method Bool can_enq(HybridConnectionKey key);
    method Action enq(HybridPending request);
    method Maybe#(HybridPending) eligible(Bit#(HybridMeshPorts) available);
    method Action arm(HybridConnectionKey key, HybridCounter setup_id);
    method Action remove(HybridConnectionKey key, HybridCounter setup_id);
    method Action cancel_through(HybridConnectionKey key, HybridCounter setup_id);
endinterface

interface HybridPendingLeaf;
    method Bool can_enq(HybridConnectionKey key);
    method Bool contains(HybridConnectionKey key);
    method Bool has_room;
    method Action enq(HybridPending request);
    method Maybe#(HybridPending) eligible(Bit#(HybridMeshPorts) available);
    method Action arm(HybridConnectionKey key, HybridCounter setup_id);
    method Action remove(HybridConnectionKey key, HybridCounter setup_id);
    method Action cancel_through(HybridConnectionKey key, HybridCounter setup_id);
endinterface

module mkHybridPendingLeafSized#(Bit#(capacity) shape)(HybridPendingLeaf)
    provisos (Add#(1, spare, capacity));
    HybridPendingQueue#(capacity) queue <- mkHybridPendingQueue;
    method Bool can_enq(HybridConnectionKey key) = queue.can_enq(key);
    method Bool contains(HybridConnectionKey key) = queue.contains(key);
    method Bool has_room = queue.count < fromInteger(valueOf(capacity));
    method Action enq(HybridPending request) = queue.enq(request);
    method Maybe#(HybridPending) eligible(Bit#(HybridMeshPorts) available) = queue.eligible(available);
    method Action arm(HybridConnectionKey key, HybridCounter setup_id) = queue.arm(key, setup_id);
    method Action remove(HybridConnectionKey key, HybridCounter setup_id) = queue.remove(key, setup_id);
    method Action cancel_through(HybridConnectionKey key, HybridCounter setup_id) =
        queue.cancel_through(key, setup_id);
endmodule

// Full banks retain a synthesis boundary. A final partial bank contains only
// the remaining records, so non-multiple capacities do not fall back to one
// capacity-wide table or silently allocate extra waiting records.
(* synthesize *)
module mkHybridPendingLeaf(HybridPendingLeaf);
    Bit#(16) shape = 0;
    let leaf <- mkHybridPendingLeafSized(shape);
    return leaf;
endmodule

typedef struct {
    UInt#(TMax#(1, TLog#(banks))) bank;
    HybridPending request;
} HybridBankChoice#(numeric type banks) deriving (Bits);

module mkHybridSetupPendingBanked(HybridSetupPending#(capacity));
    Vector#(TMax#(1, TDiv#(capacity, 16)), HybridPendingLeaf) leaves = newVector;
    for (Integer i = 0; i < valueOf(TMax#(1, TDiv#(capacity, 16))); i = i + 1) begin
        if (i == valueOf(TDiv#(capacity, 16)) - 1 && valueOf(capacity) % 16 != 0) begin
            Bit#(TMax#(1, TSub#(capacity, TMul#(TSub#(TDiv#(capacity, 16), 1), 16)))) shape = 0;
            leaves[i] <- mkHybridPendingLeafSized(shape);
        end else leaves[i] <- mkHybridPendingLeaf;
    end
    function Maybe#(HybridBankChoice#(TMax#(1, TDiv#(capacity, 16)))) pickOlder(
        Maybe#(HybridBankChoice#(TMax#(1, TDiv#(capacity, 16)))) left,
        Maybe#(HybridBankChoice#(TMax#(1, TDiv#(capacity, 16)))) right);
        Maybe#(HybridBankChoice#(TMax#(1, TDiv#(capacity, 16)))) result = right;
        if (left matches tagged Valid .l) begin
            result = left;
            if (right matches tagged Valid .r) begin
                let a = l.request;
                let b = r.request;
                if (b.age < a.age ||
                    (b.age == a.age && pack(b.key) < pack(a.key)) ||
                    (b.age == a.age && pack(b.key) == pack(a.key) && r.bank < l.bank))
                    result = right;
            end
        end
        return result;
    endfunction
    method Bool can_enq(HybridConnectionKey key);
        Bool room = False;
        for (Integer i = 0; i < valueOf(TMax#(1, TDiv#(capacity, 16))); i = i + 1)
            room = room || leaves[i].can_enq(key);
        return room;
    endmethod
    method Action enq(HybridPending request);
        Maybe#(UInt#(TMax#(1, TLog#(TMax#(1, TDiv#(capacity, 16)))))) duplicate = tagged Invalid;
        Maybe#(UInt#(TMax#(1, TLog#(TMax#(1, TDiv#(capacity, 16)))))) vacant = tagged Invalid;
        // Existing records retain their leaf and physical slot even at full
        // capacity. A new key occupies the first leaf with a vacant slot.
        for (Integer i = 0; i < valueOf(TMax#(1, TDiv#(capacity, 16))); i = i + 1)
            if (!isValid(duplicate) && leaves[i].contains(request.key))
                duplicate = tagged Valid fromInteger(i);
        for (Integer i = 0; i < valueOf(TMax#(1, TDiv#(capacity, 16))); i = i + 1)
            if (!isValid(vacant) && leaves[i].has_room)
                vacant = tagged Valid fromInteger(i);
        let selected = isValid(duplicate) ? duplicate : vacant;
        for (Integer i = 0; i < valueOf(TMax#(1, TDiv#(capacity, 16))); i = i + 1)
            if (selected matches tagged Valid .bank &&& bank == fromInteger(i))
                leaves[i].enq(request);
        if (!isValid(selected)) begin
            $display("FATAL hybrid pending queue overflow: admission contract violated"); $finish(1);
        end
    endmethod
    method Maybe#(HybridPending) eligible(Bit#(HybridMeshPorts) available);
        Vector#(TMax#(1, TDiv#(capacity, 16)), Maybe#(HybridBankChoice#(TMax#(1, TDiv#(capacity, 16))))) choices = newVector;
        for (Integer i = 0; i < valueOf(TMax#(1, TDiv#(capacity, 16))); i = i + 1) begin
            choices[i] = tagged Invalid;
            if (leaves[i].eligible(available) matches tagged Valid .request)
                choices[i] = tagged Valid HybridBankChoice {bank: fromInteger(i), request: request};
        end
        let winner = fold(pickOlder, choices);
        Maybe#(HybridPending) result = tagged Invalid;
        if (winner matches tagged Valid .choice) result = tagged Valid choice.request;
        return result;
    endmethod
    method Action arm(HybridConnectionKey key, HybridCounter setup_id);
        for (Integer i = 0; i < valueOf(TMax#(1, TDiv#(capacity, 16))); i = i + 1)
            leaves[i].arm(key, setup_id);
    endmethod
    method Action remove(HybridConnectionKey key, HybridCounter setup_id);
        for (Integer i = 0; i < valueOf(TMax#(1, TDiv#(capacity, 16))); i = i + 1)
            leaves[i].remove(key, setup_id);
    endmethod
    method Action cancel_through(HybridConnectionKey key, HybridCounter setup_id);
        for (Integer i = 0; i < valueOf(TMax#(1, TDiv#(capacity, 16))); i = i + 1)
            leaves[i].cancel_through(key, setup_id);
    endmethod
endmodule

module mkHybridSetupPendingFlat(HybridSetupPending#(capacity))
    provisos (Add#(1, spare, capacity));
    HybridPendingQueue#(capacity) queue <- mkHybridPendingQueue;
    method Bool can_enq(HybridConnectionKey key) = queue.can_enq(key);
    method Action enq(HybridPending request) = queue.enq(request);
    method Maybe#(HybridPending) eligible(Bit#(HybridMeshPorts) available) = queue.eligible(available);
    method Action arm(HybridConnectionKey key, HybridCounter setup_id) = queue.arm(key, setup_id);
    method Action remove(HybridConnectionKey key, HybridCounter setup_id) = queue.remove(key, setup_id);
    method Action cancel_through(HybridConnectionKey key, HybridCounter setup_id) =
        queue.cancel_through(key, setup_id);
endmodule

module mkHybridSetupPending(HybridSetupPending#(capacity))
    provisos (Add#(1, spare, capacity));
    HybridSetupPending#(capacity) queue;
    if (valueOf(capacity) >= 16)
        queue <- mkHybridSetupPendingBanked;
    else
        queue <- mkHybridSetupPendingFlat;
    return queue;
endmodule
endpackage
