package HybridVCRouter;
import Vector::*;
import FIFOF::*;
import GetPut::*;
import RWire::*;
import ConfigReg::*;
import Assert::*;
import CommitIfc::*;
import Parameters::*;
import Types::*;
import HybridVCTypes::*;

interface HybridDataIngress;
    // Direct links must test ready[flit.vc] before unguarded put. Permissions
    // are conservative (beginning of cycle), so direct links cannot form an
    // unbounded combinational credit chain.
    method Bit#(HybridDataVCs) ready;
    method Action put(HybridDataFlit flit);
    // A boundary stage reserves the receiver's slot BEFORE storing a flit.
    // reservation_ready includes this bank's committed dequeue this cycle;
    // the stage breaks the data dependency, keeping that bypass local.
    method Bit#(HybridDataVCs) reservation_ready;
    method Action reserve(HybridVCID vc);
    method Action put_reserved(HybridDataFlit flit);
    // Optional registered boundary: one pulse per committed bank dequeue.
    // The adapter, not a remote readiness snapshot, accounts outstanding flits.
    method Bit#(HybridDataVCs) returned;
    method Action boundary_held(Bit#(HybridDataVCs) mask);
endinterface

// Distinct physical permission ports preserve four-way concurrency across a
// synthesis boundary. The public wrapper keeps the direction-valued helper.
interface HybridVCRouterCore;
    // Optional once before bindings, reservations or payload traffic.
    method Action set_location(Location location);
    interface Vector#(4, HybridDataIngress) mesh_in;
    interface Vector#(4, SendCommit#(HybridDataFlit)) mesh_out;
    interface Vector#(4, FIFOF#(HybridDataFlit)) local_in;
    interface Vector#(4, SendCommit#(HybridDataFlit)) local_out;
    interface Vector#(4, Put#(Bit#(HybridDataVCs))) downstream_permissions;
    method Action destination_ready(Bit#(4) mask);
    method Action set_binding(HybridDirection incoming, HybridVCID vc, Maybe#(HybridBinding) binding);
endinterface

interface HybridVCRouter;
    method Action set_location(Location location);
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

(* synthesize *)
module mkHybridVCRouterCore#(Location initial_location)(HybridVCRouterCore);
    Reg#(Maybe#(Location)) relocated <- mkConfigReg(tagged Invalid);
    Location location=fromMaybe(initial_location,relocated);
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
    Vector#(4, RWire#(HybridVCID)) reservations <- replicateM(mkRWire);
    Vector#(4, Wire#(Bool)) reserved_arrival <- replicateM(mkDWire(False));
    Vector#(4, Vector#(HybridDataVCs, Reg#(UInt#(TLog#(TAdd#(HybridVCDepth, 1)))))) used_slots <-
        replicateM(replicateM(mkReg(0)));
    Vector#(4, Vector#(HybridDataVCs, Reg#(UInt#(TLog#(TAdd#(HybridVCDepth, 1)))))) promised_slots <-
        replicateM(replicateM(mkReg(0)));
    Vector#(4, Vector#(HybridDataVCs, PulseWire)) enqueued <- replicateM(replicateM(mkPulseWire));
    Vector#(4, Vector#(HybridDataVCs, PulseWire)) dequeued <- replicateM(replicateM(mkPulseWire));
    Vector#(4, Wire#(Bit#(HybridDataVCs))) permissions <- replicateM(mkDWire(0));
    Vector#(4, Wire#(Bit#(HybridDataVCs))) boundary_occupancy <- replicateM(mkDWire(0));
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
                    $display("HYBRID_ROUTER_INVALID owner_or_epoch direction=%0d vc=%0d location=(%0d,%0d)",
                        d, v, location.x, location.y);
                    $display("HYBRID_ROUTER_FLIT epoch=%0d mode_epoch=%0d sequence=%0d key=",
                        f.allocation_epoch, f.mode_epoch, f.sequence_number, fshow(f.key));
                    if (v < valueOf(HybridPrivateVCs))
                        $display("HYBRID_ROUTER_BINDING ", fshow(bindings[d][v]));
                    $finish(1);
                end else begin
                    banks[d][v].enq(f);
                    enqueued[d][v].send;
                end
            endrule
            rule account_slots;
                Bool reserve_now = False;
                if (reservations[d].wget matches tagged Valid .vc)
                    reserve_now = vc == fromInteger(v);
                Bool consume_promise = enqueued[d][v] && reserved_arrival[d];
                UInt#(32) total = zeroExtend(used_slots[d][v]) + zeroExtend(promised_slots[d][v]);
                if ((reserve_now && total >= fromInteger(valueOf(HybridVCDepth)) && !dequeued[d][v]) ||
                    (consume_promise && promised_slots[d][v] == 0)) begin
                    $display("FATAL hybrid boundary reservation violation direction=%0d vc=%0d", d, v);
                    $finish(1);
                end
                used_slots[d][v] <= used_slots[d][v] + (enqueued[d][v] ? 1 : 0) - (dequeued[d][v] ? 1 : 0);
                promised_slots[d][v] <= promised_slots[d][v] + (reserve_now ? 1 : 0) - (consume_promise ? 1 : 0);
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
                if (take) begin
                    banks[d][v].deq;
                    dequeued[d][v].send;
                end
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
    Vector#(4, Put#(Bit#(HybridDataVCs))) permission_ifc = newVector;
    Vector#(8, SendCommit#(HybridDataFlit)) output_ifc = newVector;
    for (Integer d = 0; d < 4; d = d + 1) begin
        permission_ifc[d] = interface Put;
            method Action put(Bit#(HybridDataVCs) mask);
                permissions[d] <= mask;
            endmethod
        endinterface;
        ingress_ifc[d] = interface HybridDataIngress;
            method Bit#(HybridDataVCs) ready;
                Bit#(HybridDataVCs) mask = 0;
                for (Integer v = 0; v < valueOf(HybridDataVCs); v = v + 1) begin
                    UInt#(32) total = zeroExtend(used_slots[d][v]) + zeroExtend(promised_slots[d][v]);
                    mask[v] = pack(banks[d][v].notFull && total < fromInteger(valueOf(HybridVCDepth)));
                end
                return mask;
            endmethod
            method Action put(HybridDataFlit f);
                incoming[d].wset(f);
            endmethod
            method Bit#(HybridDataVCs) reservation_ready;
                Bit#(HybridDataVCs) mask = 0;
                for (Integer v = 0; v < valueOf(HybridDataVCs); v = v + 1) begin
                    UInt#(32) total = zeroExtend(used_slots[d][v]) + zeroExtend(promised_slots[d][v]);
                    mask[v] = pack(total < fromInteger(valueOf(HybridVCDepth)) || dequeued[d][v]);
                end
                return mask;
            endmethod
            method Action reserve(HybridVCID vc);
                reservations[d].wset(vc);
            endmethod
            method Action put_reserved(HybridDataFlit f);
                incoming[d].wset(f);
                reserved_arrival[d] <= True;
            endmethod
            method Bit#(HybridDataVCs) returned;
                Bit#(HybridDataVCs) mask = 0;
                for (Integer v = 0; v < valueOf(HybridDataVCs); v = v + 1)
                    mask[v] = pack(dequeued[d][v]);
                return mask;
            endmethod
            method Action boundary_held(Bit#(HybridDataVCs) mask);
                boundary_occupancy[d] <= mask;
            endmethod
        endinterface;
    end
    for (Integer o = 0; o < 8; o = o + 1) begin
        output_ifc[o] = interface SendCommit;
            method HybridDataFlit dataout if (isValid(selected[o].wget));
                return tpl_2(fromMaybe(?, selected[o].wget));
            endmethod
            method Action ack;
                committed[o].send;
            endmethod
        endinterface;
    end
    method Action set_location(Location here) if(!isValid(relocated));
        relocated<=tagged Valid here;
    endmethod
    interface mesh_in = ingress_ifc;
    interface mesh_out = take(output_ifc);
    interface local_in = injection;
    interface local_out = drop(output_ifc);
    interface downstream_permissions = permission_ifc;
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
                        Bool promised_now = False;
                        if (reservations[d].wget matches tagged Valid .rv)
                            promised_now = rv == fromInteger(v);
                        if ((occupied[d][v] || arriving || promised_slots[d][v] != 0 || promised_now || boundary_occupancy[d][v] == 1) && binding != bindings[d][v]) begin
                            $display("HYBRID_ROUTER_INVALID binding_not_empty direction=%0d vc=%0d", d, v);
                            $finish(1);
                        end else if (binding != bindings[d][v]) bindings[d][v] <= binding;
                    end
        end
    endmethod
endmodule

module mkHybridVCRouter#(Location location)(HybridVCRouter);
    HybridVCRouterCore core <- mkHybridVCRouterCore(location);
    method Action set_location(Location here)=core.set_location(here);
    interface mesh_in = core.mesh_in;
    interface mesh_out = core.mesh_out;
    interface local_in = core.local_in;
    interface local_out = core.local_out;
    method Action downstream_ready(HybridDirection direction, Bit#(HybridDataVCs) mask);
        for (Integer d = 0; d < 4; d = d + 1)
            if (direction == unpack(fromInteger(d))) core.downstream_permissions[d].put(mask);
    endmethod
    method Action destination_ready(Bit#(4) mask) = core.destination_ready(mask);
    method Action set_binding(HybridDirection incoming, HybridVCID vc, Maybe#(HybridBinding) binding)
        = core.set_binding(incoming, vc, binding);
endmodule
endpackage
