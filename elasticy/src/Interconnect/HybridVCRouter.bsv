package HybridVCRouter;
import Vector::*;
import FIFOF::*;
import RWire::*;
import Assert::*;
import CommitIfc::*;
import Parameters::*;
import Types::*;
import HybridVCTypes::*;

interface HybridDataIngress;
    method Bit#(HybridDataVCs) ready;
    method Action put(HybridDataFlit flit);
endinterface

interface HybridVCRouter;
    interface Vector#(4, HybridDataIngress) mesh_in;
    interface Vector#(4, SendCommit#(HybridDataFlit)) mesh_out;
    interface Vector#(4, FIFOF#(HybridDataFlit)) local_in;
    interface Vector#(4, SendCommit#(HybridDataFlit)) local_out;
    method Action downstream_ready(HybridDirection direction, Bit#(HybridDataVCs) mask);
    method Action destination_ready(Bit#(4) mask);
    method Action set_binding(HybridDirection incoming, HybridVCID vc, Maybe#(HybridBinding) binding);
endinterface

typedef TAdd#(TMul#(4, HybridDataVCs), 4) HybridRouterInputs;
typedef UInt#(TLog#(HybridRouterInputs)) HybridInputIndex;

function Bool validClass(HybridDataFlit f);
    UInt#(32) vc = unpack(zeroExtend(f.vc));
    return vc < fromInteger(valueOf(HybridDataVCs)) &&
        (f.private_mode == (vc < fromInteger(valueOf(HybridPrivateVCs))));
endfunction

module mkHybridVCRouter#(Location location)(HybridVCRouter);
    staticAssert(valueOf(HybridPrivateVCs) > 0 && valueOf(HybridE2EVCs) > 0,
                 "Hybrid router requires both private and fallback VCs");
    staticAssert(valueOf(HybridVCDepth) > 0 &&
                 valueOf(HybridVCDepth) * valueOf(HybridDataVCs) == valueOf(HybridDirectionSlots),
                 "Hybrid router slots must divide evenly among VCs");
    Vector#(4, Vector#(HybridDataVCs, FIFOF#(HybridDataFlit))) banks <-
        replicateM(replicateM(mkSizedFIFOF(valueOf(HybridVCDepth))));
    Vector#(4, FIFOF#(HybridDataFlit)) injection <- replicateM(mkSizedFIFOF(2));
    Vector#(4, Vector#(HybridPrivateVCs, Reg#(Maybe#(HybridBinding)))) bindings <-
        replicateM(replicateM(mkReg(tagged Invalid)));
    Vector#(4, Vector#(HybridPrivateVCs, Wire#(Bool))) occupied <-
        replicateM(replicateM(mkDWire(False)));
    Vector#(4, RWire#(HybridDataFlit)) incoming <- replicateM(mkRWire);
    Vector#(4, Wire#(Bit#(HybridDataVCs))) permissions <- replicateM(mkDWire(0));
    Wire#(Bit#(4)) destination <- mkDWire(0);

    // These wires are combinational snapshots, not additional payload slots.
    // A guarded first/enq/deq appears only in a statically selected bank rule.
    Vector#(HybridRouterInputs, RWire#(HybridDataFlit)) heads <- replicateM(mkRWire);
    Vector#(8, RWire#(Tuple2#(HybridInputIndex, HybridDataFlit))) selected <- replicateM(mkRWire);
    Vector#(8, RWire#(HybridInputIndex)) selected_index <- replicateM(mkRWire);
    Vector#(8, Vector#(HybridRouterInputs, Wire#(Bool))) eligible_head <- replicateM(replicateM(mkDWire(False)));
    Vector#(8, PulseWire) committed <- replicateM(mkPulseWire);
    Vector#(8, Reg#(HybridInputIndex)) turn <- replicateM(mkReg(0));

    for (Integer d = 0; d < 4; d = d + 1) begin
        for (Integer v = 0; v < valueOf(HybridPrivateVCs); v = v + 1) begin
            // Snapshot occupancy before enqueue: a direct notEmpty read in
            // set_binding creates an enqueue/binding-read scheduling cycle.
            rule snapshot_occupancy;
                occupied[d][v] <= banks[d][v].notEmpty;
            endrule
        end
        rule validate_input (incoming[d].wget matches tagged Valid .f);
            if (!validClass(f)) begin
                $display("HYBRID_ROUTER_INVALID class_or_vc direction=%0d vc=%0d private=%0d", d, f.vc, f.private_mode);
                $finish(1);
            end
        endrule
        for (Integer v = 0; v < valueOf(HybridDataVCs); v = v + 1) begin
            Integer index = d * valueOf(HybridDataVCs) + v;
            rule enqueue_bank (incoming[d].wget matches tagged Valid .f &&& f.vc == fromInteger(v));
                Bool valid = validClass(f);
                if (v < valueOf(HybridPrivateVCs)) begin
                    let binding = bindings[d][v];
                    valid = valid && isValid(binding) && fromMaybe(?, binding).owner == f.key &&
                        fromMaybe(?, binding).allocation_epoch == f.allocation_epoch;
                end
                if (!valid) begin
                    $display("HYBRID_ROUTER_INVALID owner_or_epoch direction=%0d vc=%0d", d, v);
                    $finish(1);
                end else banks[d][v].enq(f);
            endrule
            rule snapshot_bank;
                let f = banks[d][v].first;
                if (v < valueOf(HybridPrivateVCs)) begin
                    if (bindings[d][v] matches tagged Valid .binding) begin
                        f.vc = binding.next_vc;
                        f.allocation_epoch = binding.next_allocation_epoch;
                        heads[index].wset(f);
                    end
                end else heads[index].wset(f);
            endrule
            rule dequeue_bank;
                Bool take = False;
                for (Integer o = 0; o < 8; o = o + 1)
                    if (selected[o].wget matches tagged Valid {.source, .f})
                        take = take || (committed[o] && source == fromInteger(index));
                if (take) banks[d][v].deq;
            endrule
        end
        Integer local_index = 4 * valueOf(HybridDataVCs) + d;
        rule snapshot_injection;
            let f = injection[d].first;
            if (!validClass(f)) begin
                $display("HYBRID_ROUTER_INVALID injection_class_or_vc port=%0d", d);
                $finish(1);
            end else heads[local_index].wset(f);
        endrule
        rule dequeue_injection;
            Bool take = False;
            for (Integer o = 0; o < 8; o = o + 1)
                if (selected[o].wget matches tagged Valid {.source, .f})
                    take = take || (committed[o] && source == fromInteger(local_index));
            if (take) injection[d].deq;
        endrule
    end

    for (Integer o = 0; o < 8; o = o + 1) begin
        for (Integer i = 0; i < valueOf(HybridRouterInputs); i = i + 1) begin
            rule candidate;
                let head = heads[i].wget;
                let f = fromMaybe(?, head);
                HybridDirection route = hybridRoute(location, f.key.target, False);
                Bool executable = False;
                if (o < 4)
                    executable = route == unpack(fromInteger(o)) && permissions[o][f.vc] == 1;
                else
                    executable = route == HLocal && f.key.target_port.pid == fromInteger(o - 4) &&
                                 destination[o - 4] == 1;
                eligible_head[o][i] <= isValid(head) && executable;
            endrule
        end
        rule arbitrate;
            Bit#(HybridRouterInputs) eligible = 0;
            Bit#(HybridRouterInputs) after_turn = 0;
            // Two linear priority encoders implement circular priority. Keeping
            // the flit out of the encoder avoids duplicating wide payload muxes.
            for (Integer i = valueOf(HybridRouterInputs) - 1; i >= 0; i = i - 1) begin
                eligible[i] = pack(eligible_head[o][i]);
                after_turn[i] = eligible[i] & pack(fromInteger(i) >= turn[o]);
            end
            let choices = after_turn != 0 ? after_turn : eligible;
            HybridInputIndex source = truncate(countZerosLSB(choices));
            if (choices != 0) selected_index[o].wset(source);
        endrule
        rule select_payload (selected_index[o].wget matches tagged Valid .source);
            Vector#(HybridRouterInputs, HybridDataFlit) values = newVector;
            for (Integer i = 0; i < valueOf(HybridRouterInputs); i = i + 1)
                values[i] = fromMaybe(?, heads[i].wget);
            selected[o].wset(tuple2(source, values[source]));
        endrule
        rule advance_turn (committed[o] &&& selected[o].wget matches tagged Valid {.source, .f});
            turn[o] <= source == fromInteger(valueOf(HybridRouterInputs) - 1) ? 0 : source + 1;
        endrule
    end

    Vector#(4, HybridDataIngress) ingress_ifc = newVector;
    Vector#(8, SendCommit#(HybridDataFlit)) output_ifc = newVector;
    for (Integer d = 0; d < 4; d = d + 1) begin
        ingress_ifc[d] = interface HybridDataIngress;
            method Bit#(HybridDataVCs) ready;
                Bit#(HybridDataVCs) mask = 0;
                for (Integer v = 0; v < valueOf(HybridDataVCs); v = v + 1)
                    mask[v] = pack(banks[d][v].notFull);
                return mask;
            endmethod
            method Action put(HybridDataFlit f);
                incoming[d].wset(f);
            endmethod
        endinterface;
    end
    for (Integer o = 0; o < 8; o = o + 1) begin
        output_ifc[o] = interface SendCommit;
            method HybridDataFlit dataout if (isValid(selected[o].wget));
                return tpl_2(fromMaybe(?, selected[o].wget));
            endmethod
            method Action ack if (isValid(selected[o].wget));
                committed[o].send;
            endmethod
        endinterface;
    end
    interface mesh_in = ingress_ifc;
    interface mesh_out = take(output_ifc);
    interface local_in = injection;
    interface local_out = drop(output_ifc);
    method Action downstream_ready(HybridDirection direction, Bit#(HybridDataVCs) mask);
        for (Integer d = 0; d < 4; d = d + 1)
            if (direction == unpack(fromInteger(d))) permissions[d] <= mask;
    endmethod
    method Action destination_ready(Bit#(4) mask);
        destination <= mask;
    endmethod
    method Action set_binding(HybridDirection incoming_direction, HybridVCID vc, Maybe#(HybridBinding) binding);
        UInt#(32) vc_number = unpack(zeroExtend(vc));
        if (incoming_direction == HLocal || vc_number >= fromInteger(valueOf(HybridPrivateVCs))) begin
            $display("HYBRID_ROUTER_INVALID protected_binding");
            $finish(1);
        end else begin
            for (Integer d = 0; d < 4; d = d + 1)
                for (Integer v = 0; v < valueOf(HybridPrivateVCs); v = v + 1)
                    if (incoming_direction == unpack(fromInteger(d)) && vc == fromInteger(v)) begin
                        // Duplicate control commits are harmless; changing an
                        // occupied bank would reinterpret payload ownership.
                        let arrival = incoming[d].wget;
                        Bool arriving = isValid(arrival) && fromMaybe(?, arrival).vc == fromInteger(v);
                        if ((occupied[d][v] || arriving) && binding != bindings[d][v]) begin
                            $display("HYBRID_ROUTER_INVALID binding_not_empty direction=%0d vc=%0d", d, v);
                            $finish(1);
                        end else if (binding != bindings[d][v]) bindings[d][v] <= binding;
                    end
        end
    endmethod
endmodule
endpackage
