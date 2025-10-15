package Routing;

import FIFO::*;
import FIFOF::*;
import Vector::*;
import Types::*;
import Parameters::*;
import GetPut::*;
import Types::*;
import Connectable::*;

typedef 4 NUM_COMPUTE_TYPES;
typedef 4 MAX_NUM_PORTS;
typedef UInt#(TLog#(MAX_NUM_PORTS)) Port_T;
typedef UInt#(TLog#(NUM_COMPUTE_TYPES)) ComputeType_T;

// Packet type for mesh interconnect
typedef struct {
    Coords dst;           // Destination coordinates  
    ComputeType_T local_dest; // 0=PMU, 1-3=PCU0-2
    PortID portid; // Portid within the compute unit
    ChannelMessage payload; // Actual data being routed
} RoutingPacket deriving (Bits, Eq, FShow);

typedef struct {
    StreamID sid;
    Coords coords;
    ComputeType_T compute_type;
} Entry deriving (Bits, Eq, FShow);

typedef union tagged {
    Entry Tag_Entry;
    StreamID Tag_Requested;
    void Tag_Invalid;
} InternalTableState deriving (Bits, Eq, FShow);

// Direction encoding for mesh routing
typedef union tagged {
    Tuple2#(ComputeType_T, PortID) Local;
    void North;
    void South;
    void East;
    void West;
} RouteDirection deriving (Bits, Eq, FShow);

// Interface for routing node
interface RoutingNode_IFC;
endinterface

module mkRoutingNode#(
    Coords my_coords,
    // Shared FIFOs for mesh interconnect - directly passed in
    FIFOF#(RoutingPacket) north_in,  // Shared with northern neighbor
    FIFOF#(RoutingPacket) south_in,  // Shared with southern neighbor  
    FIFOF#(RoutingPacket) east_in,   // Shared with eastern neighbor
    FIFOF#(RoutingPacket) west_in,    // Shared with western neighbor
    FIFOF#(RoutingPacket) north_out,  // Shared with northern neighbor
    FIFOF#(RoutingPacket) south_out,  // Shared with southern neighbor  
    FIFOF#(RoutingPacket) east_out,   // Shared with eastern neighbor
    FIFOF#(RoutingPacket) west_out,    // Shared with western neighbor
    Vector#(TMul#(NUM_COMPUTE_TYPES, MAX_NUM_PORTS), FIFOF#(ChannelMessage)) xcu_in,
    Vector#(TMul#(NUM_COMPUTE_TYPES, MAX_NUM_PORTS), FIFOF#(ChannelMessage)) xcu_out,
    FIFOF#(StreamID) lookup_requests,
    FIFOF#(Entry) lookup_responses,
    Get#(StreamID) invalidate_target
) (RoutingNode_IFC);
    
    // Local target table (maps PCU index to target coordinates)
    Reg#(Vector#(TMul#(NUM_COMPUTE_TYPES, MAX_NUM_PORTS), InternalTableState)) store_targets <- mkReg(replicate(tagged Tag_Invalid)); // previous from each direction, PMU, PCU0, PCU1, PCU2
    
    function UInt#(32) toIdx(cid, pid);
        UInt#(32) cid_ = extend(cid);
        UInt#(32) pid_ = extend(pid);
        return cid_ * fromInteger(valueOf(MAX_NUM_PORTS)) + pid_;
    endfunction 

    // Helper function for X-Y routing
    function RouteDirection route_packet(Coords current, Coords destination, ComputeType_T local_dest, PortID portid); // TODO: MORE SOPHISTICATED FUNCTION
        if (destination.x != current.x) begin
            return (destination.x > current.x) ? East : West;
        end else if (destination.y != current.y) begin
            return (destination.y > current.y) ? South : North;
        end else begin
            // Local delivery - determine PMU vs specific PCU
            return tagged Local tuple2(local_dest, portid);
        end
    endfunction

    function Bool can_route_to(RouteDirection dir);
        case (dir) matches
            tagged Local {.cid, .pid}: return xcu_in[toIdx(cid, pid)].notFull;
            tagged North: return north_out.notFull;
            tagged South: return south_out.notFull;
            tagged East: return east_out.notFull;
            tagged West: return west_out.notFull;
        endcase
    endfunction

    function Maybe#(UInt#(TLog#(TAdd#(4, NUM_COMPUTE_TYPES)))) get_enq_idx(pkt);
        RouteDirection dir = route_packet(my_coords, pkt.dst, pkt.local_dest, pkt.portid);
        Maybe#(UInt#(TLog#(TAdd#(4, NUM_COMPUTE_TYPES)))) r = tagged Invalid;
        if (can_route_to(dir)) begin
            case (dir) matches
                tagged Local {.tid, .pid}: begin 
                    UInt#(TLog#(TAdd#(4, NUM_COMPUTE_TYPES))) v = 4;
                    v = v + extend(tid) * fromInteger(valueOf(MAX_NUM_PORTS));
                    v = v + extend(pid);
                    r = tagged Valid v;
                end
                tagged South: r = tagged Valid 0;
                tagged East: r = tagged Valid 1;
                tagged West: r = tagged Valid 2;
                tagged North: r = tagged Valid 3;
            endcase
        end
        return r;
    endfunction 
    
    function Action enqueue_if_router(Maybe#(RoutingPacket) x, FIFOF#(RoutingPacket) y);
        return action 
            if (x matches tagged Valid .v) begin 
                y.enq(v);
            end
        endaction;
    endfunction 

    function Action enqueue_if_xcu(Maybe#(RoutingPacket) x, FIFOF#(ChannelMessage) y);
        return action 
            if (x matches tagged Valid .v) begin 
                y.enq(v.payload);
            end
        endaction;
    endfunction 

    // Handle outgoing packets from xCUs
    rule send_from_xcu;
        Bool put = False;
        Bool dequeued_response = False;

        Vector#(TAdd#(4, TMul#(NUM_COMPUTE_TYPES, MAX_NUM_PORTS)), Maybe#(RoutingPacket)) to_enq = replicate(tagged Invalid);

        if (north_in.notEmpty) begin
            if (get_enq_idx(north_in.first) matches tagged Valid .idx &&& to_enq[idx] matches tagged Invalid) begin 
                to_enq[idx] = tagged Valid north_in.first;
                north_in.deq;
            end 
        end else if (south_in.notEmpty) begin
            if (get_enq_idx(south_in.first) matches tagged Valid .idx &&& to_enq[idx] matches tagged Invalid) begin 
                to_enq[idx] = tagged Valid south_in.first;
                south_in.deq;
            end 
        end else if (east_in.notEmpty) begin
            if (get_enq_idx(east_in.first) matches tagged Valid .idx &&& to_enq[idx] matches tagged Invalid) begin 
                to_enq[idx] = tagged Valid east_in.first;
                east_in.deq;
            end 
        end else if (west_in.notEmpty) begin
            if (get_enq_idx(west_in.first) matches tagged Valid .idx &&& to_enq[idx] matches tagged Invalid) begin 
                to_enq[idx] = tagged Valid west_in.first;
                west_in.deq;
            end 
        end

        function Maybe#(ChannelMessage) get_msg(FIFOF#(ChannelMessage) x); 
            Maybe#(ChannelMessage) msg;
            if (x.notEmpty()) begin 
                msg = tagged Valid x.first;
            end else begin 
                msg = tagged Invalid;
            end 
            return msg;
        endfunction

        function InternalTableState update(Maybe#(Entry) e, InternalTableState s);
            InternalTableState r = s;
            if (e matches tagged Valid .ev &&& s matches tagged Tag_Requested .rid &&& rid == ev.sid) begin 
                r = tagged Tag_Entry ev;
            end
            return r;
        endfunction 

        function not_allocated_but_ready(Tuple2#(InternalTableState, Maybe#(ChannelMessage)) v);
            let x = False;
            if (tpl_2(v) matches tagged Valid .mv &&& tpl_1(v) matches tagged Tag_Entry .e &&& mv.id.sid == e.sid) begin
                x = True;
            end 
            return x;
        endfunction 

        let new_target = tagged Invalid;
        if (lookup_responses.notEmpty) begin 
            new_target = tagged Valid lookup_responses.first;
            lookup_responses.deq;
        end
        let new_store_targets = map(update(new_target), store_targets);
        let msgs = map(get_msg, xcu_out);

        if (lookup_requests.notFull &&& findIndex(not_allocated_but_ready, zip(new_store_targets, msgs)) matches tagged Valid .i) begin
            StreamID id_with_unknown_target = msgs[i].Valid.id.sid;
            new_store_targets[i] = tagged Tag_Requested id_with_unknown_target;
            lookup_requests.enq(id_with_unknown_target);
        end

        function routable(Tuple2#(Maybe#(ChannelMessage), InternalTableState) q);
            let x = False;
            if (tpl_1(q) matches tagged Valid .v &&& tpl_2(q) matches tagged Tag_Entry .e &&& v.id.sid == e.sid) begin 
                x = True;
            end 
            return x;
        endfunction 

        let all_routable = map(routable, zip(msgs, new_store_targets));


        foreach output o_i: 

            findIndex(input i with target output o_i)
            i.deq;
        
        
        // for (UInt#(32) i = 0; i < fromInteger(valueOf(TMul#(NUM_COMPUTE_TYPES, MAX_NUM_PORTS))); i = i + 1) begin 
        //     // Route the packet
        //     if (all_routable[i]) begin
        //         let pkt = RoutingPacket {
        //             dst: new_store_targets[i].Tag_Entry.coords,
        //             local_dest: new_store_targets[i].Tag_Entry.compute_type,
        //             portid: msgs[i].Valid.id.pid,
        //             payload: msgs[i].Valid
        //         };
        //         
        //         if (get_enq_idx(pkt) matches tagged Valid .idx &&& to_enq[idx] matches tagged Invalid) begin 
        //             to_enq[idx] = tagged Valid pkt;
        //             xcu_out[i].deq;
        //         end
        //     end
        // end

        store_targets <= new_store_targets;
        
        for (UInt#(32) i = 0; i < fromInteger(valueOf(TMul#(NUM_COMPUTE_TYPES, MAX_NUM_PORTS))); i = i + 1) begin 
            enqueue_if_xcu(to_enq[i+4], xcu_in[i]);
        end 
        enqueue_if_router(to_enq[0], south_out);
        enqueue_if_router(to_enq[1], east_out);
        enqueue_if_router(to_enq[2], west_out);
        enqueue_if_router(to_enq[3], north_out);
    endrule
endmodule

// Top-level mesh interconnect
interface RoutingMesh_IFC;
    // Access to individual routing nodes
    interface Vector#(NUM_PMUS, Vector#(NUM_PMUS, RoutingNode_IFC)) nodes;
endinterface

module mkRoutingMesh (RoutingMesh_IFC);
    Vector#(TMul#(NUM_PMUS, TAdd#(NUM_PMUS, 1)), FIFOF#(RoutingPacket)) ns_channels <- replicateM(mkGFIFOF(True, True));
    Vector#(TMul#(NUM_PMUS, TAdd#(NUM_PMUS, 1)), FIFOF#(RoutingPacket)) sn_channels <- replicateM(mkGFIFOF(True, True));
    Vector#(TMul#(NUM_PMUS, TAdd#(NUM_PMUS, 1)), FIFOF#(RoutingPacket)) we_channels <- replicateM(mkGFIFOF(True, True));
    Vector#(TMul#(NUM_PMUS, TAdd#(NUM_PMUS, 1)), FIFOF#(RoutingPacket)) ew_channels <- replicateM(mkGFIFOF(True, True));
    
    Vector#(TMul#(NUM_PMUS, NUM_PMUS), Vector#(TMul#(NUM_COMPUTE_TYPES, MAX_NUM_PORTS), FIFOF#(ChannelMessage))) xcu_in <- replicateM(replicateM(mkGFIFOF(True, True)));
    Vector#(TMul#(NUM_PMUS, NUM_PMUS), Vector#(TMul#(NUM_COMPUTE_TYPES, MAX_NUM_PORTS), FIFOF#(ChannelMessage))) xcu_out <- replicateM(replicateM(mkGFIFOF(True, True)));

    // Create routing nodes with properly wired shared FIFOs
    Vector#(TMul#(NUM_PMUS, NUM_PMUS), RoutingNode_IFC) routing_nodes = newVector;

    FIFOF#(StreamID) lookup_requests <- mkFIFOF();
    FIFOF#(Entry) lookup_responses <- mkFIFOF();
    RWire#(StreamID) invalidate_target <- mkRWire();
    
    function coords_to_idx(x, y) = fromInteger(valueOf(NUM_PMUS)) * y + x;

    for (UInt#(32) y = 0; y < fromInteger(valueOf(NUM_PMUS)); y = y + 1) begin
        for (UInt#(32) x = 0; x < fromInteger(valueOf(NUM_PMUS)); x = x + 1) begin
            Coords coords = Coords { x: truncate(x), y: truncate(y) };
            
            // Wire shared FIFOs to this node:
            // - ns_channels[y][x]: north-to-south packets from (y-1,x) to (y,x)
            // - sn_channels[y+1][x]: south-to-north packets from (y+1,x) to (y,x)
            // - we_channels[y][x]: west-to-east packets from (y,x-1) to (y,x)  
            // - ew_channels[y][x+1]: east-to-west packets from (y,x+1) to (y,x)
            routing_nodes[coords_to_idx(x, y)] <- mkRoutingNode(
                coords,

                ns_channels[coords_to_idx(x, y)],       // north_in (from northern neighbor)
                sn_channels[coords_to_idx(x, y+1)],     // south_in (from southern neighbor)
                ew_channels[coords_to_idx(x+1, y)],     // east_in (from eastern neighbor)  
                we_channels[coords_to_idx(x, y)],       // west_in (from western neighbor)

                sn_channels[coords_to_idx(x, y)],       // north_out (to northern neighbor)
                ns_channels[coords_to_idx(x, y+1)],     // south_out (to southern neighbor)
                we_channels[coords_to_idx(x+1, y)],     // east_out (to eastern neighbor)
                ew_channels[coords_to_idx(x, y)],       // west_out (to western neighbor)

                xcu_in[coords_to_idx(x, y)],
                xcu_out[coords_to_idx(x, y)],
                lookup_requests,
                lookup_responses,
                toGet(invalidate_target)
            );
        end
    end
endmodule

endpackage