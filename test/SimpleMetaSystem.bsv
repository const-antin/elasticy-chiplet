import Interconnect::*;
import Scheduler::*;
import Types::*;
import InterconnectTypes::*;
import Vector::*;
import PreemptionTable::*;
import FIFOF::*;
import ActivityTypes::*;
import Configs::*;
import Reconfigurable_META_CHAIN_3::*;
import Routing::*;
import SpecialFIFOs::*;
import FIFONto1::*;
import Connectable::*;
import StmtFSM::*;
import Reconfigurable_Any::*;
import SerDesInstruction::*;
import GetPut::*;
import DReg::*;
import ConfigReg::*;
import Parameters::*;
// import FixedSynthWrappers::*;
import CommitToFIFO::*;
import HandshakeTypes::*;
import HandshakeOutput::*;

typedef 80 NUM_ENTRIES;  // Preemption table entries (should be >= MAX_STREAM_IDS_PER_TYPE)
typedef 15 NUM_DEPTH;
typedef 3 NUM_RESOURCES;  // 3 Meta units
typedef 80 NUM_INSTRUCTIONS;  // Number of instructions that can be stored
typedef 20 MAX_STREAM_IDS_PER_TYPE;  // Maximum stream IDs per compute type

(* synthesize *)
module mkInterconnect_1x4_5#(Bit#(4) port_id)(InterconnectIfc#(1, 4));
    let ic <- mkInterconnect(5, port_id);
    return ic;
endmodule

(* synthesize *)
module mkInstructionDecoder_AnyGroupConfig_NUM_INSTRUCTIONS(InstructionDecoder#(AnyGroupConfig, NUM_INSTRUCTIONS));
    let d <- mkInstructionDecoder;
    return d;
endmodule


// Layout: 1 column x 4 rows
// Column 0: p-table at (0,0), Meta at (0,1), (0,2), (0,3)
//
// Visual layout:
//
//         1
//       -----
//   1 | p-table
//   2 | Meta
//   3 | Meta
//   4 | Meta

// Preemption table locationToLinear: map (x,y) to linear index
// Meta: (0,1)->0, (0,2)->1, (0,3)->2
function UInt#(32) locationToLinear(XLoc x, YLoc y);
    UInt#(32) x_val = extend(unpack(pack(x)));
    UInt#(32) y_val = extend(unpack(pack(y)));
    if (x_val == 0) begin
        // Meta units: y=1->0, y=2->1, y=3->2
        return y_val - 1;
    end else begin
        return 0;  // Should not happen in 1x4 grid
    end
endfunction

function UInt#(TLog#(NUM_ENTRIES)) idToStorageLocation(GlobalPortID x);
    // Account for compute_type to avoid collisions between different compute types
    // Use offsets based on MAX_STREAM_IDS_PER_TYPE
    UInt#(32) max_per_type = fromInteger(valueOf(MAX_STREAM_IDS_PER_TYPE));
    UInt#(32) base_offset = case (x.sid.compute_type) matches
        ComputeType_MU: return 0;
        default: return 0;
    endcase;
    return truncate(base_offset + extend(x.sid.id));
endfunction

function GlobalPortID storageLocationToId(UInt#(TLog#(NUM_ENTRIES)) x);
    // Reverse mapping - determine compute_type from storage location
    UInt#(32) loc = extend(x);
    UInt#(32) max_per_type = fromInteger(valueOf(MAX_STREAM_IDS_PER_TYPE));
    ComputeType ct = ComputeType_MU;
    UInt#(32) base_offset = 0;
    return GlobalPortID {sid: StreamID {id: truncate(loc - base_offset), compute_type: ct}, pid: 0};
endfunction

(* synthesize *)
module mkSimpleMetaPreemptionTable(MultiPortPreemptionTable_IFC#(NUM_ENTRIES, NUM_DEPTH, NUM_RESOURCES, NUM_PORTS));
    let p <- mkMultiPortPreemptionTable(idToStorageLocation, storageLocationToId, locationToLinear);
    return p;
endmodule

module mkSimpleMetaSystemTest (Empty);

    // Create multiple interconnects (one per port)
    Vector#(NUM_PORTS, InterconnectIfc#(1, 4)) interconnect = newVector;
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        interconnect[i] <- mkInterconnect_1x4_5(fromInteger(i));
    end
    
    // Instantiate meta units
    function mkMetaUnit(Integer i) = actionvalue
        let x <- mkReconfigurableMETA_CHAIN_3(Location { x: 0, y: fromInteger(i + 1) });
        return x;
    endactionvalue;
    Vector#(3, ReconfigurableMETA_CHAIN_3) meta_units <- genWithM(mkMetaUnit);
    
    // Multi-port preemption table
    MultiPortPreemptionTable_IFC#(NUM_ENTRIES, NUM_DEPTH, NUM_RESOURCES, NUM_PORTS) preemption_table <- mkSimpleMetaPreemptionTable;

    // Unblock token input (combined from all meta units and all ports)
    // Total: 3 Meta × NUM_PORTS
    // Note: Units send StreamID, so we use StreamID in the arbiter
    Vector#(TMul#(NUM_RESOURCES, NUM_PORTS), FIFOF#(StreamID)) unblock_tokens <- replicateM(mkPipelineFIFOF);
    FIFONto1_IFC#(TMul#(NUM_RESOURCES, NUM_PORTS), StreamID) unblock_token_in_n <- mkFIFONto1;
    
    // Connect unblock_tokens FIFOs to the arbiter
    for (Integer i = 0; i < valueOf(TMul#(NUM_RESOURCES, NUM_PORTS)); i = i + 1) begin
        mkConnection(unblock_token_in_n.inputs[i], unblock_tokens[i]);
    end
    
    // Convert StreamID to GlobalPortID for scheduler (pid=0 since we don't care about port ID for unblock tokens)
    FIFOF#(GlobalPortID) unblock_token_global <- mkPipelineFIFOF;
    rule convert_streamid_to_globalportid;
        let sid = unblock_token_in_n.out.first;
        unblock_token_in_n.out.deq;
        unblock_token_global.enq(GlobalPortID {sid: sid, pid: 0});
    endrule
    
    // Activity registers for meta units
    Vector#(3, Reg#(NodeState)) activity_meta <- replicateM(mkConfigRegU);
    
    // Request FIFOs for meta units - per unit per port
    Vector#(TMul#(3, NUM_PORTS), FIFOF#(RequestChannel)) request_meta <- replicateM(mkPipelineFIFOF());
    
    // FIFONto1 arbiter for meta units
    FIFONto1_IFC#(TMul#(3, NUM_PORTS), RequestChannel) request_meta_n <- mkFIFONto1;

    for (Integer i = 0; i < 3 * fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
        mkConnection(request_meta[i], request_meta_n.inputs[i]);
    end

    // Combined request to preemption table
    FIFOF#(Tuple3#(XLoc, YLoc, GlobalPortID)) request_to_preemption_table <- mkPipelineFIFOF();
    Vector#(NUM_PORTS, FIFOF#(Tuple3#(XLoc, YLoc, GlobalPortID))) request_to_preemption_table_ports <- replicateM(mkPipelineFIFOF());
    
    Reg#(Maybe#(GlobalPortID)) request_broadcast_to_nodes <- mkReg(tagged Invalid);
    
    Vector#(NUM_PORTS, FIFOF#(ResponseChannel)) lookup_response <- replicateM(mkBypassFIFOF());
    Vector#(NUM_PORTS, Reg#(Maybe#(RequestID))) invalidate_target <- replicateM(mkDReg(tagged Invalid));

    // Helper function to get reconfigure_me for meta units
    function get_reconfigure_meta(ReconfigurableMETA_CHAIN_3 x);
        ReconfigurableMETA_CHAIN_3 y = x;
        return y.reconfigure_me;
    endfunction

    // Meta scheduler: 3 units, column 0, y_offset=1 (units start at y=1)
    Scheduler#(3, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMETA_CHAIN_3_Config) scheduler_meta <- mkScheduler(
        unblock_token_global,
        activity_meta,
        map(get_reconfigure_meta, meta_units),
        request_meta_n.out,
        request_to_preemption_table,
        request_broadcast_to_nodes,
        invalidate_target,
        0,  // unit_base_offset (column 0)
        1,  // num_resource_types (1 type: Meta)
        1,  // num_x_resources_total (1 column)
        1,  // num_x_for_this_type (1 column)
        1,  // unit_y_offset (Meta units start at y=1, not y=0)
        ComputeType_MU
    );

    // Create routing translators for meta units per port
    Vector#(3, Vector#(NUM_PORTS, OutputHandshake_IFC)) routing_meta = newVector;

    // Helper functions to get x,y coordinates for meta units
    function XLoc getX_Meta(Integer i) = 0;
    function YLoc getY_Meta(Integer i) = fromInteger(i + 1);  // Actual y position (1, 2, 3)

    // Create routing translators for Meta units
    for (Integer i = 0; i < 3; i = i + 1) begin
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            let translator <- mkOutputHandshake(Location {x: 0, y: fromInteger(i + 1)});
            routing_meta[i][j] = translator;
        end
    end

    // Wire Meta units at (0,1), (0,2), (0,3) - all NUM_PORTS
    for (Integer i = 0; i < 3; i = i + 1) begin 
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            XLoc x = getX_Meta(i);
            YLoc y = getY_Meta(i);
            
            // Connect sends
            mkConnection(meta_units[i].sends[j], routing_meta[i][j].rcv);
            mkConnection(routing_meta[i][j].snd, interconnect[j].put[y][x]);
            
            // Connect receives
            mkConnection(interconnect[j].get[y][x], meta_units[i].recvs[j]);
        end
    end

    // Preemption Table connects to Interconnect at (0, 0) - all NUM_PORTS
    for (Integer i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
        mkConnection(preemption_table.from_preempt[i], interconnect[i].put[0][0]);
        mkConnection(interconnect[i].get[0][0], preemption_table.into_preempt[i]);
        mkConnection(preemption_table.preempt_request[i], request_to_preemption_table_ports[i]);
    end

    // Connect unblock_token_out from each meta unit to unblock_tokens FIFOs
    // Meta units: 3 units x NUM_PORTS = indices 0 to (3*NUM_PORTS-1)
    for (Integer i = 0; i < 3; i = i + 1) begin
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            mkConnection(meta_units[i].unblock_token_out[j], toPut(unblock_tokens[i * fromInteger(valueOf(NUM_PORTS)) + j]));
        end
    end

    // Fanout request_to_preemption_table to all ports
    rule request_to_preemption_table_fanout;
        let request = request_to_preemption_table.first();
        request_to_preemption_table.deq();
        for (Integer i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
            request_to_preemption_table_ports[i].enq(request);
        end
    endrule

    InstructionDecoder#(AnyGroupConfig, NUM_INSTRUCTIONS) i_reader <- mkInstructionDecoder_AnyGroupConfig_NUM_INSTRUCTIONS;

    let fsm <- mkAutoFSM(
        seq
            while (i_reader.hasMore()) action 
                let instr <- i_reader.readInstruction();
                case (instr) matches
                    tagged Tag_META_CHAIN_3 .cfg: begin
                        scheduler_meta.write_config(cfg, cfg.ready);
                    end
                endcase
                $display("Programmed instruction: ", fshow(instr));
            endaction
            while (!preemption_table.is_initialized()) noAction;
            scheduler_meta.start();
            $display("Started execution.");
            while (True) noAction;
        endseq 
    );

    /////////// LOOKUP REQUEST RULES ///////////
    rule pass_lookup_request_to_meta_units;
        for (Integer i = 0; i < 3; i = i + 1) begin 
            for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin 
                if (routing_meta[i][j].has_next_request_to_scheduler()) begin 
                    let x <- routing_meta[i][j].get_next_request_to_scheduler();
                    request_meta[i * fromInteger(valueOf(NUM_PORTS)) + j].enq(x);
                end 
            end
        end
    endrule

    /////////// LOOKUP RESPONSE RULES ///////////
    // Get lookup response from meta units and enqueue it in the lookup response FIFOs
    for (Integer i = 0; i < 3; i = i + 1) begin 
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            rule pass_lookup_response_meta;
                let configuration <- meta_units[i].get_port_responses[j].get_port_response();
                lookup_response[j].enq(configuration);
            endrule 
        end
    end

    // Pass lookup response to routing translators
    for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin 
        rule pass_lookup_response_to_routing_translators if (lookup_response[j].notEmpty);
            Maybe#(ResponseChannel) response = tagged Invalid;

            if (invalidate_target[j] matches tagged Valid .target) begin 
                response = tagged Valid tagged Tag_Invalidate target;
            end else if (lookup_response[j].notEmpty) begin 
                response = tagged Valid lookup_response[j].first;
                lookup_response[j].deq;
            end 
            if (response matches tagged Valid .r) begin 
                for (Integer i = 0; i < 3; i = i + 1) begin 
                    routing_meta[i][j].put_response(r);
                end
            end 
        endrule 
    end

    /////////// ACTIVITY UPDATE RULES ///////////
    // Activity update rules
    (* no_implicit_conditions *)
    rule save_activity_meta;
        for (Integer i = 0; i < 3; i = i + 1) begin 
            activity_meta[i] <= meta_units[i].get_activity();
        end
    endrule 
endmodule



