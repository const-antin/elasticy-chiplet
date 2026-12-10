package HybridVCRegisteredBoundary;
import Vector::*;
import RWire::*;
import FIFOF::*;
import HybridVCTypes::*;
import HybridVCRouter::*;

// Credits cover unchanged router banks plus boundary-only skid storage.
// Each VC reserves HybridBoundaryExtraSlots additional slots. The aggregate
// pool is sufficient even when every VC and the receiver are stalled.
// No payload is retained in this transmitter ledger. Transport owns its
// separately accounted one-cycle in-flight flit.
interface HybridBoundaryCredits;
    method Bit#(HybridDataVCs) ready;
    method Bool idle;
    method Action returned(Bit#(HybridDataVCs) mask);
    method Action sent(HybridVCID vc);
endinterface

module mkHybridBoundaryCredits(HybridBoundaryCredits);
    Vector#(HybridDataVCs, Reg#(UInt#(32))) available <-
        replicateM(mkReg(fromInteger(valueOf(HybridVCDepth) + valueOf(HybridBoundaryExtraSlots))));
    Wire#(Bit#(HybridDataVCs)) feedback <- mkDWire(0);
    RWire#(HybridVCID) consumed <- mkRWire;
    for (Integer v = 0; v < valueOf(HybridDataVCs); v = v + 1) begin
        rule account;
            Bool inc = feedback[v] == 1;
            Bool dec = consumed.wget == tagged Valid fromInteger(v);
            // Validate credit BEFORE the concurrent send: a duplicated return
            // must not be hidden by an otherwise valid outgoing transfer.
            if ((inc && available[v] == fromInteger(valueOf(HybridVCDepth) + valueOf(HybridBoundaryExtraSlots))) ||
                (dec && available[v] == 0 && !inc)) begin
                $display("FATAL registered boundary credit violation vc=%0d", v);
                $finish(1);
            end
            available[v] <= available[v] + (inc ? 1 : 0) - (dec ? 1 : 0);
        endrule
    end
    method Bit#(HybridDataVCs) ready;
        Bit#(HybridDataVCs) mask = 0;
        for (Integer v = 0; v < valueOf(HybridDataVCs); v = v + 1)
            mask[v] = pack(available[v] != 0 || feedback[v] == 1);
        return mask;
    endmethod
    method Action returned(Bit#(HybridDataVCs) mask); feedback <= mask; endmethod
    method Bool idle;
        Bool empty = !isValid(consumed.wget);
        for (Integer v = 0; v < valueOf(HybridDataVCs); v = v + 1)
            empty = empty && available[v] == fromInteger(valueOf(HybridVCDepth) + valueOf(HybridBoundaryExtraSlots));
        return empty;
    endmethod
    method Action sent(HybridVCID vc);
        UInt#(32) vc_number = unpack(zeroExtend(vc));
        if (vc_number >= fromInteger(valueOf(HybridDataVCs))) begin
            $display("FATAL registered boundary invalid VC"); $finish(1);
        end
        consumed.wset(vc);
    endmethod
endmodule

interface HybridRegisteredIngress;
    // Arrival is already backed by an upstream credit. No retry/rejection.
    method Action put(HybridDataFlit flit);
    method Bit#(HybridDataVCs) returned;
    // Only the local pool and current arrival are empty. This says nothing
    // about destination banks or flits still in the forward transport, and
    // is not an in-flight/rebind fence.
    method Bool idle;
endinterface

typedef UInt#(TLog#(TAdd#(HybridBoundarySkidSlots, 1))) HybridSkidCount;

module mkHybridRegisteredIngressShared#(HybridDataIngress destination)(HybridRegisteredIngress);
    Reg#(Vector#(HybridBoundarySkidSlots, Maybe#(HybridDataFlit))) pool <-
        mkReg(replicate(tagged Invalid));
    Reg#(HybridSkidCount) used <- mkReg(0);
    Vector#(HybridDataVCs, Reg#(UInt#(32))) received <- replicateM(mkReg(0));
    RWire#(HybridDataFlit) incoming <- mkRWire;

    // Pool capacity is N*E, with D+E credits per VC and D bank slots.
    // If no bank can drain, each represented VC has at most E flits in the
    // pool or forward pipeline. A full pool therefore permits no further
    // legal arrival. Oldest-eligible selection preserves same-VC order.
    rule transfer;
        let old = pool;
        let count = used;
        Bool found = False;
        HybridSkidCount selected = 0;
        for (Integer i = 0; i < valueOf(HybridBoundarySkidSlots); i = i + 1) begin
            if (!found && fromInteger(i) < count && isValid(old[i])) begin
                let f = fromMaybe(?, old[i]);
                if (destination.ready[f.vc] == 1) begin
                    found = True;
                    selected = fromInteger(i);
                end
            end
        end
        Maybe#(HybridDataFlit) deliver = tagged Invalid;
        if (found) deliver = old[selected];
        else if (incoming.wget matches tagged Valid .f) begin
            if (validClass(f) && destination.ready[f.vc] == 1)
                deliver = tagged Valid f;
        end
        if (deliver matches tagged Valid .f) destination.put(f);

        Vector#(HybridBoundarySkidSlots, Maybe#(HybridDataFlit)) next = old;
        HybridSkidCount next_count = count;
        if (found) begin
            for (Integer i = 0; i < valueOf(HybridBoundarySkidSlots)-1; i = i + 1)
                if (fromInteger(i) >= selected) next[i] = old[i+1];
            next[valueOf(HybridBoundarySkidSlots)-1] = tagged Invalid;
            next_count = count - 1;
        end
        if (incoming.wget matches tagged Valid .f) begin
            if (!validClass(f)) begin
                $display("FATAL registered boundary invalid class or VC"); $finish(1);
            end else if (found || !isValid(deliver)) begin
                if (next_count == fromInteger(valueOf(HybridBoundarySkidSlots))) begin
                    // put has no guard: overflow must be diagnosed, not lost.
                    $display("FATAL registered boundary skid overflow vc=%0d", f.vc);
                    $finish(1);
                end else begin
                    next[next_count] = tagged Valid f;
                    next_count = next_count + 1;
                end
            end
        end
        pool <= next;
        used <= next_count;
    endrule
    for (Integer v = 0; v < valueOf(HybridDataVCs); v = v + 1) begin
        rule account_receive;
            Bool inc = False;
            if (incoming.wget matches tagged Valid .f)
                inc = f.vc == fromInteger(v);
            Bool dec = destination.returned[v] == 1;
            // The ledger counts bank + pool occupancy, not pool occupancy
            // alone. A concurrent dequeue cannot authorize an extra arrival:
            // its returned credit has yet to cross the reverse register.
            if (inc && received[v] >= fromInteger(valueOf(HybridVCDepth)+valueOf(HybridBoundaryExtraSlots))) begin
                $display("FATAL registered boundary skid overflow vc=%0d", v);
                $finish(1);
            end
            if (dec && received[v] == 0) begin
                $display("FATAL registered boundary receive underflow vc=%0d", v);
                $finish(1);
            end
            received[v] <= received[v] + (inc ? 1 : 0) - (dec ? 1 : 0);
        endrule
    end
    rule protect_bindings;
        Bit#(HybridDataVCs) held = 0;
        for (Integer i = 0; i < valueOf(HybridBoundarySkidSlots); i = i + 1)
            if (fromInteger(i) < used && isValid(pool[i])) begin
                let f = fromMaybe(?, pool[i]);
                held[f.vc] = 1;
            end
        if (incoming.wget matches tagged Valid .f)
            if (validClass(f)) held[f.vc] = 1;
        destination.boundary_held(held);
    endrule
    method Action put(HybridDataFlit f); incoming.wset(f); endmethod
    method Bit#(HybridDataVCs) returned = destination.returned;
    method Bool idle;
        return used == 0 && !isValid(incoming.wget);
    endmethod
endmodule
// Pipeline-capable receiver: independent VC FIFOs avoid a large payload
// shifting/mux network. Round robin among ready VCs prevents starvation.
module mkHybridRegisteredIngressBuffered#(HybridDataIngress destination)(HybridRegisteredIngress);
    Vector#(HybridDataVCs,FIFOF#(HybridDataFlit)) queues <-
        replicateM(mkSizedFIFOF(valueOf(HybridBoundaryDataWindow)));
    Vector#(HybridDataVCs,Reg#(UInt#(32))) received <- replicateM(mkReg(0));
    Reg#(HybridVCID) cursor <- mkReg(0);
    RWire#(HybridDataFlit) incoming <- mkRWire;
    Wire#(Maybe#(HybridVCID)) selected <- mkDWire(tagged Invalid);
    rule choose;
        Bool found = False;
        HybridVCID candidate = cursor;
        for (Integer offset=0; offset<valueOf(HybridDataVCs); offset=offset+1) begin
            if (!found && queues[candidate].notEmpty && destination.ready[candidate]==1) begin
                selected <= tagged Valid candidate;
                found = True;
            end
            candidate = candidate==fromInteger(valueOf(HybridDataVCs)-1) ? 0 : candidate+1;
        end
    endrule
    for (Integer v=0; v<valueOf(HybridDataVCs); v=v+1) begin
        rule deliver(selected == tagged Valid fromInteger(v));
            destination.put(queues[v].first);
            queues[v].deq;
            cursor <= fromInteger(v==valueOf(HybridDataVCs)-1 ? 0 : v+1);
        endrule
        rule accept(incoming.wget matches tagged Valid .f &&& f.vc==fromInteger(v));
            // Every arrival owns one of this VC's finite outstanding credits.
            if (!queues[v].notFull) begin
                $display("FATAL registered pipeline FIFO overflow vc=%0d",v); $finish(1);
            end else queues[v].enq(f);
        endrule
        rule account;
            Bool inc = False;
            if (incoming.wget matches tagged Valid .f) inc = f.vc==fromInteger(v);
            Bool dec = destination.returned[v]==1;
            if ((inc && received[v]>=fromInteger(valueOf(HybridBoundaryDataWindow))) ||
                (dec && received[v]==0)) begin
                $display("FATAL registered pipeline receive credit violation vc=%0d",v); $finish(1);
            end
            received[v] <= received[v]+(inc ? 1 : 0)-(dec ? 1 : 0);
        endrule
    end
    rule protect_bindings;
        Bit#(HybridDataVCs) held=0;
        for (Integer v=0; v<valueOf(HybridDataVCs); v=v+1)
            held[v]=pack(queues[v].notEmpty);
        if (incoming.wget matches tagged Valid .f)
            if (validClass(f)) held[f.vc]=1;
        destination.boundary_held(held);
    endrule
    method Action put(HybridDataFlit f);
        if (!validClass(f)) begin
            $display("FATAL registered pipeline invalid class or VC"); $finish(1);
        end
        incoming.wset(f);
    endmethod
    method Bit#(HybridDataVCs) returned = destination.returned;
    method Bool idle;
        Bool empty = !isValid(incoming.wget);
        for (Integer v=0; v<valueOf(HybridDataVCs); v=v+1)
            empty = empty && !queues[v].notEmpty;
        return empty;
    endmethod
endmodule

module mkHybridRegisteredIngress#(HybridDataIngress destination)(HybridRegisteredIngress);
    if (valueOf(HybridBoundaryExtraSlots)==1) begin
        let ingress <- mkHybridRegisteredIngressShared(destination);
        return ingress;
    end else begin
        let ingress <- mkHybridRegisteredIngressBuffered(destination);
        return ingress;
    end
endmodule
endpackage
