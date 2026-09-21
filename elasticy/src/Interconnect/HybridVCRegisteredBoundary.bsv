package HybridVCRegisteredBoundary;
import Vector::*;
import RWire::*;
import HybridVCTypes::*;
import HybridVCRouter::*;

// One forward transport cycle and one reverse feedback cycle. Credits cover
// unchanged bank storage plus one shared receiving skid slot per data VC in
// aggregate. A VC may temporarily occupy multiple shared slots.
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
        replicateM(mkReg(fromInteger(valueOf(HybridVCDepth) + 1)));
    Wire#(Bit#(HybridDataVCs)) feedback <- mkDWire(0);
    RWire#(HybridVCID) consumed <- mkRWire;
    for (Integer v = 0; v < valueOf(HybridDataVCs); v = v + 1) begin
        rule account;
            Bool inc = feedback[v] == 1;
            Bool dec = consumed.wget == tagged Valid fromInteger(v);
            // Validate credit BEFORE the concurrent send: a duplicated return
            // must not be hidden by an otherwise valid outgoing transfer.
            if ((inc && available[v] == fromInteger(valueOf(HybridVCDepth) + 1)) ||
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
            empty = empty && available[v] == fromInteger(valueOf(HybridVCDepth) + 1);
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

typedef UInt#(TLog#(TAdd#(HybridDataVCs, 1))) HybridSkidCount;

module mkHybridRegisteredIngress#(HybridDataIngress destination)(HybridRegisteredIngress);
    Reg#(Vector#(HybridDataVCs, Maybe#(HybridDataFlit))) pool <-
        mkReg(replicate(tagged Invalid));
    Reg#(HybridSkidCount) used <- mkReg(0);
    Vector#(HybridDataVCs, Reg#(UInt#(32))) received <- replicateM(mkReg(0));
    RWire#(HybridDataFlit) incoming <- mkRWire;

    // The pool has N payload slots for N data VCs. If it is full and no
    // stored flit has a ready bank, every represented VC has a full D-slot
    // bank. Per-VC D+1 credits then permit at most one pool/in-flight flit
    // for each represented VC; N entries imply N distinct full VCs and no
    // further legal arrival. Otherwise an eligible old flit is removed this
    // cycle before the arrival is appended. Oldest-eligible selection avoids
    // head-of-line blocking and prevents fresh traffic starving old backlog.
    rule transfer;
        let old = pool;
        let count = used;
        Bool found = False;
        HybridSkidCount selected = 0;
        for (Integer i = 0; i < valueOf(HybridDataVCs); i = i + 1) begin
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

        Vector#(HybridDataVCs, Maybe#(HybridDataFlit)) next = old;
        HybridSkidCount next_count = count;
        if (found) begin
            for (Integer i = 0; i < valueOf(HybridDataVCs)-1; i = i + 1)
                if (fromInteger(i) >= selected) next[i] = old[i+1];
            next[valueOf(HybridDataVCs)-1] = tagged Invalid;
            next_count = count - 1;
        end
        if (incoming.wget matches tagged Valid .f) begin
            if (!validClass(f)) begin
                $display("FATAL registered boundary invalid class or VC"); $finish(1);
            end else if (found || !isValid(deliver)) begin
                if (next_count == fromInteger(valueOf(HybridDataVCs))) begin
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
            if (inc && received[v] >= fromInteger(valueOf(HybridVCDepth)+1)) begin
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
        for (Integer i = 0; i < valueOf(HybridDataVCs); i = i + 1)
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
endpackage
