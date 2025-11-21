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
import Reconfigurable_COMPUTE_DIRECT::*;
import Reconfigurable_MATMUL_0PRE_0POST::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import Reconfigurable_IO_3META::*;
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
import FixedSynthWrappers::*;
import CommitToFIFO::*;
import CPMUGrid::*;
import PMU::*;

typedef 80 NUM_ENTRIES;  // Preemption table entries (should be >= 5 * MAX_STREAM_IDS_PER_TYPE)
typedef 15 NUM_DEPTH;
typedef 19 NUM_RESOURCES;  // 3 IO + 4 Compute + 4 Meta + 4 Matmul + 4 PMU
typedef 80 NUM_INSTRUCTIONS;  // Number of instructions that can be stored
typedef 20 MAX_STREAM_IDS_PER_TYPE;  // Maximum stream IDs per compute type (IO, CU, MU, MMU, PMU)


(* synthesize *)
module mkInstructionDecoder_AnyGroupConfig_NUM_INSTRUCTIONS(InstructionDecoder#(AnyGroupConfig, NUM_INSTRUCTIONS));
    let d <- mkInstructionDecoder;
    return d;
endmodule


// Layout: 5 columns x 4 rows
// Column 0: p-table at (0,0), IO at (0,1), (0,2), (0,3)
// Column 1: ComputeDirect at (1,0), (1,1), (1,2), (1,3)
// Column 2: Meta at (2,0), (2,1), (2,2), (2,3)
// Column 3: Matmul at (3,0), (3,1), (3,2), (3,3)
// Column 4: PMU at (4,0), (4,1), (4,2), (4,3)
//
// Visual layout:
//
//         1           2              3         4        5
//       ----------------------------------------------------
//   1 | p-table   | ComputeDirect | Meta    | Matmul | PMU
//   2 | IO        | ComputeDirect | Meta    | Matmul | PMU
//   3 | IO        | ComputeDirect | Meta    | Matmul | PMU
//   4 | IO        | ComputeDirect | Meta    | Matmul | PMU

// Preemption table locationToLinear: map (x,y) to linear index across all types
// IO: (0,1)->0, (0,2)->1, (0,3)->2
// ComputeDirect: (1,0)->3, (1,1)->4, (1,2)->5, (1,3)->6
// Meta: (2,0)->7, (2,1)->8, (2,2)->9, (2,3)->10
// Matmul: (3,0)->11, (3,1)->12, (3,2)->13, (3,3)->14
// PMU: (4,0)->15, (4,1)->16, (4,2)->17, (4,3)->18
function UInt#(32) locationToLinear(XLoc x, YLoc y);
    UInt#(32) x_val = extend(unpack(pack(x)));
    UInt#(32) y_val = extend(unpack(pack(y)));
    if (x_val == 0) begin
        // IO units: y=1->0, y=2->1, y=3->2
        return y_val - 1;
    end else if (x_val == 1) begin
        // ComputeDirect: y=0->3, y=1->4, y=2->5, y=3->6
        return 3 + y_val;
    end else if (x_val == 2) begin
        // Meta: y=0->7, y=1->8, y=2->9, y=3->10
        return 7 + y_val;
    end else if (x_val == 3) begin
        // Matmul: y=0->11, y=1->12, y=2->13, y=3->14
        return 11 + y_val;
    end else begin // x_val == 4
        // PMU: y=0->15, y=1->16, y=2->17, y=3->18
        return 15 + y_val;
    end
endfunction

function UInt#(TLog#(NUM_ENTRIES)) idToStorageLocation(GlobalPortID x);
    // Account for compute_type to avoid collisions between different compute types
    // Use offsets based on MAX_STREAM_IDS_PER_TYPE
    UInt#(32) max_per_type = fromInteger(valueOf(MAX_STREAM_IDS_PER_TYPE));
    UInt#(32) base_offset = case (x.sid.compute_type) matches
        ComputeType_IO: return 0;
        ComputeType_CU: return max_per_type;
        ComputeType_MU: return 2 * max_per_type;
        ComputeType_MMU: return 3 * max_per_type;
        ComputeType_PMU: return 4 * max_per_type;
        default: return 0;
    endcase;
    return truncate(base_offset + extend(x.sid.id));
endfunction

function GlobalPortID storageLocationToId(UInt#(TLog#(NUM_ENTRIES)) x);
    // Reverse mapping - determine compute_type from storage location
    UInt#(32) loc = extend(x);
    UInt#(32) max_per_type = fromInteger(valueOf(MAX_STREAM_IDS_PER_TYPE));
    ComputeType ct = (loc < max_per_type) ? ComputeType_IO :
                     (loc < 2 * max_per_type) ? ComputeType_CU :
                     (loc < 3 * max_per_type) ? ComputeType_MU :
                     (loc < 4 * max_per_type) ? ComputeType_MMU : ComputeType_PMU;
    UInt#(32) base_offset = (loc < max_per_type) ? 0 :
                            (loc < 2 * max_per_type) ? max_per_type :
                            (loc < 3 * max_per_type) ? 2 * max_per_type :
                            (loc < 4 * max_per_type) ? 3 * max_per_type : 4 * max_per_type;
    return GlobalPortID {sid: StreamID {id: truncate(loc - base_offset), compute_type: ct}, pid: 0};
endfunction

(* synthesize *)
module mkHeteroPreemptionTable(MultiPortPreemptionTable_IFC#(NUM_ENTRIES, NUM_DEPTH, NUM_RESOURCES, NUM_PORTS));
    let p <- mkMultiPortPreemptionTable(idToStorageLocation, storageLocationToId, locationToLinear);
    return p;
endmodule

module mkModernHeteroSystemTest (Empty);

    // Create multiple interconnects (one per port)
    Vector#(NUM_PORTS, InterconnectIfc#(5, 4)) interconnect <- replicateM(mkInterconnect_5x4_5);
    
    // Instantiate compute units
    Vector#(3, ReconfigurableIO_3META) io_units <- replicateM(mkReconfigurableIO_3META);
    Vector#(4, ReconfigurableCOMPUTE_DIRECT) compute_units <- replicateM(mkReconfigurableCOMPUTE_DIRECT);
    Vector#(4, ReconfigurableMETA_CHAIN_3) meta_units <- replicateM(mkReconfigurableMETA_CHAIN_3);
    Vector#(4, ReconfigurableMATMUL_0PRE_0POST) matmul_units <- replicateM(mkReconfigurableMATMUL_0PRE_0POST);
    // PMU grid: Vector#(Y, Vector#(X, PMU_IFC)) where Y=rows, X=columns
    // Layout: 4 PMUs in 1 column (system positions (4,0), (4,1), (4,2), (4,3))
    // Grid indexing: pmus[y][x] where y=0..3 (rows), x=0 (single column)
    Vector#(4, Vector#(1, PMU_IFC)) pmus <- mkCPMUGrid;
    // PMU units need x,y coordinates - create them individually
    // Note: System coordinates are (4, i) but C grid is 4x4 (0..3), so map x=4 -> x=0
    Vector#(4, ReconfigurablePMU_3META_COMPUTE) pmu_units = newVector;
    for (Integer i = 0; i < 4; i = i + 1) begin
        pmu_units[i] <- mkReconfigurablePMU_3META_COMPUTE(fromInteger(0), fromInteger(i));
    end
    
    // Multi-port preemption table
    MultiPortPreemptionTable_IFC#(NUM_ENTRIES, NUM_DEPTH, NUM_RESOURCES, NUM_PORTS) preemption_table <- mkHeteroPreemptionTable;

    // Unblock token input (combined from all types and all ports)
    // Total: (3 IO + 4 Compute + 4 Meta + 4 Matmul + 4 PMU) × NUM_PORTS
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
    
    // Activity registers for each type
    Vector#(3, Reg#(NodeState)) activity_io <- replicateM(mkConfigRegU);
    Vector#(4, Reg#(NodeState)) activity_compute <- replicateM(mkConfigRegU);
    Vector#(4, Reg#(NodeState)) activity_meta <- replicateM(mkConfigRegU);
    Vector#(4, Reg#(NodeState)) activity_matmul <- replicateM(mkConfigRegU);
    Vector#(4, Reg#(NodeState)) activity_pmu <- replicateM(mkConfigRegU);
    
    // Request FIFOs for each type - per unit per port
    Vector#(TMul#(3, NUM_PORTS), FIFOF#(GlobalPortID)) request_io <- replicateM(mkPipelineFIFOF());
    Vector#(TMul#(4, NUM_PORTS), FIFOF#(GlobalPortID)) request_compute <- replicateM(mkPipelineFIFOF());
    Vector#(TMul#(4, NUM_PORTS), FIFOF#(GlobalPortID)) request_meta <- replicateM(mkPipelineFIFOF());
    Vector#(TMul#(4, NUM_PORTS), FIFOF#(GlobalPortID)) request_matmul <- replicateM(mkPipelineFIFOF());
    Vector#(TMul#(4, NUM_PORTS), FIFOF#(GlobalPortID)) request_pmu <- replicateM(mkPipelineFIFOF());
    
    // FIFONto1 arbiters for each type
    FIFONto1_IFC#(TMul#(3, NUM_PORTS), GlobalPortID) request_io_n <- mkFIFONto1;
    FIFONto1_IFC#(TMul#(4, NUM_PORTS), GlobalPortID) request_compute_n <- mkFIFONto1;
    FIFONto1_IFC#(TMul#(4, NUM_PORTS), GlobalPortID) request_meta_n <- mkFIFONto1;
    FIFONto1_IFC#(TMul#(4, NUM_PORTS), GlobalPortID) request_matmul_n <- mkFIFONto1;
    FIFONto1_IFC#(TMul#(4, NUM_PORTS), GlobalPortID) request_pmu_n <- mkFIFONto1;
    FIFONto1_IFC#(TMul#(5, NUM_PORTS), GlobalPortID) all_request_n <- mkFIFONto1;

    for (Integer i = 0; i < 3 * fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
        mkConnection(request_io[i], request_io_n.inputs[i]);
    end
    for (Integer i = 0; i < 4 * fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
        mkConnection(request_compute[i], request_compute_n.inputs[i]);
        mkConnection(request_meta[i], request_meta_n.inputs[i]);
        mkConnection(request_matmul[i], request_matmul_n.inputs[i]);
        mkConnection(request_pmu[i], request_pmu_n.inputs[i]);
    end
    mkConnection(all_request_n.inputs[0], request_io_n.out);
    mkConnection(all_request_n.inputs[1], request_compute_n.out);
    mkConnection(all_request_n.inputs[2], request_meta_n.out);
    mkConnection(all_request_n.inputs[3], request_matmul_n.out);
    mkConnection(all_request_n.inputs[4], request_pmu_n.out);

    // Combined request to preemption table
    // Note: IO scheduler sends (0,0), (0,1), (0,2) but actual positions are (0,1), (0,2), (0,3)
    // We need to adjust IO requests before sending to preemption table
    FIFOF#(Tuple3#(XLoc, YLoc, GlobalPortID)) request_to_preemption_table <- mkPipelineFIFOF();
    Vector#(NUM_PORTS, FIFOF#(Tuple3#(XLoc, YLoc, GlobalPortID))) request_to_preemption_table_ports <- replicateM(mkPipelineFIFOF());
    
    Reg#(Maybe#(GlobalPortID)) request_broadcast_to_nodes <- mkReg(tagged Invalid);
    
    Reg#(Maybe#(Entry)) lookup_response <- mkDReg(tagged Invalid);
    Reg#(Maybe#(StreamID)) invalidate_target <- mkDReg(tagged Invalid);

    // Helper function to get reconfigure_me for each type
    function get_reconfigure_io(ReconfigurableIO_3META x);
        ReconfigurableIO_3META y = x;
        return y.reconfigure_me;
    endfunction
    function get_reconfigure_compute(ReconfigurableCOMPUTE_DIRECT x);
        ReconfigurableCOMPUTE_DIRECT y = x;
        return y.reconfigure_me;
    endfunction
    function get_reconfigure_meta(ReconfigurableMETA_CHAIN_3 x);
        ReconfigurableMETA_CHAIN_3 y = x;
        return y.reconfigure_me;
    endfunction
    function get_reconfigure_matmul(ReconfigurableMATMUL_0PRE_0POST x);
        ReconfigurableMATMUL_0PRE_0POST y = x;
        return y.reconfigure_me;
    endfunction
    function get_reconfigure_pmu(ReconfigurablePMU_3META_COMPUTE x);
        ReconfigurablePMU_3META_COMPUTE y = x;
        return y.reconfigure_me;
    endfunction

    // Create schedulers for each compute type
    // IO scheduler: 3 units, column 0, x_offset=0, but skip (0,0) which is p-table
    Scheduler#(3, MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config) scheduler_io <- mkScheduler(
        unblock_token_global,
        activity_io,
        map(get_reconfigure_io, io_units),
        all_request_n.out,
        request_to_preemption_table,
        request_broadcast_to_nodes,
        invalidate_target,
        0,  // unit_base_offset (column 0)
        5,  // num_resource_types (5 types: IO, Compute, Meta, Matmul, PMU)
        5,  // num_x_resources_total (5 columns)
        1,  // num_x_for_this_type (1 column for IO, but units are at y=1,2,3)
        1,  // unit_y_offset (IO units start at y=1, not y=0)
        ComputeType_IO
    );

    // ComputeDirect scheduler: 4 units, column 1
    Scheduler#(4, MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMPUTE_DIRECT_Config) scheduler_compute <- mkScheduler(
        unblock_token_global,
        activity_compute,
        map(get_reconfigure_compute, compute_units),
        all_request_n.out,
        request_to_preemption_table,
        request_broadcast_to_nodes,
        invalidate_target,
        1,  // unit_base_offset (column 1)
        5,  // num_resource_types
        5,  // num_x_resources_total
        1,  // num_x_for_this_type (1 column)
        0,  // unit_y_offset (Compute units start at y=0)
        ComputeType_CU
    );

    // Meta scheduler: 4 units, column 2
    Scheduler#(4, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMETA_CHAIN_3_Config) scheduler_meta <- mkScheduler(
        unblock_token_global,
        activity_meta,
        map(get_reconfigure_meta, meta_units),
        all_request_n.out,
        request_to_preemption_table,
        request_broadcast_to_nodes,
        invalidate_target,
        2,  // unit_base_offset (column 2)
        5,  // num_resource_types
        5,  // num_x_resources_total
        1,  // num_x_for_this_type (1 column)
        0,  // unit_y_offset (Meta units start at y=0)
        ComputeType_MU
    );

    // Matmul scheduler: 4 units, column 3
    Scheduler#(4, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMATMUL_0PRE_0POST_Config) scheduler_matmul <- mkScheduler(
        unblock_token_global,
        activity_matmul,
        map(get_reconfigure_matmul, matmul_units),
        all_request_n.out,
        request_to_preemption_table,
        request_broadcast_to_nodes,
        invalidate_target,
        3,  // unit_base_offset (column 3)
        5,  // num_resource_types
        5,  // num_x_resources_total
        1,  // num_x_for_this_type (1 column)
        0,  // unit_y_offset (Matmul units start at y=0)
        ComputeType_MMU
    );

    // PMU scheduler: 4 units, column 4
    Scheduler#(4, MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config) scheduler_pmu <- mkScheduler(
        unblock_token_global,
        activity_pmu,
        map(get_reconfigure_pmu, pmu_units),
        all_request_n.out,
        request_to_preemption_table,
        request_broadcast_to_nodes,
        invalidate_target,
        4,  // unit_base_offset (column 4)
        5,  // num_resource_types
        5,  // num_x_resources_total
        1,  // num_x_for_this_type (1 column)
        0,  // unit_y_offset (PMU units start at y=0)
        ComputeType_PMU
    );

    // Create routing translators for all units per port
    Vector#(3, Vector#(NUM_PORTS, RoutingTranslator)) routing_io = newVector;
    Vector#(4, Vector#(NUM_PORTS, RoutingTranslator)) routing_compute = newVector;
    Vector#(4, Vector#(NUM_PORTS, RoutingTranslator)) routing_meta = newVector;
    Vector#(4, Vector#(NUM_PORTS, RoutingTranslator)) routing_matmul = newVector;
    Vector#(4, Vector#(NUM_PORTS, RoutingTranslator)) routing_pmu = newVector;

    // Helper functions to get x,y coordinates for each unit type
    function XLoc getX_IO(Integer i) = 0;
    function YLoc getY_IO(Integer i) = fromInteger(i + 1);  // Actual y position (1, 2, 3)
    
    function XLoc getX_Compute(Integer i) = 1;
    function YLoc getY_Compute(Integer i) = fromInteger(i);
    
    function XLoc getX_Meta(Integer i) = 2;
    function YLoc getY_Meta(Integer i) = fromInteger(i);
    
    function XLoc getX_Matmul(Integer i) = 3;
    function YLoc getY_Matmul(Integer i) = fromInteger(i);
    
    function XLoc getX_PMU(Integer i) = 4;
    function YLoc getY_PMU(Integer i) = fromInteger(i);

    // Create routing translators for IO units
    for (Integer i = 0; i < 3; i = i + 1) begin
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            let translator <- mkRoutingTranslator(
                request_io[i * fromInteger(valueOf(NUM_PORTS)) + j], 
                lookup_response, 
                invalidate_target
            );
            routing_io[i][j] = translator;
        end
    end

    // Create routing translators for Compute units
    for (Integer i = 0; i < 4; i = i + 1) begin
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            let translator <- mkRoutingTranslator(
                request_compute[i * fromInteger(valueOf(NUM_PORTS)) + j], 
                lookup_response, 
                invalidate_target
            );
            routing_compute[i][j] = translator;
        end
    end

    // Create routing translators for Meta units
    for (Integer i = 0; i < 4; i = i + 1) begin
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            let translator <- mkRoutingTranslator(
                request_meta[i * fromInteger(valueOf(NUM_PORTS)) + j], 
                lookup_response, 
                invalidate_target
            );
            routing_meta[i][j] = translator;
        end
    end

    // Create routing translators for Matmul units
    for (Integer i = 0; i < 4; i = i + 1) begin
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            let translator <- mkRoutingTranslator(
                request_matmul[i * fromInteger(valueOf(NUM_PORTS)) + j], 
                lookup_response, 
                invalidate_target
            );
            routing_matmul[i][j] = translator;
        end
    end

    // Create routing translators for PMU units
    for (Integer i = 0; i < 4; i = i + 1) begin
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            let translator <- mkRoutingTranslator(
                request_pmu[i * fromInteger(valueOf(NUM_PORTS)) + j], 
                lookup_response, 
                invalidate_target
            );
            routing_pmu[i][j] = translator;
        end
    end

    // Wire IO units at (0,1), (0,2), (0,3) - all NUM_PORTS
    for (Integer i = 0; i < 3; i = i + 1) begin 
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            XLoc x = getX_IO(i);
            YLoc y = getY_IO(i);
            
            // Connect sends
            mkConnection(io_units[i].sends[j], routing_io[i][j].recv);
            mkConnection(routing_io[i][j].get, interconnect[j].put[y][x]);
            
            // Connect receives
            mkConnection(interconnect[j].get[y][x], io_units[i].recvs[j]);
        end
    end

    // Wire ComputeDirect units at (1,0), (1,1), (1,2), (1,3) - all NUM_PORTS
    for (Integer i = 0; i < 4; i = i + 1) begin 
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            XLoc x = getX_Compute(i);
            YLoc y = getY_Compute(i);
            
            // Connect sends
            mkConnection(compute_units[i].sends[j], routing_compute[i][j].put);
            mkConnection(routing_compute[i][j].get, interconnect[j].put[y][x]);
            
            // Connect receives
            mkConnection(interconnect[j].get[y][x], compute_units[i].recvs[j]);
        end
    end

    // Wire Meta units at (2,0), (2,1), (2,2), (2,3) - all NUM_PORTS
    for (Integer i = 0; i < 4; i = i + 1) begin 
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            XLoc x = getX_Meta(i);
            YLoc y = getY_Meta(i);
            
            // Connect sends
            mkConnection(meta_units[i].sends[j], routing_meta[i][j].put);
            mkConnection(routing_meta[i][j].get, interconnect[j].put[y][x]);
            
            // Connect receives
            mkConnection(interconnect[j].get[y][x], meta_units[i].recvs[j]);
        end
    end

    // Wire Matmul units at (3,0), (3,1), (3,2), (3,3) - all NUM_PORTS
    for (Integer i = 0; i < 4; i = i + 1) begin 
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            XLoc x = getX_Matmul(i);
            YLoc y = getY_Matmul(i);
            
            // Connect sends
            mkConnection(matmul_units[i].sends[j], routing_matmul[i][j].put);
            mkConnection(routing_matmul[i][j].get, interconnect[j].put[y][x]);
            
            // Connect receives
            mkConnection(interconnect[j].get[y][x], matmul_units[i].recvs[j]);
        end
    end

    // Wire PMU units at (4,0), (4,1), (4,2), (4,3) - all NUM_PORTS
    for (Integer i = 0; i < 4; i = i + 1) begin 
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            XLoc x = getX_PMU(i);
            YLoc y = getY_PMU(i);
            
            // Connect sends
            mkConnection(pmu_units[i].sends[j], routing_pmu[i][j].put);
            mkConnection(routing_pmu[i][j].get, interconnect[j].put[y][x]);
            
            // Connect receives
            mkConnection(interconnect[j].get[y][x], pmu_units[i].recvs[j]);
        end
    end

    // Preemption Table connects to Interconnect at (0, 0) - all NUM_PORTS
    for (Integer i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
        mkConnection(preemption_table.from_preempt[i], interconnect[i].put[0][0]);
        mkConnection(interconnect[i].get[0][0], preemption_table.into_preempt[i]);
        mkConnection(preemption_table.preempt_request[i], request_to_preemption_table_ports[i]);
    end

    // Connect unblock_token_out from each unit to unblock_tokens FIFOs using bridges
    // Each unit has NUM_PORTS outputs, so we need to connect each port individually
    
    // IO units: 3 units x NUM_PORTS = indices 0 to (3*NUM_PORTS-1)
    for (Integer i = 0; i < 3; i = i + 1) begin
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            RecvCommitToFIFOF#(StreamID) unblk_bridge <- mkRecvCommitToFIFOF;
            mkConnection(io_units[i].unblock_token_out[j], unblk_bridge.recv);
            mkConnection(toGet(unblk_bridge.fifof), toPut(unblock_tokens[i * fromInteger(valueOf(NUM_PORTS)) + j]));
        end
    end
    
    // Compute units: 4 units x NUM_PORTS, starting at index 3*NUM_PORTS
    for (Integer i = 0; i < 4; i = i + 1) begin
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            RecvCommitToFIFOF#(StreamID) unblk_bridge <- mkRecvCommitToFIFOF;
            mkConnection(compute_units[i].unblock_token_out[j], unblk_bridge.recv);
            mkConnection(toGet(unblk_bridge.fifof), toPut(unblock_tokens[3 * fromInteger(valueOf(NUM_PORTS)) + i * fromInteger(valueOf(NUM_PORTS)) + j]));
        end
    end
    
    // Meta units: 4 units x NUM_PORTS, starting at index 7*NUM_PORTS
    for (Integer i = 0; i < 4; i = i + 1) begin
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            RecvCommitToFIFOF#(StreamID) unblk_bridge <- mkRecvCommitToFIFOF;
            mkConnection(meta_units[i].unblock_token_out[j], unblk_bridge.recv);
            mkConnection(toGet(unblk_bridge.fifof), toPut(unblock_tokens[7 * fromInteger(valueOf(NUM_PORTS)) + i * fromInteger(valueOf(NUM_PORTS)) + j]));
        end
    end
    
    // Matmul units: 4 units x NUM_PORTS, starting at index 11*NUM_PORTS
    for (Integer i = 0; i < 4; i = i + 1) begin
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            RecvCommitToFIFOF#(StreamID) unblk_bridge <- mkRecvCommitToFIFOF;
            mkConnection(matmul_units[i].unblock_token_out[j], unblk_bridge.recv);
            mkConnection(toGet(unblk_bridge.fifof), toPut(unblock_tokens[11 * fromInteger(valueOf(NUM_PORTS)) + i * fromInteger(valueOf(NUM_PORTS)) + j]));
        end
    end
    
    // PMU units: 4 units x NUM_PORTS, starting at index 15*NUM_PORTS
    for (Integer i = 0; i < 4; i = i + 1) begin
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            RecvCommitToFIFOF#(StreamID) unblk_bridge <- mkRecvCommitToFIFOF;
            mkConnection(pmu_units[i].unblock_token_out[j], unblk_bridge.recv);
            mkConnection(toGet(unblk_bridge.fifof), toPut(unblock_tokens[15 * fromInteger(valueOf(NUM_PORTS)) + i * fromInteger(valueOf(NUM_PORTS)) + j]));
        end
    end

    // Fanout request_to_preemption_table to all ports
    // Note: Scheduler now sends correct coordinates (including y_offset), so no adjustment needed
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
                    tagged Tag_IO_3META .cfg: begin
                        scheduler_io.write_config(cfg, cfg.ready);
                    end
                    tagged Tag_COMPUTE_DIRECT .cfg: begin
                        scheduler_compute.write_config(cfg, cfg.ready);
                    end
                    tagged Tag_META_CHAIN_3 .cfg: begin
                        scheduler_meta.write_config(cfg, cfg.ready);
                    end
                    tagged Tag_MATMUL_0PRE_0POST .cfg: begin
                        scheduler_matmul.write_config(cfg, cfg.ready);
                    end
                    tagged Tag_PMU_3META_COMPUTE .cfg: begin
                        scheduler_pmu.write_config(cfg, cfg.ready);
                    end
                endcase
                $display("Programmed instruction: ", fshow(instr));
            endaction
            while (!preemption_table.is_initialized()) noAction;
            scheduler_io.start();
            scheduler_compute.start();
            scheduler_meta.start();
            scheduler_matmul.start();
            scheduler_pmu.start();
            $display("Started execution.");
            while (True) noAction;
        endseq 
    );

    // Lookup response rules for each type - per unit per port
    for (Integer i = 0; i < 3; i = i + 1) begin 
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            let x = getX_IO(i);
            let y = getY_IO(i);
            rule pass_lookup_response_io;
                let configuration <- io_units[i].get_configurations[j].get_configuration();
                $display("Put lookup response for IO unit ", i, " port ", j, ": ", fshow(configuration));
                lookup_response <= tagged Valid Entry {id: configuration, x: x, y: y};
            endrule 
        end
    end

    for (Integer i = 0; i < 4; i = i + 1) begin 
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            let x = getX_Compute(i);
            let y = getY_Compute(i);
            rule pass_lookup_response_compute;
                let configuration <- compute_units[i].get_configurations[j].get_configuration();
                $display("Put lookup response for Compute unit ", i, " port ", j, ": ", fshow(configuration));
                lookup_response <= tagged Valid Entry {id: configuration, x: x, y: y};
            endrule 
        end
    end

    for (Integer i = 0; i < 4; i = i + 1) begin 
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            let x = getX_Meta(i);
            let y = getY_Meta(i);
            rule pass_lookup_response_meta;
                let configuration <- meta_units[i].get_configurations[j].get_configuration();
                $display("Put lookup response for Meta unit ", i, " port ", j, ": ", fshow(configuration));
                lookup_response <= tagged Valid Entry {id: configuration, x: x, y: y};
            endrule 
        end
    end

    for (Integer i = 0; i < 4; i = i + 1) begin 
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            let x = getX_Matmul(i);
            let y = getY_Matmul(i);
            rule pass_lookup_response_matmul;
                let configuration <- matmul_units[i].get_configurations[j].get_configuration();
                $display("Put lookup response for Matmul unit ", i, " port ", j, ": ", fshow(configuration));
                lookup_response <= tagged Valid Entry {id: configuration, x: x, y: y};
            endrule 
        end
    end

    for (Integer i = 0; i < 4; i = i + 1) begin 
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            let x = getX_PMU(i);
            let y = getY_PMU(i);
            rule pass_lookup_response_pmu;
                let configuration <- pmu_units[i].get_configurations[j].get_configuration();
                $display("Put lookup response for PMU unit ", i, " port ", j, ": ", fshow(configuration));
                lookup_response <= tagged Valid Entry {id: configuration, x: x, y: y};
            endrule 
        end
    end

    // Activity update rules
    rule save_activity_io;
        for (Integer i = 0; i < 3; i = i + 1) begin 
            activity_io[i] <= io_units[i].get_activity();
        end
    endrule 

    rule save_activity_compute;
        for (Integer i = 0; i < 4; i = i + 1) begin 
            activity_compute[i] <= compute_units[i].get_activity();
        end
    endrule 

    rule save_activity_meta;
        for (Integer i = 0; i < 4; i = i + 1) begin 
            activity_meta[i] <= meta_units[i].get_activity();
        end
    endrule 

    rule save_activity_matmul;
        for (Integer i = 0; i < 4; i = i + 1) begin 
            activity_matmul[i] <= matmul_units[i].get_activity();
        end
    endrule 

    rule save_activity_pmu;
        for (Integer i = 0; i < 4; i = i + 1) begin 
            activity_pmu[i] <= pmu_units[i].get_activity();
        end
    endrule 
endmodule
