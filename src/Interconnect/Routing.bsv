package Routing;

import FIFO::*;
import FIFOF::*;
import Vector::*;
import Types::*;
import Parameters::*;
import PMU::*;
import Operation::*;
import GetPut::*;
import Types::*;
import Connectable::*;

// Packet type for mesh interconnect
typedef struct {
    Coords dst;           // Destination coordinates  
    UInt#(4) local_dest; // 0=PMU, 1-3=PCU0-2
    ChannelMessageWithID payload; // Actual data being routed
} RoutingPacket deriving (Bits, Eq, FShow);

// Direction encoding for mesh routing
typedef enum {
    LOCAL_PMU, LOCAL_PCU_0, LOCAL_PCU_1, LOCAL_PCU_2,
    NORTH, SOUTH, EAST, WEST
} RouteDirection deriving (Bits, Eq, FShow);

// Interface for routing table that maps stream IDs to coordinates
interface StreamTable_IFC;
    method Action insert(StreamID sid, Coords target, UInt#(4) local_dest);
    method ActionValue#(Maybe#(Tuple2#(Coords, UInt#(4)) )) lookup(StreamID sid);
    method Action clear();
endinterface

// Simple associative table for stream ID -> coordinate mapping
module mkStreamTable (StreamTable_IFC); // TODO: MORE SOPHISTICATED DATA STRUCTURE -> WILL MATTER WHEN THERE IS FAIRNESS IN ORDERING
    // Stream table -> tracking the (x, y) that the inputs from pcus and pmus can handle
    Vector#(4, Reg#(Maybe#(Tuple3#(StreamID, Coords, UInt#(4))))) stream_table <- replicateM(mkReg(tagged Invalid));
    Reg#(UInt#(2)) next_slot <- mkReg(0);

    method Action insert(StreamID sid, Coords target, UInt#(4) local_dest);
        // Simple round-robin replacement policy
        stream_table[next_slot] <= tagged Valid tuple3(sid, target, local_dest);
        next_slot <= next_slot + 1;
    endmethod

    method ActionValue#(Maybe#(Tuple2#(Coords, UInt#(4)) )) lookup(StreamID sid);
        Maybe#(Tuple2#(Coords, UInt#(4)) ) result = tagged Invalid;
        for (Integer i = 0; i < 4; i = i + 1) begin
            if (stream_table[i] matches tagged Valid .entry &&& tpl_1(entry) == sid) begin
                result = tagged Valid tuple2(tpl_2(entry), tpl_3(entry));
            end
        end
        return result;
    endmethod

    method Action clear();
        for (Integer i = 0; i < 4; i = i + 1) begin
            stream_table[i] <= tagged Invalid;
        end
        next_slot <= 0;
    endmethod
endmodule

// Interface for routing node
interface RoutingNode_IFC;
    // Connection to local PMU
    method Action put_from_pmu(ChannelMessageWithID msg);
    method ActionValue#(ChannelMessageWithID) get_to_pmu();
    
    // Connections to PCUs (vector of interfaces)
    interface Vector#(3, Put#(ChannelMessageWithID)) pcu_inputs;  // From PCUs
    interface Vector#(3, Get#(ChannelMessageWithID)) pcu_outputs; // To PCUs
    
    // Stream table management
    method Action register_stream(StreamID sid, Coords target, UInt#(4) local_dest);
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
    FIFOF#(RoutingPacket) west_out    // Shared with western neighbor
) (RoutingNode_IFC);
    // Local FIFOs for PMU and PCUs
    FIFOF#(ChannelMessageWithID) pmu_in <- mkGFIFOF(True, True);  // To PMU
    FIFOF#(ChannelMessageWithID) pmu_out <- mkGFIFOF(True, True);  // From PMU
    Vector#(3, FIFOF#(ChannelMessageWithID)) pcu_in <- replicateM(mkGFIFOF(True, True));   // To PCUs
    Vector#(3, FIFOF#(ChannelMessageWithID)) pcu_out <- replicateM(mkGFIFOF(True, True));  // From PCUs

    // Routing tables
    StreamTable_IFC stream_table <- mkStreamTable;
    
    // Local target table (maps PCU index to target coordinates)
    Vector#(4, Reg#(Maybe#(Tuple2#(Coords, UInt#(4))))) store_targets <- replicateM(mkReg(tagged Invalid)); // previous from each direction, PMU, PCU0, PCU1, PCU2
    
    // Helper function for X-Y routing
    function RouteDirection route_packet(Coords current, Coords destination, UInt#(4) local_dest); // TODO: MORE SOPHISTICATED FUNCTION
        if (destination.x != current.x) begin
            return (destination.x > current.x) ? EAST : WEST;
        end else if (destination.y != current.y) begin
            return (destination.y > current.y) ? SOUTH : NORTH;
        end else begin
            // Local delivery - determine PMU vs specific PCU
            case (local_dest)
                0: return LOCAL_PMU;
                1: return LOCAL_PCU_0;
                2: return LOCAL_PCU_1;
                3: return LOCAL_PCU_2;
                default: return LOCAL_PMU; // Default to PMU if unspecified
            endcase
        end
    endfunction

    function Bool can_route_to(RouteDirection dir);
        case (dir)
            LOCAL_PMU: return pmu_in.notFull;
            LOCAL_PCU_0: return pcu_in[0].notFull;
            LOCAL_PCU_1: return pcu_in[1].notFull; 
            LOCAL_PCU_2: return pcu_in[2].notFull;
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
                    LOCAL_PMU: pmu_in.enq(pkt.payload);
                    LOCAL_PCU_0: pcu_in[0].enq(pkt.payload);
                    LOCAL_PCU_1: pcu_in[1].enq(pkt.payload);
                    LOCAL_PCU_2: pcu_in[2].enq(pkt.payload);
                    SOUTH: south_out.enq(pkt);
                    EAST: east_out.enq(pkt);
                    WEST: west_out.enq(pkt);
                    NORTH: north_out.enq(pkt);
                endcase
            end
        endaction;
    endfunction
    
    (* mutually_exclusive = "send_from_pcu_0, send_from_pcu_1, send_from_pcu_2, send_from_pmu" *)
    (* descending_urgency = "send_from_pmu, send_from_pcu_0, send_from_pcu_1, send_from_pcu_2, route_packets" *)
    
    // Main routing rule - handles packets from all mesh inputs
    rule route_packets;
        if (north_in.notEmpty) begin
            process_input_direction(north_in.first, north_in.deq);
        end else if (south_in.notEmpty) begin
            process_input_direction(south_in.first, south_in.deq);
        end else if (east_in.notEmpty) begin
            process_input_direction(east_in.first, east_in.deq);
        end else if (west_in.notEmpty) begin
            process_input_direction(west_in.first, west_in.deq);
        end
    endrule
    
    // Handle outgoing packets from local PMU
    rule send_from_pmu if (pmu_out.notEmpty);
        let msg = pmu_out.first();
        
        // Determine routing destination
        Maybe#(Tuple2#(Coords, UInt#(4))) routing_info = tagged Invalid;
        
        if (msg.stream_id matches tagged Valid .sid) begin // Message is coming from a pmu so it should only have a stream_id, not a target yet. Might not have either
            // Message has stream ID - look up target in stream table
            let stream_lookup <- stream_table.lookup(sid);
            if (stream_lookup matches tagged Valid .dest_info) begin
                routing_info = stream_lookup;
                if (msg.channel_message matches tagged Tag_EndToken .*) begin
                    store_targets[0] <= tagged Invalid; // Clear target on end token
                end else begin
                    store_targets[0] <= stream_lookup; // Remember for future messages without stream_id
                end
                $display("PMU routing stream %d to (%d,%d) local_dest=%d", 
                        sid, tpl_1(dest_info).x, tpl_1(dest_info).y, tpl_2(dest_info));
            end else begin
                $display("Warning: Stream %d not found in stream table", sid);
            end
        end else if (store_targets[0] matches tagged Valid .dest_info) begin
            routing_info = store_targets[0]; // Use last known target if available
            if (msg.channel_message matches tagged Tag_EndToken .*) begin
                store_targets[0] <= tagged Invalid; // Clear target on end token
            end
        end

        // Route the packet
        if (routing_info matches tagged Valid .dest_info) begin
            let target = tpl_1(dest_info);
            let local_dest = tpl_2(dest_info);
            
            let pkt = RoutingPacket {
                dst: target,
                local_dest: local_dest,
                payload: msg
            };

            process_input_direction(pkt, pmu_out.deq);
        end else begin
            $display("Dropping PMU packet - no valid routing destination");
        end
    endrule
    
    // Handle outgoing packets from PCUs
    rule send_from_pcu_0 if (pcu_out[0].notEmpty);
        let msg = pcu_out[0].first();

        // Determine routing destination (same logic as PMU)
        Maybe#(Tuple2#(Coords, UInt#(4))) routing_info = tagged Invalid;
        
        if (msg.stream_id matches tagged Valid .sid) begin // Message has stream ID - look up target in stream table, should not yet have a target
            // Message has stream ID - look up target in stream table
            let stream_lookup <- stream_table.lookup(sid);
            if (stream_lookup matches tagged Valid .dest_info) begin
                routing_info = stream_lookup;
                if (msg.channel_message matches tagged Tag_EndToken .*) begin
                    store_targets[1] <= tagged Invalid; // Clear target on end token
                end else begin
                    store_targets[1] <= stream_lookup; // Remember for future messages without stream_id
                end
                $display("PCU %d routing stream %d to (%d,%d) local_dest=%d", 
                        0, sid, tpl_1(dest_info).x, tpl_1(dest_info).y, tpl_2(dest_info));
            end else begin
                $display("Warning: Stream %d not found in stream table", sid);
            end
        end else if (store_targets[1] matches tagged Valid .dest_info) begin
            routing_info = store_targets[1]; // Use last known target if available
            if (msg.channel_message matches tagged Tag_EndToken .*) begin
                store_targets[1] <= tagged Invalid; // Clear target on end token
            end
        end
        
        // Route the packet
        if (routing_info matches tagged Valid .dest_info) begin
            let target = tpl_1(dest_info);
            let local_dest = tpl_2(dest_info);
            
            let pkt = RoutingPacket {
                dst: target,
                local_dest: local_dest,
                payload: msg
            };
            
            process_input_direction(pkt, pcu_out[0].deq);
        end else begin
            $display("Dropping PCU %d packet - no valid routing destination", 0);
        end
    endrule

    rule send_from_pcu_1 if (pcu_out[1].notEmpty);
        let msg = pcu_out[1].first();

        // Determine routing destination (same logic as PMU)
        Maybe#(Tuple2#(Coords, UInt#(4))) routing_info = tagged Invalid;
        
        if (msg.stream_id matches tagged Valid .sid) begin // Message has stream ID - look up target in stream table, should not yet have a target
            // Message has stream ID - look up target in stream table
            let stream_lookup <- stream_table.lookup(sid);
            if (stream_lookup matches tagged Valid .dest_info) begin
                routing_info = stream_lookup;
                if (msg.channel_message matches tagged Tag_EndToken .*) begin
                    store_targets[2] <= tagged Invalid; // Clear target on end token
                end else begin
                    store_targets[2] <= stream_lookup; // Remember for future messages without stream_id
                end
                $display("PCU %d routing stream %d to (%d,%d) local_dest=%d", 
                        1, sid, tpl_1(dest_info).x, tpl_1(dest_info).y, tpl_2(dest_info));
            end else begin
                $display("Warning: Stream %d not found in stream table", sid);
            end
        end else if (store_targets[2] matches tagged Valid .dest_info) begin
            routing_info = store_targets[2]; // Use last known target if available
            if (msg.channel_message matches tagged Tag_EndToken .*) begin
                store_targets[2] <= tagged Invalid; // Clear target on end token
            end
        end
        
        // Route the packet
        if (routing_info matches tagged Valid .dest_info) begin
            let target = tpl_1(dest_info);
            let local_dest = tpl_2(dest_info);
            
            let pkt = RoutingPacket {
                dst: target,
                local_dest: local_dest,
                payload: msg
            };
            
            process_input_direction(pkt, pcu_out[1].deq);
        end else begin
            $display("Dropping PCU %d packet - no valid routing destination", 1);
        end
    endrule

    rule send_from_pcu_2 if (pcu_out[2].notEmpty);
        let msg = pcu_out[2].first();

        // Determine routing destination (same logic as PMU)
        Maybe#(Tuple2#(Coords, UInt#(4))) routing_info = tagged Invalid;
        
        if (msg.stream_id matches tagged Valid .sid) begin // Message has stream ID - look up target in stream table, should not yet have a target
            // Message has stream ID - look up target in stream table
            let stream_lookup <- stream_table.lookup(sid);
            if (stream_lookup matches tagged Valid .dest_info) begin
                routing_info = stream_lookup;
                if (msg.channel_message matches tagged Tag_EndToken .*) begin
                    store_targets[3] <= tagged Invalid; // Clear target on end token
                end else begin
                    store_targets[3] <= stream_lookup; // Remember for future messages without stream_id
                end
                $display("PCU %d routing stream %d to (%d,%d) local_dest=%d", 
                        2, sid, tpl_1(dest_info).x, tpl_1(dest_info).y, tpl_2(dest_info));
            end else begin
                $display("Warning: Stream %d not found in stream table", sid);
            end
        end else if (store_targets[3] matches tagged Valid .dest_info) begin
            routing_info = store_targets[3]; // Use last known target if available
            if (msg.channel_message matches tagged Tag_EndToken .*) begin
                store_targets[3] <= tagged Invalid; // Clear target on end token
            end
        end
        
        // Route the packet
        if (routing_info matches tagged Valid .dest_info) begin
            let target = tpl_1(dest_info);
            let local_dest = tpl_2(dest_info);
            
            let pkt = RoutingPacket {
                dst: target,
                local_dest: local_dest,
                payload: msg
            };
            
            process_input_direction(pkt, pcu_out[2].deq);
        end else begin
            $display("Dropping PCU %d packet - no valid routing destination", 2);
        end
    endrule
    
    // PCU interfaces
    Vector#(3, Put#(ChannelMessageWithID)) pcu_inputs_impl = newVector;
    Vector#(3, Get#(ChannelMessageWithID)) pcu_outputs_impl = newVector;

    for (Integer i = 0; i < 3; i = i + 1) begin
        pcu_inputs_impl[i] = interface Put;
            method Action put(ChannelMessageWithID msg) if (pcu_out[i].notFull);
                pcu_out[i].enq(msg);
            endmethod
        endinterface;
        
        pcu_outputs_impl[i] = interface Get;
            method ActionValue#(ChannelMessageWithID) get() if (pcu_in[i].notEmpty);
                pcu_in[i].deq();
                return pcu_in[i].first();
            endmethod
        endinterface;
    end

    // Assign the vectors to the interface members
    interface pcu_inputs = pcu_inputs_impl;
    interface pcu_outputs = pcu_outputs_impl;
    
    // PMU interface methods
    method Action put_from_pmu(ChannelMessageWithID msg) if (pmu_out.notFull);
        pmu_out.enq(msg);
    endmethod
    
    method ActionValue#(ChannelMessageWithID) get_to_pmu() if (pmu_in.notEmpty);
        pmu_in.deq();
        return pmu_in.first();
    endmethod

    // Stream table management
    method Action register_stream(StreamID sid, Coords target, UInt#(4) local_dest);
        stream_table.insert(sid, target, local_dest);
    endmethod
    
endmodule

// Top-level mesh interconnect
interface RoutingMesh_IFC;
    // Access to individual routing nodes
    interface Vector#(NUM_PMUS, Vector#(NUM_PMUS, RoutingNode_IFC)) nodes;
endinterface

module mkRoutingMesh (RoutingMesh_IFC);
    // Create shared FIFOs - need 4 sets for bidirectional communication
    // North-to-South channels: (NUM_PMUS+1) x NUM_PMUS FIFOs
    Vector#(TAdd#(NUM_PMUS, 1), Vector#(NUM_PMUS, FIFOF#(RoutingPacket))) ns_channels <- replicateM(replicateM(mkGFIFOF(True, True)));
    
    // South-to-North channels: (NUM_PMUS+1) x NUM_PMUS FIFOs  
    Vector#(TAdd#(NUM_PMUS, 1), Vector#(NUM_PMUS, FIFOF#(RoutingPacket))) sn_channels <- replicateM(replicateM(mkGFIFOF(True, True)));
    
    // West-to-East channels: NUM_PMUS x (NUM_PMUS+1) FIFOs
    Vector#(NUM_PMUS, Vector#(TAdd#(NUM_PMUS, 1), FIFOF#(RoutingPacket))) we_channels <- replicateM(replicateM(mkGFIFOF(True, True)));
    
    // East-to-West channels: NUM_PMUS x (NUM_PMUS+1) FIFOs
    Vector#(NUM_PMUS, Vector#(TAdd#(NUM_PMUS, 1), FIFOF#(RoutingPacket))) ew_channels <- replicateM(replicateM(mkGFIFOF(True, True)));

    // Create routing nodes with properly wired shared FIFOs
    Vector#(NUM_PMUS, Vector#(NUM_PMUS, RoutingNode_IFC)) routing_nodes = newVector;
    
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
                ew_channels[y][x]        // west_out (to western neighbor)
            );
        end
    end
    
    interface nodes = routing_nodes;

endmodule

endpackage