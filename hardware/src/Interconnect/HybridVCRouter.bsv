`ifdef HYBRID_STREAMING_SETUP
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
import HybridVCProtocol::*;
import HybridVCStreamLink::*;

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
    interface Vector#(HybridMeshPorts, HybridDataIngress) mesh_in;
    interface Vector#(HybridMeshPorts, SendCommit#(HybridDataFlit)) mesh_out;
    interface Vector#(4, FIFOF#(HybridDataFlit)) local_in;
    interface Vector#(4, SendCommit#(HybridDataFlit)) local_out;
    interface Vector#(HybridMeshPorts, Put#(Bit#(HybridDataVCs))) downstream_permissions;
    method Action destination_ready(Bit#(4) mask);
    method Action set_binding(HybridDirection incoming, HybridVCID vc, Maybe#(HybridBinding) binding);
    interface Get#(HybridControl) stream_requests;
    method Action stream_response(HybridControl c);
    method Action stream_complete(HybridControl c);
endinterface

interface HybridVCRouter;
    method Action set_location(Location location);
    interface Vector#(HybridMeshPorts, HybridDataIngress) mesh_in;
    interface Vector#(HybridMeshPorts, SendCommit#(HybridDataFlit)) mesh_out;
    interface Vector#(4, FIFOF#(HybridDataFlit)) local_in;
    interface Vector#(4, SendCommit#(HybridDataFlit)) local_out;
    method Action downstream_ready(HybridDirection direction, Bit#(HybridDataVCs) mask);
    method Action destination_ready(Bit#(4) mask);
    method Action set_binding(HybridDirection incoming, HybridVCID vc, Maybe#(HybridBinding) binding);
    interface Get#(HybridControl) stream_requests;
    method Action stream_response(HybridControl c);
    method Action stream_complete(HybridControl c);
endinterface

typedef TAdd#(TMul#(HybridMeshPorts, HybridDataVCs), 4) HybridRouterInputs;
typedef TAdd#(HybridMeshPorts, 4) HybridRouterOutputs;
typedef UInt#(TLog#(HybridRouterInputs)) HybridInputIndex;

typedef struct {
    Bit#(5) slot;
    HybridVCID vc;
    HybridCounter epoch;
    Bool private_mode;
} HybridStreamRouteCache deriving(Bits,Eq,FShow);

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
    Vector#(HybridMeshPorts, Vector#(HybridDataVCs, FIFOF#(HybridDataFlit))) banks <-
        replicateM(replicateM(mkSizedFIFOF(valueOf(HybridVCDepth))));
    Vector#(4, FIFOF#(HybridDataFlit)) injection <- replicateM(mkSizedFIFOF(2));
    Vector#(HybridMeshPorts, Vector#(HybridPrivateVCs, Reg#(Maybe#(HybridBinding)))) bindings <-
        replicateM(replicateM(mkReg(tagged Invalid)));
    Vector#(HybridMeshPorts, Vector#(HybridPrivateVCs, Wire#(Bool))) occupied <-
        replicateM(replicateM(mkDWire(False)));
    Vector#(HybridMeshPorts,Vector#(HybridPrivateVCs,RWire#(HybridBinding))) binding_open <- replicateM(replicateM(mkRWire));
    Vector#(HybridMeshPorts,Vector#(HybridPrivateVCs,PulseWire)) binding_end <- replicateM(replicateM(mkPulseWire));
    Vector#(HybridMeshPorts, RWire#(HybridDataFlit)) incoming <- replicateM(mkRWire);
    Vector#(HybridMeshPorts, RWire#(HybridVCID)) reservations <- replicateM(mkRWire);
    Vector#(HybridMeshPorts, Wire#(Bool)) reserved_arrival <- replicateM(mkDWire(False));
    Vector#(HybridMeshPorts, Vector#(HybridDataVCs, Reg#(UInt#(TLog#(TAdd#(HybridVCDepth, 1)))))) used_slots <-
        replicateM(replicateM(mkReg(0)));
    Vector#(HybridMeshPorts, Vector#(HybridDataVCs, Reg#(UInt#(TLog#(TAdd#(HybridVCDepth, 1)))))) promised_slots <-
        replicateM(replicateM(mkReg(0)));
    Vector#(HybridMeshPorts, Vector#(HybridDataVCs, PulseWire)) enqueued <- replicateM(replicateM(mkPulseWire));
    Vector#(HybridMeshPorts, Vector#(HybridDataVCs, PulseWire)) dequeued <- replicateM(replicateM(mkPulseWire));
    Vector#(HybridMeshPorts, Wire#(Bit#(HybridDataVCs))) permissions <- replicateM(mkDWire(0));
    Vector#(HybridMeshPorts, Wire#(Bit#(HybridDataVCs))) boundary_occupancy <- replicateM(mkDWire(0));
    Wire#(Bit#(4)) destination <- mkDWire(0);

    Vector#(HybridRouterOutputs,HybridStreamLink) stream_links=newVector;
    for(Integer o=0;o<valueOf(HybridRouterOutputs);o=o+1)
        stream_links[o] <- mkHybridStreamLink(o>=valueOf(HybridMeshPorts));
    Vector#(HybridRouterInputs,Reg#(Maybe#(HybridStreamRouteCache))) route_cache <- replicateM(mkReg(tagged Invalid));
    Vector#(HybridRouterOutputs,RWire#(Tuple2#(HybridInputIndex,HybridStreamRouteCache))) cache_open <- replicateM(mkRWire);
    Vector#(HybridRouterOutputs,RWire#(Tuple2#(HybridInputIndex,HybridStreamRouteCache))) cache_send <- replicateM(mkRWire);
    Vector#(HybridRouterOutputs,RWire#(HybridInputIndex)) cache_release <- replicateM(mkRWire);
    for(Integer i=0;i<valueOf(HybridRouterInputs);i=i+1) begin
        rule update_route_cache;
            Maybe#(HybridStreamRouteCache) next=route_cache[i];
            for(Integer o=0;o<valueOf(HybridRouterOutputs);o=o+1) begin
                if(cache_open[o].wget matches tagged Valid {.index,.binding} &&& index==fromInteger(i)) next=tagged Valid binding;
                if(cache_send[o].wget matches tagged Valid {.index,.binding} &&& index==fromInteger(i)) next=tagged Valid binding;
                if(cache_release[o].wget matches tagged Valid .index &&& index==fromInteger(i)) next=tagged Invalid;
            end
            route_cache[i]<=next;
        endrule
    end
    // These wires are combinational snapshots, not additional payload slots.
    // A guarded first/enq/deq appears only in a statically selected bank rule.
    Vector#(HybridRouterInputs, RWire#(HybridDataFlit)) heads <- replicateM(mkRWire);
    Vector#(HybridRouterOutputs, RWire#(Tuple2#(HybridInputIndex, HybridDataFlit))) selected <- replicateM(mkRWire);
    Vector#(HybridRouterOutputs, RWire#(HybridInputIndex)) selected_index <- replicateM(mkRWire);
    Vector#(HybridRouterOutputs, Vector#(HybridRouterInputs, Wire#(Bool))) eligible_head <- replicateM(replicateM(mkDWire(False)));
    Vector#(HybridRouterOutputs, Vector#(HybridRouterInputs, Wire#(Bool))) frontier_head <- replicateM(replicateM(mkDWire(False)));
    Vector#(HybridRouterOutputs, RWire#(HybridInputIndex)) frontier_index <- replicateM(mkRWire);
    Vector#(HybridRouterOutputs, PulseWire) committed <- replicateM(mkPulseWire);
    Vector#(HybridRouterOutputs, Reg#(HybridInputIndex)) turn <- replicateM(mkReg(0));

    for (Integer d = 0; d < valueOf(HybridMeshPorts); d = d + 1) begin
        for (Integer v = 0; v < valueOf(HybridPrivateVCs); v = v + 1) begin
            rule update_stream_binding;
                Maybe#(HybridBinding) next=bindings[d][v];
                if(binding_end[d][v]) next=tagged Invalid;
                if(binding_open[d][v].wget matches tagged Valid .b) next=tagged Valid b;
                bindings[d][v]<=next;
            endrule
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
                    if(f.sequence_number==0) begin
                        // Sole upstream allocator supplies the reservation with
                        // tile 0. Rebinding requires the old stream's End to have
                        // left this receiving bank and all old payload drained.
                        valid=valid && !isValid(binding) && used_slots[d][v]==0;
                        binding_open[d][v].wset(HybridBinding {owner:f.key,
                            allocation_epoch:f.allocation_epoch,next_vc:0,next_allocation_epoch:0});
                    end else valid=valid && isValid(binding) && fromMaybe(?,binding).owner==f.key &&
                        fromMaybe(?,binding).allocation_epoch==f.allocation_epoch;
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

                        heads[index].wset(f);
                    end
                end else heads[index].wset(f);
            endrule
            rule dequeue_bank;
                Bool take = False;
                for (Integer o = 0; o < valueOf(HybridRouterOutputs); o = o + 1)
                    if (selected[o].wget matches tagged Valid {.source, .f})
                        take = take || (committed[o] && source == fromInteger(index));
                if (take) begin
                    if(v<valueOf(HybridPrivateVCs)) begin
                        ChannelMessage cm=unpack(banks[d][v].first.payload);
                        case(cm.body) matches
                            tagged Tag_EndToken: binding_end[d][v].send;
                            default:noAction;
                        endcase
                    end
                    banks[d][v].deq;
                    dequeued[d][v].send;
                end
            endrule
        end
        end
    for (Integer d = 0; d < 4; d = d + 1) begin
        Integer local_index = valueOf(HybridMeshPorts) * valueOf(HybridDataVCs) + d;
        rule snapshot_injection;
            let f = injection[d].first;
            if (!validClass(f)) begin
                $display("HYBRID_ROUTER_INVALID injection_class_or_vc port=%0d", d);
                $finish(1);
            end else heads[local_index].wset(f);
        endrule
        rule dequeue_injection;
            Bool take = False;
            for (Integer o = 0; o < valueOf(HybridRouterOutputs); o = o + 1)
                if (selected[o].wget matches tagged Valid {.source, .f})
                    take = take || (committed[o] && source == fromInteger(local_index));
            if (take) injection[d].deq;
        endrule
    end

    for (Integer o = 0; o < valueOf(HybridRouterOutputs); o = o + 1) begin
        for (Integer i = 0; i < valueOf(HybridRouterInputs); i = i + 1) begin
            rule candidate;
                let head = heads[i].wget;
                let f = fromMaybe(?, head);
                HybridDirection route = hybridRoute(location, f.key.target, f.private_mode && f.key.route_yx);
                HybridVCID next_vc=f.vc;
                Bool stream_ready=True;
                if(f.private_mode) begin
                    if(route_cache[i] matches tagged Valid .binding) begin
                        next_vc=binding.vc;
                        stream_ready=stream_links[o].ready_mask[binding.slot]==1;
                    end else begin
                        next_vc=fromMaybe(0,stream_links[o].free_private);
                        stream_ready=o<valueOf(HybridMeshPorts) && isValid(stream_links[o].free_private) && isValid(stream_links[o].vacant_slot);
                    end
                end
                Bool executable = False;
                if (o < valueOf(HybridMeshPorts))
                    executable = route == unpack(fromInteger(o)) && permissions[o][next_vc] == 1;
                else
                    executable = route == HLocal && f.key.target_port.pid == fromInteger(o - valueOf(HybridMeshPorts)) &&
                                 destination[o - valueOf(HybridMeshPorts)] == 1;
                eligible_head[o][i] <= isValid(head) && executable && stream_ready;
                Bool routed = o < valueOf(HybridMeshPorts) ? route == unpack(fromInteger(o)) :
                    route == HLocal && f.key.target_port.pid == fromInteger(o-valueOf(HybridMeshPorts));
                frontier_head[o][i] <= isValid(head) && routed && f.private_mode && !isValid(route_cache[i]) &&
                    (o>=valueOf(HybridMeshPorts) || !isValid(stream_links[o].free_private));
            endrule
        end
        rule open_frontier;
            Bit#(HybridRouterInputs) choices=0;
            for(Integer i=0;i<valueOf(HybridRouterInputs);i=i+1)
                choices[i]=pack(frontier_head[o][i]);
            if(choices!=0 && isValid(stream_links[o].vacant_slot) && stream_links[o].opening_ready)
                frontier_index[o].wset(truncate(countZerosLSB(choices)));
        endrule
        // Combinational RWire boundary: preserve same-cycle allocation, while
        // avoiding expansion of the priority condition inside every payload bit.
        rule commit_frontier (frontier_index[o].wget matches tagged Valid .index);
                Vector#(HybridRouterInputs,HybridDataFlit) values=newVector;
                for(Integer i=0;i<valueOf(HybridRouterInputs);i=i+1) values[i]=fromMaybe(?,heads[i].wget);
                stream_links[o].open(values[index],location);
                cache_open[o].wset(tuple2(index,HybridStreamRouteCache {
                    slot:fromMaybe(?,stream_links[o].vacant_slot),vc:fromInteger(valueOf(HybridPrivateVCs)),
                    epoch:0,private_mode:o>=valueOf(HybridMeshPorts)}));
        endrule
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
            stream_links[o].sent(f);
            ChannelMessage cm=unpack(f.payload);
            if(f.private_mode) begin
                case(cm.body) matches
                    tagged Tag_EndToken: cache_release[o].wset(source);
                    default: if(!isValid(route_cache[source])) begin
                        let vc=fromMaybe(?,stream_links[o].free_private);
                        cache_send[o].wset(tuple2(source,HybridStreamRouteCache {
                            slot:fromMaybe(?,stream_links[o].vacant_slot),vc:vc,
                            epoch:stream_links[o].allocation_epochs[vc]+1,private_mode:True}));
                    end
                endcase
            end
            turn[o] <= source == fromInteger(valueOf(HybridRouterInputs) - 1) ? 0 : source + 1;
        endrule
    end

    RWire#(UInt#(TLog#(HybridRouterOutputs))) stream_request_choice <- mkRWire;
    rule choose_stream_request;
        Bit#(HybridRouterOutputs) mask=0;
        for(Integer o=0;o<valueOf(HybridRouterOutputs);o=o+1)
            mask[o]=pack(stream_links[o].requests.notEmpty);
        if(mask!=0) stream_request_choice.wset(truncate(countZerosLSB(mask)));
    endrule
    Vector#(HybridMeshPorts, HybridDataIngress) ingress_ifc = newVector;
    Vector#(HybridMeshPorts, Put#(Bit#(HybridDataVCs))) permission_ifc = newVector;
    Vector#(HybridRouterOutputs, SendCommit#(HybridDataFlit)) output_ifc = newVector;
    for (Integer d = 0; d < valueOf(HybridMeshPorts); d = d + 1) begin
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
    for (Integer o = 0; o < valueOf(HybridRouterOutputs); o = o + 1) begin
        output_ifc[o] = interface SendCommit;
            method HybridDataFlit dataout if (isValid(selected[o].wget));
                match {.index,.f}=fromMaybe(?,selected[o].wget);
                if(f.private_mode) begin
                    if(route_cache[index] matches tagged Valid .binding) begin
                        f.vc=binding.vc;f.allocation_epoch=binding.epoch;f.private_mode=binding.private_mode;
                    end else begin
                        f.vc=fromMaybe(?,stream_links[o].free_private);
                        f.allocation_epoch=stream_links[o].allocation_epochs[f.vc]+1;
                    end
                end
                return f;
            endmethod
            method Action ack;
                committed[o].send;
            endmethod
        endinterface;
    end
    interface Get stream_requests;
        method ActionValue#(HybridControl) get if(isValid(stream_request_choice.wget));
            let chosen=fromMaybe(?,stream_request_choice.wget);
            Vector#(HybridRouterOutputs,HybridControl) values=newVector;
            for(Integer o=0;o<valueOf(HybridRouterOutputs);o=o+1)
                values[o]=stream_links[o].requests.first;
            for(Integer o=0;o<valueOf(HybridRouterOutputs);o=o+1)
                if(chosen==fromInteger(o) && stream_links[o].requests.notEmpty) begin
                    stream_links[o].requests.deq;
                end
            return values[chosen];
        endmethod
    endinterface
    method Action stream_response(HybridControl c);
        for(Integer o=0;o<valueOf(HybridRouterOutputs);o=o+1) stream_links[o].response(c);
    endmethod
    method Action stream_complete(HybridControl c);
        for(Integer o=0;o<valueOf(HybridRouterOutputs);o=o+1) stream_links[o].complete(c);
    endmethod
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
        $display("FATAL old setup attempted to bind streaming router"); $finish(1);
    endmethod
endmodule

module mkHybridVCRouter#(Location location)(HybridVCRouter);
    HybridVCRouterCore core <- mkHybridVCRouterCore(location);
    method Action set_location(Location here)=core.set_location(here);
    interface stream_requests=core.stream_requests;
    method Action stream_response(HybridControl c)=core.stream_response(c);
    method Action stream_complete(HybridControl c)=core.stream_complete(c);
    interface mesh_in = core.mesh_in;
    interface mesh_out = core.mesh_out;
    interface local_in = core.local_in;
    interface local_out = core.local_out;
    method Action downstream_ready(HybridDirection direction, Bit#(HybridDataVCs) mask);
        for (Integer d = 0; d < valueOf(HybridMeshPorts); d = d + 1)
            if (direction == unpack(fromInteger(d))) core.downstream_permissions[d].put(mask);
    endmethod
    method Action destination_ready(Bit#(4) mask) = core.destination_ready(mask);
    method Action set_binding(HybridDirection incoming, HybridVCID vc, Maybe#(HybridBinding) binding)
        = core.set_binding(incoming, vc, binding);
endmodule
endpackage

`else
package HybridVCRouter;
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import ConfigReg::*;
import Assert::*;
import CommitIfc::*;
import Parameters::*;
import Types::*;
import HybridVCTypes::*;

interface HybridDataIngress;
    // Direct links must test ready[flit.vc] before unguarded put. Permissions
    // include a committed dequeue on PipelineFIFO routers; bypass routers
    // advertise only registered capacity. Alternate the types across the mesh.
    method Bit#(HybridDataVCs) ready;
    method Action put(HybridDataFlit flit);
    // A boundary stage reserves the receiver's slot BEFORE storing a flit.
    // PipelineFIFO reservation_ready includes a committed dequeue; the
    // bypass variant uses registered capacity, just like its direct ready.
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
    interface Vector#(HybridMeshPorts, HybridDataIngress) mesh_in;
    interface Vector#(HybridMeshPorts, SendCommit#(HybridDataFlit)) mesh_out;
    interface Vector#(4, FIFOF#(HybridDataFlit)) local_in;
    interface Vector#(4, SendCommit#(HybridDataFlit)) local_out;
    interface Vector#(HybridMeshPorts, Put#(Bit#(HybridDataVCs))) downstream_permissions;
    method Action destination_ready(Bit#(4) mask);
    method Action destination_markers(Bit#(4) mask);
    method Action destination_owners(Vector#(4,Maybe#(HybridConnectionID)) owners);
    method Action set_binding(HybridDirection incoming, HybridVCID vc, HybridBindingChange change);
endinterface

interface HybridVCRouter;
    method Action set_location(Location location);
    interface Vector#(HybridMeshPorts, HybridDataIngress) mesh_in;
    interface Vector#(HybridMeshPorts, SendCommit#(HybridDataFlit)) mesh_out;
    interface Vector#(4, FIFOF#(HybridDataFlit)) local_in;
    interface Vector#(4, SendCommit#(HybridDataFlit)) local_out;
    method Action downstream_ready(HybridDirection direction, Bit#(HybridDataVCs) mask);
    method Action destination_ready(Bit#(4) mask);
    method Action destination_markers(Bit#(4) mask);
    method Action destination_owners(Vector#(4,Maybe#(HybridConnectionID)) owners);
    method Action set_binding(HybridDirection incoming, HybridVCID vc, HybridBindingChange change);
endinterface

typedef TAdd#(TMul#(HybridMeshPorts, HybridDataVCs), 4) HybridRouterInputs;
typedef TAdd#(HybridMeshPorts, 4) HybridRouterOutputs;
typedef UInt#(TLog#(HybridRouterInputs)) HybridInputIndex;

function Bool validClass(HybridDataFlit f);
    UInt#(32) vc = unpack(zeroExtend(f.vc));
    return vc < fromInteger(valueOf(HybridDataVCs)) &&
        (f.private_mode == (vc < fromInteger(valueOf(HybridPrivateVCs))));
endfunction

// Neither XY nor YX routing ever U-turns on the same mesh/gateway port.
// Encoding that structurally removes all U-turn crossbar paths and muxes.
function Bool legalHybridTurn(Integer incoming, Integer output_port);
    return incoming >= valueOf(HybridMeshPorts) || output_port >= valueOf(HybridMeshPorts) ||
        incoming != output_port;
endfunction

// The implementation parameter is elaboration-time only. The two synthesized
// wrappers below expose identical ports; runtime relocation never selects FIFO
// types. Alternate them across every direct mesh link, including cell seams.
module mkHybridVCRouterCoreImpl#(Bool bypassInputs, Location initial_location)(HybridVCRouterCore);
    Reg#(Maybe#(Location)) relocated <- mkConfigReg(tagged Invalid);
    Location location=fromMaybe(initial_location,relocated);
    staticAssert(valueOf(HybridPrivateVCs) > 0 && valueOf(HybridE2EVCs) > 0,
                 "Hybrid router requires both private and fallback VCs");
    staticAssert(valueOf(HybridVCDepth) == 1 &&
                 valueOf(HybridVCDepth) * valueOf(HybridDataVCs) == valueOf(HybridDirectionSlots),
                 "Hybrid router requires one elastic slot per VC");
    Vector#(HybridMeshPorts, Vector#(HybridDataVCs, FIFOF#(HybridDataFlit))) banks;
    if (bypassInputs) banks <- replicateM(replicateM(mkBypassFIFOF));
    else banks <- replicateM(replicateM(mkPipelineFIFOF));
    Vector#(4, FIFOF#(HybridDataFlit)) injection <- replicateM(mkPipelineFIFOF);
    Vector#(HybridMeshPorts, Vector#(HybridPrivateVCs, Reg#(Maybe#(HybridBinding)))) bindings <-
        replicateM(replicateM(mkReg(tagged Invalid)));
    Vector#(HybridMeshPorts, RWire#(HybridDataFlit)) incoming <- replicateM(mkRWire);
    Vector#(HybridMeshPorts, RWire#(HybridVCID)) reservations <- replicateM(mkRWire);
    Vector#(HybridMeshPorts, Wire#(Bool)) reserved_arrival <- replicateM(mkDWire(False));
    Vector#(HybridMeshPorts, Vector#(HybridDataVCs, Reg#(UInt#(TLog#(TAdd#(HybridVCDepth, 1)))))) used_slots <-
        replicateM(replicateM(mkReg(0)));
    Vector#(HybridMeshPorts, Vector#(HybridDataVCs, Reg#(UInt#(TLog#(TAdd#(HybridVCDepth, 1)))))) promised_slots <-
        replicateM(replicateM(mkReg(0)));
    Vector#(HybridMeshPorts, Vector#(HybridDataVCs, PulseWire)) enqueued <- replicateM(replicateM(mkPulseWire));
    Vector#(HybridMeshPorts, Vector#(HybridDataVCs, PulseWire)) dequeued <- replicateM(replicateM(mkPulseWire));
    Vector#(HybridMeshPorts, Wire#(Bit#(HybridDataVCs))) permissions <- replicateM(mkDWire(0));
    Vector#(HybridMeshPorts, Wire#(Bit#(HybridDataVCs))) boundary_occupancy <- replicateM(mkDWire(0));
    Wire#(Bit#(4)) destination <- mkDWire(0);
    Wire#(Bit#(4)) marker_destination <- mkDWire(0);
    Wire#(Vector#(4,Maybe#(HybridConnectionID))) destination_identity <- mkDWire(replicate(tagged Invalid));

    // These wires are combinational snapshots, not additional payload slots.
    // A guarded first/enq/deq appears only in a statically selected bank rule.
    Vector#(HybridRouterInputs, RWire#(HybridDataFlit)) heads <- replicateM(mkRWire);
    Vector#(HybridRouterInputs, RWire#(HybridDirection)) head_routes <- replicateM(mkRWire);
    Vector#(HybridRouterOutputs, Wire#(Maybe#(HybridDataFlit))) selected <- replicateM(mkDWire(tagged Invalid));
    Vector#(HybridRouterOutputs, Wire#(Maybe#(HybridInputIndex))) selected_index <- replicateM(mkDWire(tagged Invalid));
    Vector#(HybridRouterOutputs, PulseWire) committed <- replicateM(mkPulseWire);
    Vector#(HybridRouterOutputs, Reg#(HybridInputIndex)) turn <- replicateM(mkReg(0));

    for (Integer d = 0; d < valueOf(HybridMeshPorts); d = d + 1) begin
        rule validate_input (incoming[d].wget matches tagged Valid .f);
            if (!validClass(f)) begin
                $display("HYBRID_ROUTER_INVALID class_or_vc direction=%0d vc=%0d private=%0d", d, f.vc, f.private_mode);
                $finish(1);
            end
        endrule
        (* fire_when_enabled, no_implicit_conditions *)
        rule account_slots;
            for (Integer v = 0; v < valueOf(HybridDataVCs); v = v + 1) begin
                Bool reserve_now = False;
                if (reservations[d].wget matches tagged Valid .vc)
                    reserve_now = vc == fromInteger(v);
                Bool consume_promise = enqueued[d][v] && reserved_arrival[d];
                UInt#(TAdd#(1, TLog#(TAdd#(HybridVCDepth, 1)))) total = zeroExtend(used_slots[d][v]) + zeroExtend(promised_slots[d][v]);
                if ((reserve_now && total >= fromInteger(valueOf(HybridVCDepth)) && (bypassInputs || !dequeued[d][v])) ||
                    (consume_promise && promised_slots[d][v] == 0 && !reserve_now)) begin
                    $display("FATAL hybrid boundary reservation violation direction=%0d vc=%0d", d, v);
                    $finish(1);
                end
                used_slots[d][v] <= used_slots[d][v] + (enqueued[d][v] ? 1 : 0) - (dequeued[d][v] ? 1 : 0);
                promised_slots[d][v] <= promised_slots[d][v] + (reserve_now ? 1 : 0) - (consume_promise ? 1 : 0);
            end
        endrule
        for (Integer v = 0; v < valueOf(HybridDataVCs); v = v + 1) begin
            Integer index = d * valueOf(HybridDataVCs) + v;
            rule enqueue_bank (incoming[d].wget matches tagged Valid .f &&& f.vc == fromInteger(v));
                Bool valid = validClass(f);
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
            rule snapshot_bank;
                let f = banks[d][v].first;
                if (v < valueOf(HybridPrivateVCs)) begin
                    if (bindings[d][v] matches tagged Valid .binding) begin
                        f.vc = binding.next_vc;
                        heads[index].wset(f);
                        head_routes[index].wset(hybridRoute(location, f.key.target, f.key.route_yx));
                    end
                end else begin
                    heads[index].wset(f);
                    head_routes[index].wset(hybridRoute(location, f.key.target, False));
                end
            endrule
            rule dequeue_bank;
                Vector#(HybridRouterOutputs, Bool) takes = replicate(False);
                for (Integer o = 0; o < valueOf(HybridRouterOutputs); o = o + 1)
                    if (legalHybridTurn(d, o))
                        takes[o] = isValid(selected_index[o]) && committed[o] && fromMaybe(0, selected_index[o]) == fromInteger(index);
                if (pack(takes) != 0) begin
                    banks[d][v].deq;
                    dequeued[d][v].send;
                end
            endrule
        end
    end
    for (Integer d = 0; d < 4; d = d + 1) begin
        Integer local_index = valueOf(HybridMeshPorts) * valueOf(HybridDataVCs) + d;
        rule snapshot_injection;
            let f = injection[d].first;
            if (!validClass(f)) begin
                $display("HYBRID_ROUTER_INVALID injection_class_or_vc port=%0d", d);
                $finish(1);
            end else begin
                heads[local_index].wset(f);
                head_routes[local_index].wset(hybridRoute(location, f.key.target, f.private_mode && f.key.route_yx));
            end
        endrule
        rule dequeue_injection;
            Vector#(HybridRouterOutputs, Bool) takes = replicate(False);
            for (Integer o = 0; o < valueOf(HybridRouterOutputs); o = o + 1)
                takes[o] = isValid(selected_index[o]) && committed[o] && fromMaybe(0, selected_index[o]) == fromInteger(local_index);
            if (pack(takes) != 0) injection[d].deq;
        endrule
    end

    for (Integer o = 0; o < valueOf(HybridRouterOutputs); o = o + 1) begin
        (* fire_when_enabled, no_implicit_conditions *)
        rule arbitrate;
            Vector#(HybridRouterInputs, Bool) eligible_v = replicate(False);
            Vector#(HybridRouterInputs, Bool) after_turn_v = replicate(False);
            // Compute eligibility and circular-priority masks in one rule per
            // output, avoiding O(Outputs * Inputs) candidate rules and redundant
            // route/divider instantiations while preserving per-output concurrency.
            for (Integer i = 0; i < valueOf(HybridRouterInputs); i = i + 1) begin
                if (i >= valueOf(HybridMeshPorts)*valueOf(HybridDataVCs) || legalHybridTurn(i / valueOf(HybridDataVCs), o)) begin
                    Bool valid = isValid(heads[i].wget);
                    let f = fromMaybe(unpack(0), heads[i].wget);
                    HybridDirection route = fromMaybe(HLocal, head_routes[i].wget);
                    Bool executable = False;
                    if (o < valueOf(HybridMeshPorts))
                        executable = route == unpack(fromInteger(o)) && permissions[o][f.vc] == 1;
                    else begin
                        Integer lp = o - valueOf(HybridMeshPorts);
                        let owner = destination_identity[lp];
                        Bool owns = !isValid(owner) || owner == tagged Valid hybridConnectionID(f.key);
                        Bool ready = f.kind == HData ? destination[lp] == 1 : marker_destination[lp] == 1;
                        executable = route == HLocal && f.key.target_port.pid == fromInteger(lp) && owns && ready;
                    end
                    Bool e = valid && executable;
                    eligible_v[i] = e;
                    after_turn_v[i] = e && (fromInteger(i) >= turn[o]);
                end
            end
            Bit#(HybridRouterInputs) eligible = pack(eligible_v);
            Bit#(HybridRouterInputs) after_turn = pack(after_turn_v);
            let choices = after_turn != 0 ? after_turn : eligible;
            HybridInputIndex source = truncate(countZerosLSB(choices));
            if (choices != 0) selected_index[o] <= tagged Valid source;
        endrule
        (* fire_when_enabled, no_implicit_conditions *)
        rule select_payload;
            if (selected_index[o] matches tagged Valid .source) begin
                Bit#(SizeOf#(HybridDataFlit)) chosen_bits = 0;
                for (Integer i = 0; i < valueOf(HybridRouterInputs); i = i + 1) begin
                    if (i >= valueOf(HybridMeshPorts)*valueOf(HybridDataVCs) || legalHybridTurn(i / valueOf(HybridDataVCs), o)) begin
                        if (source == fromInteger(i))
                            chosen_bits = pack(fromMaybe(unpack(0), heads[i].wget));
                    end
                end
                selected[o] <= tagged Valid unpack(chosen_bits);
            end
        endrule
        (* fire_when_enabled, no_implicit_conditions *)
        rule advance_turn;
            if (committed[o] &&& selected_index[o] matches tagged Valid .source)
                turn[o] <= source == fromInteger(valueOf(HybridRouterInputs) - 1) ? 0 : source + 1;
        endrule
    end

    Vector#(HybridMeshPorts, HybridDataIngress) ingress_ifc = newVector;
    Vector#(HybridMeshPorts, Put#(Bit#(HybridDataVCs))) permission_ifc = newVector;
    Vector#(HybridRouterOutputs, SendCommit#(HybridDataFlit)) output_ifc = newVector;
    for (Integer d = 0; d < valueOf(HybridMeshPorts); d = d + 1) begin
        permission_ifc[d] = interface Put;
            method Action put(Bit#(HybridDataVCs) mask);
                permissions[d] <= mask;
            endmethod
        endinterface;
        ingress_ifc[d] = interface HybridDataIngress;
            method Bit#(HybridDataVCs) ready;
                Bit#(HybridDataVCs) mask = 0;
                for (Integer v = 0; v < valueOf(HybridDataVCs); v = v + 1) begin
                    UInt#(TAdd#(1, TLog#(TAdd#(HybridVCDepth, 1)))) total = zeroExtend(used_slots[d][v]) + zeroExtend(promised_slots[d][v]);
                    mask[v] = pack(banks[d][v].notFull &&
                        (total < fromInteger(valueOf(HybridVCDepth)) ||
                         (!bypassInputs && total == fromInteger(valueOf(HybridVCDepth)) && dequeued[d][v])));
                end
                return mask;
            endmethod
            method Action put(HybridDataFlit f);
                incoming[d].wset(f);
            endmethod
            method Bit#(HybridDataVCs) reservation_ready;
                Bit#(HybridDataVCs) mask = 0;
                for (Integer v = 0; v < valueOf(HybridDataVCs); v = v + 1) begin
                    UInt#(TAdd#(1, TLog#(TAdd#(HybridVCDepth, 1)))) total = zeroExtend(used_slots[d][v]) + zeroExtend(promised_slots[d][v]);
                    mask[v] = pack(total < fromInteger(valueOf(HybridVCDepth)) ||
                        (!bypassInputs && total == fromInteger(valueOf(HybridVCDepth)) && dequeued[d][v]));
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
    for (Integer o = 0; o < valueOf(HybridRouterOutputs); o = o + 1) begin
        output_ifc[o] = interface SendCommit;
            method HybridDataFlit dataout if (selected[o] matches tagged Valid .f);
                return f;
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
            for (Integer d = 0; d < valueOf(HybridMeshPorts); d = d + 1)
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
                        if ((used_slots[d][v] != 0 || arriving || promised_slots[d][v] != 0 || promised_now || boundary_occupancy[d][v] == 1) && binding != bindings[d][v]) begin
                            $display("HYBRID_ROUTER_INVALID binding_not_empty direction=%0d vc=%0d", d, v);
                            $finish(1);
                        end else if (binding != bindings[d][v]) bindings[d][v] <= binding;
                    end
        end
    endmethod
endmodule

(* synthesize *)
module mkHybridVCRouterCore#(Location initial_location)(HybridVCRouterCore);
    let core <- mkHybridVCRouterCoreImpl(False, initial_location);
    return core;
endmodule

(* synthesize *)
module mkHybridVCRouterBypassCore#(Location initial_location)(HybridVCRouterCore);
    let core <- mkHybridVCRouterCoreImpl(True, initial_location);
    return core;
endmodule

module mkHybridVCRouter#(Location location)(HybridVCRouter);
    HybridVCRouterCore core <- mkHybridVCRouterCore(location);
    method Action set_location(Location here)=core.set_location(here);
    interface mesh_in = core.mesh_in;
    interface mesh_out = core.mesh_out;
    interface local_in = core.local_in;
    interface local_out = core.local_out;
    method Action downstream_ready(HybridDirection direction, Bit#(HybridDataVCs) mask);
        for (Integer d = 0; d < valueOf(HybridMeshPorts); d = d + 1)
            if (direction == unpack(fromInteger(d))) core.downstream_permissions[d].put(mask);
    endmethod
    method Action destination_ready(Bit#(4) mask) = core.destination_ready(mask);
    method Action destination_markers(Bit#(4) mask) = core.destination_markers(mask);
    method Action destination_owners(Vector#(4,Maybe#(HybridConnectionID)) owners) = core.destination_owners(owners);
    method Action set_binding(HybridDirection incoming, HybridVCID vc, HybridBindingChange change)
        = core.set_binding(incoming, vc, change);
endmodule
endpackage
`endif
