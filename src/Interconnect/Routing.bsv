package Routing;

import FIFO::*;
import FIFOF::*;
import Vector::*;
import Types::*;
import Parameters::*;
import GetPut::*;
import Types::*;
import Connectable::*;

typedef 2 NUM_COMPUTE_TYPES;
typedef 16 NUM_RESOURCES;

// Packet type for mesh interconnect
typedef struct {
    Coords dst;           // Destination coordinates  
    ComputeType local_dest; // 0=PMU, 1-3=PCU0-2
    ChannelMessage payload; // Actual data being routed
} RoutingPacket deriving (Bits, Eq, FShow);

typedef struct {
    StreamID sid;
    Coords coords;
    ComputeType compute_type;
} Entry deriving (Bits, Eq, FShow);

typedef union tagged {
    Entry Tag_Entry;
    StreamID Tag_Requested;
    void Tag_Invalid;
} InternalTableState deriving (Bits, Eq, FShow);

// Direction encoding for mesh routing
typedef enum {
    LOCAL_PMU, LOCAL_PCU_0,
    NORTH, SOUTH, EAST, WEST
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
    Vector#(NUM_COMPUTE_TYPES, FIFOF#(ChannelMessage)) xcu_in,
    Vector#(NUM_COMPUTE_TYPES, FIFOF#(ChannelMessage)) xcu_out,
    Put#(StreamID) lookup_requests,
    GetS#(Tuple3#(StreamID, Coords, ComputeType)) lookup_responses,
    Get#(StreamID) invalidate_target
) (RoutingNode_IFC);
    
    // Local target table (maps PCU index to target coordinates)
    Vector#(NUM_COMPUTE_TYPES, Reg#(InternalTableState)) store_targets <- replicateM(mkReg(tagged Tag_Invalid)); // previous from each direction, PMU, PCU0, PCU1, PCU2
    
    // Helper function for X-Y routing
    function RouteDirection route_packet(Coords current, Coords destination, ComputeType local_dest); // TODO: MORE SOPHISTICATED FUNCTION
        if (destination.x != current.x) begin
            return (destination.x > current.x) ? EAST : WEST;
        end else if (destination.y != current.y) begin
            return (destination.y > current.y) ? SOUTH : NORTH;
        end else begin
            // Local delivery - determine PMU vs specific PCU
            case (local_dest)
                ComputeType_PCU: return LOCAL_PCU_0;
                ComputeType_PMU: return LOCAL_PMU;
                default: return LOCAL_PMU; // Default to PMU if unspecified
            endcase
        end
    endfunction

    function Bool can_route_to(RouteDirection dir);
        case (dir)
            LOCAL_PCU_0: return xcu_in[0].notFull;
            LOCAL_PMU:   return xcu_in[1].notFull;
            NORTH: return north_out.notFull;
            SOUTH: return south_out.notFull;
            EAST: return east_out.notFull;
            WEST: return west_out.notFull;
        endcase
    endfunction

    function Action process_input_direction(RoutingPacket pkt, Action deq_action);
        return action
            RouteDirection dir = route_packet(my_coords, pkt.dst, pkt.local_dest);
            if (can_route_to(dir)) begin
                deq_action;
                case (dir)
                    LOCAL_PCU_0: xcu_in[0].enq(pkt.payload);
                    LOCAL_PMU:   xcu_in[1].enq(pkt.payload);
                    SOUTH: south_out.enq(pkt);
                    EAST: east_out.enq(pkt);
                    WEST: west_out.enq(pkt);
                    NORTH: north_out.enq(pkt);
                endcase
            end
        endaction;
    endfunction

    function Maybe#(UInt#(TLog#(TAdd#(4, NUM_COMPUTE_TYPES)))) get_enq_idx(pkt);
        RouteDirection dir = route_packet(my_coords, pkt.dst, pkt.local_dest);
        Maybe#(UInt#(TLog#(TAdd#(4, NUM_COMPUTE_TYPES)))) r = tagged Invalid;
        if (can_route_to(dir)) begin
            case (dir)
                LOCAL_PCU_0: r = tagged Valid 0;
                LOCAL_PMU: r = tagged Valid 1;
                SOUTH: r = tagged Valid 2;
                EAST: r = tagged Valid 3;
                WEST: r = tagged Valid 4;
                NORTH: r = tagged Valid 5;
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

        Vector#(TAdd#(4, NUM_COMPUTE_TYPES), Maybe#(RoutingPacket)) to_enq = replicate(tagged Invalid);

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

        for (Integer i = 0; i < valueOf(NUM_COMPUTE_TYPES); i = i + 1) begin 
            if (xcu_out[i].notEmpty) begin 
                let msg = xcu_out[i].first();

                // Determine routing destination (same logic as PMU)
                Maybe#(Entry) routing_info = tagged Invalid;
                
                // If matching entry exists, great. 
                // If no entry exists, request. 
                // If response for request is there and it matches, use it.
                if (store_targets[i] matches tagged Tag_Entry .e &&& e.sid == msg.id.sid) begin 
                    routing_info = tagged Valid e;
                end else if (store_targets[i] matches tagged Tag_Requested .tr &&& tr == msg.id.sid) begin 
                    if (!dequeued_response &&& tpl_1(lookup_responses.first) == msg.id.sid) begin 
                        routing_info = tagged Valid Entry {sid: msg.id.sid, coords: tpl_2(lookup_responses.first), compute_type: tpl_3(lookup_responses.first)};
                        store_targets[i] <= tagged Tag_Entry routing_info.Valid;
                        lookup_responses.deq;
                        dequeued_response = True;
                    end 
                end else if (!put) begin 
                    lookup_requests.put(msg.id.sid);
                    store_targets[i] <= tagged Tag_Requested msg.id.sid;
                    put = True;
                end 
                
                // Route the packet
                if (routing_info matches tagged Valid .dest_info) begin
                    let target = dest_info.coords;
                    let local_dest = dest_info.compute_type;
                    
                    let pkt = RoutingPacket {
                        dst: target,
                        local_dest: local_dest,
                        payload: msg
                    };
                    
                    if (get_enq_idx(pkt) matches tagged Valid .idx &&& to_enq[idx] matches tagged Invalid) begin 
                        to_enq[idx] = tagged Valid pkt;
                        xcu_out[i].deq;
                    end
                end
            end
        end

        enqueue_if_xcu(to_enq[0], xcu_in[0]);
        enqueue_if_xcu(to_enq[1], xcu_in[1]);
        enqueue_if_router(to_enq[2], south_out);
        enqueue_if_router(to_enq[3], east_out);
        enqueue_if_router(to_enq[4], west_out);
        enqueue_if_router(to_enq[5], north_out);
    endrule

    Vector#(NUM_COMPUTE_TYPES, Put#(ChannelMessage)) xcu_inputs_impl = newVector;
    Vector#(NUM_COMPUTE_TYPES, Get#(ChannelMessage)) xcu_outputs_impl = newVector;

    for (Integer i = 0; i < valueOf(NUM_COMPUTE_TYPES); i = i + 1) begin
        xcu_inputs_impl[i] = interface Put;
            method Action put(ChannelMessage msg) if (xcu_out[i].notFull);
                xcu_out[i].enq(msg);
            endmethod
        endinterface;
        
        xcu_outputs_impl[i] = interface Get;
            method ActionValue#(ChannelMessage) get() if (xcu_in[i].notEmpty);
                xcu_in[i].deq();
                return xcu_in[i].first();
            endmethod
        endinterface;
    end
    
endmodule

// Top-level mesh interconnect
interface RoutingMesh_IFC;
    // Access to individual routing nodes
    interface Vector#(NUM_PMUS, Vector#(NUM_PMUS, RoutingNode_IFC)) nodes;
endinterface

module mkRoutingMesh (RoutingMesh_IFC);
    // Create shared FIFOs - need NUM_COMPUTE_TYPES sets for bidirectional communication
    // North-to-South channels: (NUM_PMUS+1) x NUM_PMUS FIFOs
    Vector#(TAdd#(NUM_PMUS, 1), Vector#(NUM_PMUS, FIFOF#(RoutingPacket))) ns_channels <- replicateM(replicateM(mkGFIFOF(True, True)));
    
    // South-to-North channels: (NUM_PMUS+1) x NUM_PMUS FIFOs  
    Vector#(TAdd#(NUM_PMUS, 1), Vector#(NUM_PMUS, FIFOF#(RoutingPacket))) sn_channels <- replicateM(replicateM(mkGFIFOF(True, True)));
    
    // West-to-East channels: NUM_PMUS x (NUM_PMUS+1) FIFOs
    Vector#(NUM_PMUS, Vector#(TAdd#(NUM_PMUS, 1), FIFOF#(RoutingPacket))) we_channels <- replicateM(replicateM(mkGFIFOF(True, True)));
    
    // East-to-West channels: NUM_PMUS x (NUM_PMUS+1) FIFOs
    Vector#(NUM_PMUS, Vector#(TAdd#(NUM_PMUS, 1), FIFOF#(RoutingPacket))) ew_channels <- replicateM(replicateM(mkGFIFOF(True, True)));

    // Compute nodes
    Vector#(NUM_PMUS, Vector#(TAdd#(NUM_PMUS, 1), Vector#(NUM_COMPUTE_TYPES, FIFOF#(ChannelMessage)))) xcu_in <- replicateM(replicateM(replicateM(mkGFIFOF(True, True))));
    Vector#(NUM_PMUS, Vector#(TAdd#(NUM_PMUS, 1), Vector#(NUM_COMPUTE_TYPES, FIFOF#(ChannelMessage)))) xcu_out <- replicateM(replicateM(replicateM(mkGFIFOF(True, True))));

    // Create routing nodes with properly wired shared FIFOs
    Vector#(NUM_PMUS, Vector#(NUM_PMUS, RoutingNode_IFC)) routing_nodes = newVector;

    let lookup_requests <- mkRWire();
    let lookup_responses <- mkFIFO();
    let invalidate_target <- mkRWire();
    
    for (Integer y = 0; y < valueOf(NUM_PMUS); y = y + 1) begin
        routing_nodes[y] = newVector;
        for (Integer x = 0; x < valueOf(NUM_PMUS); x = x + 1) begin
            Coords coords = Coords { x: fromInteger(x), y: fromInteger(y) };
            
            // Wire shared FIFOs to this node:
            // - ns_channels[y][x]: north-to-south packets from (y-1,x) to (y,x)
            // - sn_channels[y+1][x]: south-to-north packets from (y+1,x) to (y,x)
            // - we_channels[y][x]: west-to-east packets from (y,x-1) to (y,x)  
            // - ew_channels[y][x+1]: east-to-west packets from (y,x+1) to (y,x)
            routing_nodes[y][x] <- mkRoutingNode(
                coords,
                ns_channels[y][x],       // north_in (from northern neighbor)
                sn_channels[y+1][x],     // south_in (from southern neighbor)
                ew_channels[y][x+1],     // east_in (from eastern neighbor)  
                we_channels[y][x],       // west_in (from western neighbor)
                sn_channels[y][x],       // north_out (to northern neighbor)
                ns_channels[y+1][x],     // south_out (to southern neighbor)
                we_channels[y][x+1],     // east_out (to eastern neighbor)
                ew_channels[y][x],       // west_out (to western neighbor)
                xcu_in[y][x],
                xcu_out[y][x],
                toPut(lookup_requests),
                fifoToGetS(lookup_responses),
                toGet(invalidate_target)
            );
        end
    end
    
    interface nodes = routing_nodes;

endmodule

endpackage