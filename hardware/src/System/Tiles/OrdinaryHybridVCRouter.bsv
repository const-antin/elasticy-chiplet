package OrdinaryHybridVCRouter;
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import RWire::*;
import ConfigReg::*;
import Assert::*;
import CommitIfc::*;
import Parameters::*;
import Types::*;
import HybridVCTypes::*;

import HybridVCRouter::*;

// Distinct physical permission ports preserve four-way concurrency across a
// synthesis boundary. The public wrapper keeps the direction-valued helper.
interface OrdinaryHybridVCRouterCore;
    // Optional once before bindings, reservations or payload traffic.
    method Action set_location(Location location);
    interface Vector#(4, HybridDataIngress) mesh_in;
    interface Vector#(4, SendCommit#(HybridDataFlit)) mesh_out;
    interface Vector#(4, FIFOF#(HybridDataFlit)) local_in;
    interface Vector#(4, SendCommit#(HybridDataFlit)) local_out;
    interface Vector#(4, Put#(Bit#(HybridDataVCs))) downstream_permissions;
    method Action destination_ready(Bit#(4) mask);
    method Action destination_markers(Bit#(4) mask);
    method Action destination_owners(Vector#(4,Maybe#(HybridConnectionID)) owners);
    method Action set_binding(HybridDirection incoming, HybridVCID vc, HybridBindingChange change);
endinterface

interface OrdinaryHybridVCRouter;
    method Action set_location(Location location);
    interface Vector#(4, HybridDataIngress) mesh_in;
    interface Vector#(4, SendCommit#(HybridDataFlit)) mesh_out;
    interface Vector#(4, FIFOF#(HybridDataFlit)) local_in;
    interface Vector#(4, SendCommit#(HybridDataFlit)) local_out;
    method Action downstream_ready(HybridDirection direction, Bit#(HybridDataVCs) mask);
    method Action destination_ready(Bit#(4) mask);
    method Action destination_markers(Bit#(4) mask);
    method Action destination_owners(Vector#(4,Maybe#(HybridConnectionID)) owners);
    method Action set_binding(HybridDirection incoming, HybridVCID vc, HybridBindingChange change);
endinterface

typedef TAdd#(TMul#(4, HybridDataVCs), 4) OrdinaryHybridRouterInputs;
typedef TAdd#(4, 4) OrdinaryHybridRouterOutputs;
typedef UInt#(TLog#(OrdinaryHybridRouterInputs)) OrdinaryHybridInputIndex;

function Bool ordinary_validClass(HybridDataFlit f);
    UInt#(32) vc = unpack(zeroExtend(f.vc));
    return vc < fromInteger(valueOf(HybridDataVCs)) &&
        (f.private_mode == (vc < fromInteger(valueOf(HybridPrivateVCs))));
endfunction

// A received XY flit cannot reverse or turn from Y back into X. Encoding
// that structurally also removes impossible cyclic ready dependencies.
function Bool legalHybridTurn(Integer incoming, Integer output_port);
    return incoming>=4 || output_port>=4 ||
        (incoming==0 && output_port==1) || (incoming==1 && output_port==0) ||
        (incoming==2 && (output_port==3 || output_port==0 || output_port==1)) ||
        (incoming==3 && (output_port==2 || output_port==0 || output_port==1));
endfunction

// The implementation parameter is elaboration-time only. The two synthesized
// wrappers below expose identical ports; runtime relocation never selects FIFO
// types. Alternate mkPipelineFIFOF (twoSlotInputs=False) and 2-entry mkFIFOF
// (twoSlotInputs=True) across every direct mesh link, including cell seams,
// breaking forward bypass paths at every router while keeping 1 flit/cycle
// throughput and registered readiness on mkFIFOF nodes.
module mkHybridVCRouterCoreImpl#(Bool twoSlotInputs, Location initial_location)(OrdinaryHybridVCRouterCore);
    Reg#(Maybe#(Location)) relocated <- mkConfigReg(tagged Invalid);
    Location location=fromMaybe(initial_location,relocated);
    staticAssert(valueOf(HybridPrivateVCs) > 0 && valueOf(HybridE2EVCs) > 0,
                 "Hybrid router requires both private and fallback VCs");
    staticAssert(valueOf(HybridVCDepth) == 1 &&
                 valueOf(HybridVCDepth) * valueOf(HybridDataVCs) == valueOf(HybridDirectionSlots),
                 "Hybrid router requires one elastic slot per VC");
    Integer bank_depth = twoSlotInputs ? 2 : valueOf(HybridVCDepth);
    Vector#(4, Vector#(HybridDataVCs, FIFOF#(HybridDataFlit))) banks;
    if (twoSlotInputs) banks <- replicateM(replicateM(mkFIFOF));
    else banks <- replicateM(replicateM(mkPipelineFIFOF));
    Vector#(4, FIFOF#(HybridDataFlit)) injection <- replicateM(mkPipelineFIFOF);
    Vector#(4, Vector#(HybridPrivateVCs, Reg#(Maybe#(HybridBinding)))) bindings <-
        replicateM(replicateM(mkReg(tagged Invalid)));
    Vector#(4, Vector#(HybridPrivateVCs, Wire#(Bool))) occupied <-
        replicateM(replicateM(mkDWire(False)));
    Vector#(4, RWire#(HybridDataFlit)) incoming <- replicateM(mkRWire);
    Vector#(4, RWire#(HybridVCID)) reservations <- replicateM(mkRWire);
    Vector#(4, Wire#(Bool)) reserved_arrival <- replicateM(mkDWire(False));
    Vector#(4, Vector#(HybridDataVCs, Reg#(UInt#(TLog#(TAdd#(TMax#(HybridVCDepth, 2), 1)))))) used_slots <-
        replicateM(replicateM(mkReg(0)));
    Vector#(4, Vector#(HybridDataVCs, Reg#(UInt#(TLog#(TAdd#(TMax#(HybridVCDepth, 2), 1)))))) promised_slots <-
        replicateM(replicateM(mkReg(0)));
    Vector#(4, Vector#(HybridDataVCs, PulseWire)) enqueued <- replicateM(replicateM(mkPulseWire));
    Vector#(4, Vector#(HybridDataVCs, PulseWire)) dequeued <- replicateM(replicateM(mkPulseWire));
    Vector#(4, Wire#(Bit#(HybridDataVCs))) permissions <- replicateM(mkDWire(0));
    Vector#(4, Wire#(Bit#(HybridDataVCs))) boundary_occupancy <- replicateM(mkDWire(0));
    Wire#(Bit#(4)) destination <- mkDWire(0);
    Wire#(Bit#(4)) marker_destination <- mkDWire(0);
    Wire#(Vector#(4,Maybe#(HybridConnectionID))) destination_identity <- mkDWire(replicate(tagged Invalid));

    // These wires are combinational snapshots, not additional payload slots.
    // A guarded first/enq/deq appears only in a statically selected bank rule.
    Vector#(OrdinaryHybridRouterInputs, RWire#(HybridDataFlit)) heads <- replicateM(mkRWire);
    Vector#(OrdinaryHybridRouterOutputs, RWire#(Tuple2#(OrdinaryHybridInputIndex, HybridDataFlit))) selected <- replicateM(mkRWire);
    Vector#(OrdinaryHybridRouterOutputs, RWire#(OrdinaryHybridInputIndex)) selected_index <- replicateM(mkRWire);
    Vector#(OrdinaryHybridRouterOutputs, Vector#(OrdinaryHybridRouterInputs, Wire#(Bool))) eligible_head <- replicateM(replicateM(mkDWire(False)));
    Vector#(OrdinaryHybridRouterOutputs, PulseWire) committed <- replicateM(mkPulseWire);
    Vector#(OrdinaryHybridRouterOutputs, Reg#(OrdinaryHybridInputIndex)) turn <- replicateM(mkReg(0));

    for (Integer d = 0; d < valueOf(4); d = d + 1) begin
        for (Integer v = 0; v < valueOf(HybridPrivateVCs); v = v + 1) begin
            // Snapshot occupancy before enqueue: a direct notEmpty read in
            // set_binding creates an enqueue/binding-read scheduling cycle.
            rule snapshot_occupancy;
                // Ownership checks need pre-enqueue occupancy and separately test arrival.
                occupied[d][v] <= used_slots[d][v] != 0;
            endrule
        end
        rule validate_input (incoming[d].wget matches tagged Valid .f);
            if (!ordinary_validClass(f)) begin
                $display("HYBRID_ROUTER_INVALID class_or_vc direction=%0d vc=%0d private=%0d", d, f.vc, f.private_mode);
                $finish(1);
            end
        endrule
        for (Integer v = 0; v < valueOf(HybridDataVCs); v = v + 1) begin
            Integer index = d * valueOf(HybridDataVCs) + v;
            rule enqueue_bank (incoming[d].wget matches tagged Valid .f &&& f.vc == fromInteger(v));
                Bool valid = ordinary_validClass(f);
                if (v < valueOf(HybridPrivateVCs)) begin
                    let binding = bindings[d][v];
                    valid = valid && isValid(binding) && fromMaybe(?, binding).owner == hybridTransaction(f.key,f.setup_id);
                end
                if (!valid) begin
                    $display("HYBRID_ROUTER_INVALID owner_or_epoch direction=%0d vc=%0d location=(%0d,%0d)", d, v, location.x, location.y);
                    $display("HYBRID_ROUTER_FLIT setup_id=%0d mode_epoch=%0d kind=%0d sequence=%0d key=", f.setup_id, f.mode_epoch, pack(f.kind), f.sequence_number, fshow(f.key));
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
                if ((reserve_now && total >= fromInteger(bank_depth) && (twoSlotInputs || !dequeued[d][v])) ||
                    (consume_promise && promised_slots[d][v] == 0 && !reserve_now)) begin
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
                        heads[index].wset(f);
                    end
                end else heads[index].wset(f);
            endrule
            rule dequeue_bank;
                Bool take = False;
                for (Integer o = 0; o < valueOf(OrdinaryHybridRouterOutputs); o = o + 1)
                    if (legalHybridTurn(d,o))
                        if (selected[o].wget matches tagged Valid {.source, .f})
                            take = take || (committed[o] && source == fromInteger(index));
                if (take) begin
                    banks[d][v].deq;
                    dequeued[d][v].send;
                end
            endrule
        end
    end
    for (Integer d = 0; d < 4; d = d + 1) begin
        Integer local_index = valueOf(4) * valueOf(HybridDataVCs) + d;
        rule snapshot_injection;
            let f = injection[d].first;
            if (!ordinary_validClass(f)) begin
                $display("HYBRID_ROUTER_INVALID injection_class_or_vc port=%0d", d);
                $finish(1);
            end else heads[local_index].wset(f);
        endrule
        rule dequeue_injection;
            Bool take = False;
            for (Integer o = 0; o < valueOf(OrdinaryHybridRouterOutputs); o = o + 1)
                if (selected[o].wget matches tagged Valid {.source, .f})
                    take = take || (committed[o] && source == fromInteger(local_index));
            if (take) injection[d].deq;
        endrule
    end

    for (Integer o = 0; o < valueOf(OrdinaryHybridRouterOutputs); o = o + 1) begin
        for (Integer i = 0; i < valueOf(OrdinaryHybridRouterInputs); i = i + 1) begin
            rule candidate;
                let head = heads[i].wget;
                let f = fromMaybe(?, head);
                HybridDirection route = hybridRoute(location, f.key.target, False);
                Bool executable = False;
                if (i >= valueOf(4)*valueOf(HybridDataVCs) || legalHybridTurn(i/valueOf(HybridDataVCs),o)) begin
                    if (o < valueOf(4))
                        executable = route == unpack(fromInteger(o)) && permissions[o][f.vc] == 1;
                    else begin
                        Integer lp = o - valueOf(4);
                        let owner = destination_identity[lp];
                        Bool owns = !isValid(owner) || owner == tagged Valid hybridConnectionID(f.key);
                        Bool ready = f.kind==HData ? destination[lp]==1 : marker_destination[lp]==1;
                        executable = route==HLocal && f.key.target_port.pid==fromInteger(lp) && owns && ready;
                    end
                end
                eligible_head[o][i] <= isValid(head) && executable;
            endrule
        end
        rule arbitrate;
            Bit#(OrdinaryHybridRouterInputs) eligible = 0;
            Bit#(OrdinaryHybridRouterInputs) after_turn = 0;
            // Two linear priority encoders implement circular priority. Keeping
            // the flit out of the encoder avoids duplicating wide payload muxes.
            for (Integer i = valueOf(OrdinaryHybridRouterInputs) - 1; i >= 0; i = i - 1) begin
                eligible[i] = pack(eligible_head[o][i]);
                after_turn[i] = eligible[i] & pack(fromInteger(i) >= turn[o]);
            end
            let choices = after_turn != 0 ? after_turn : eligible;
            OrdinaryHybridInputIndex source = truncate(countZerosLSB(choices));
            if (choices != 0) selected_index[o].wset(source);
        endrule
        rule select_payload (selected_index[o].wget matches tagged Valid .source);
            Vector#(OrdinaryHybridRouterInputs, HybridDataFlit) values = newVector;
            for (Integer i = 0; i < valueOf(OrdinaryHybridRouterInputs); i = i + 1)
                values[i] = fromMaybe(?, heads[i].wget);
            selected[o].wset(tuple2(source, values[source]));
        endrule
        rule advance_turn (committed[o] &&& selected[o].wget matches tagged Valid {.source, .f});
            turn[o] <= source == fromInteger(valueOf(OrdinaryHybridRouterInputs) - 1) ? 0 : source + 1;
        endrule
    end

    Vector#(4, HybridDataIngress) ingress_ifc = newVector;
    Vector#(4, Put#(Bit#(HybridDataVCs))) permission_ifc = newVector;
    Vector#(OrdinaryHybridRouterOutputs, SendCommit#(HybridDataFlit)) output_ifc = newVector;
    for (Integer d = 0; d < valueOf(4); d = d + 1) begin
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
                    mask[v] = pack(banks[d][v].notFull &&
                        (total < fromInteger(bank_depth) ||
                         (!twoSlotInputs && total == fromInteger(bank_depth) && dequeued[d][v])));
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
                    mask[v] = pack(total < fromInteger(bank_depth) ||
                        (!twoSlotInputs && total == fromInteger(bank_depth) && dequeued[d][v]));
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
    for (Integer o = 0; o < valueOf(OrdinaryHybridRouterOutputs); o = o + 1) begin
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
    method Action destination_ready(Bit#(4) mask); destination <= mask; endmethod
    method Action destination_markers(Bit#(4) mask); marker_destination <= mask; endmethod
    method Action destination_owners(Vector#(4,Maybe#(HybridConnectionID)) owners);
        destination_identity <= owners;
    endmethod
    method Action set_binding(HybridDirection incoming_direction, HybridVCID vc, HybridBindingChange change);
        UInt#(32) vc_number = unpack(zeroExtend(vc));
        if (incoming_direction == HLocal || vc_number >= fromInteger(valueOf(HybridPrivateVCs))) begin
            $display("HYBRID_ROUTER_INVALID protected_binding");
            $finish(1);
        end else begin
            for (Integer d = 0; d < valueOf(4); d = d + 1)
                for (Integer v = 0; v < valueOf(HybridPrivateVCs); v = v + 1)
                    if (incoming_direction == unpack(fromInteger(d)) && vc == fromInteger(v)) begin
                        Maybe#(HybridBinding) binding = bindings[d][v];
                        case (change) matches
                            tagged Install .b: begin
                                if (bindings[d][v] matches tagged Valid .old &&& old.owner != b.owner) begin
                                    $display("HYBRID_ROUTER_INVALID install_without_retirement"); $finish(1);
                                end
                                binding = tagged Valid b;
                            end
                            tagged Remove .owner:
                                if (bindings[d][v] matches tagged Valid .old &&& old.owner == owner)
                                    binding = tagged Invalid;
                        endcase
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

(* synthesize *)
module mkOrdinaryHybridVCRouterCore#(Location initial_location)(OrdinaryHybridVCRouterCore);
    let core <- mkHybridVCRouterCoreImpl(False, initial_location);
    return core;
endmodule

(* synthesize *)
module mkOrdinaryHybridVCRouterBypassCore#(Location initial_location)(OrdinaryHybridVCRouterCore);
    let core <- mkHybridVCRouterCoreImpl(True, initial_location);
    return core;
endmodule

module mkOrdinaryHybridVCRouter#(Location location)(OrdinaryHybridVCRouter);
    OrdinaryHybridVCRouterCore core <- mkOrdinaryHybridVCRouterCore(location);
    method Action set_location(Location here)=core.set_location(here);
    interface mesh_in = core.mesh_in;
    interface mesh_out = core.mesh_out;
    interface local_in = core.local_in;
    interface local_out = core.local_out;
    method Action downstream_ready(HybridDirection direction, Bit#(HybridDataVCs) mask);
        for (Integer d = 0; d < valueOf(4); d = d + 1)
            if (direction == unpack(fromInteger(d))) core.downstream_permissions[d].put(mask);
    endmethod
    method Action destination_ready(Bit#(4) mask) = core.destination_ready(mask);
    method Action destination_markers(Bit#(4) mask) = core.destination_markers(mask);
    method Action destination_owners(Vector#(4,Maybe#(HybridConnectionID)) owners) = core.destination_owners(owners);
    method Action set_binding(HybridDirection incoming, HybridVCID vc, HybridBindingChange change)
        = core.set_binding(incoming, vc, change);
endmodule
endpackage
