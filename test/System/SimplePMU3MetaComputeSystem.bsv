import Interconnect::*;
import NeighborInterconnect::*;
import Scheduler::*;
import Types::*;
import PMUTypes::*;
import InterconnectTypes::*;
import Vector::*;
import PreemptionTable::*;
import FIFOF::*;
import ActivityTypes::*;
import Configs::*;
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
import CommitToFIFO::*;
import CommitIfc::*;
import HandshakeTypes::*;
import HandshakeOutput::*;
import SchedulerToPreemptionTypes::*;

import Reconfigurable_PMU_3META_COMPUTE::*;
import CPMUGrid::*;
import PMU::*;
import TestBase::*;

// Interface for bridging PMU neighbor mesh to/from the C NoC
interface PMUNocBridgeIfc;
    interface SendCommit#(DataWithPTarget) out_to_mesh;
    interface RecvCommit#(ChannelMessage) in_from_mesh;
endinterface

(* synthesize *)
module mkPMUNocBridge#(Integer xi, Integer yi) (PMUNocBridgeIfc);
    // Source side: decode from C grid, expose as SendCommit(DataWithPTarget)
    FIFOF#(ChannelMessage) out_fifo <- mkPipelineFIFOF;
    PulseWire deq_pulse <- mkPulseWireOR;

    // Pull from C NoC and enqueue
    rule pull_from_c_noc;
        if (c_grid_noc_can_get_ch(xi, yi)) begin
            NocChBits bits <- c_grid_noc_get_ch(xi, yi);
            NoCPayload p = decodeNoCPayload(bits);
            ChannelMessage msg = ChannelMessage { body: tagged Tag_NoC p,
                                                  id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
                                                  ctr: 0 };
            out_fifo.enq(msg);
            $display("PMUNocBridge (%0d,%0d) sourced from C NoC: ", xi, yi, fshow(msg));
        end
    endrule

    interface SendCommit out_to_mesh;
        method DataWithPTarget dataout() if (out_fifo.notEmpty);
            // Convert ChannelMessage -> DataWithPTarget using NoC target
            DataWithPTarget r = DataWithPTarget { data: out_fifo.first,
                                                  x: unpack(resize(pack(out_fifo.first.body.Tag_NoC.target.x))),
                                                  y: unpack(resize(pack(out_fifo.first.body.Tag_NoC.target.y))) };
            return r;
        endmethod
        method Action ack();
            if (out_fifo.notEmpty) begin
                let _ <- toGet(out_fifo).get;
                deq_pulse.send();
            end
        endmethod
    endinterface

    // Sink side: consume SendCommit(ChannelMessage) from mesh and push to C NoC
    interface RecvCommit in_from_mesh;
        method Action datain(ChannelMessage d);
            c_grid_noc_put_ch(xi, yi, d);
            $display("PMUNocBridge (%0d,%0d) forwarded to C NoC: ", xi, yi, fshow(d));
        endmethod
        method Bool accept();
            return True;
        endmethod
    endinterface
endmodule

typedef 80 NUM_ENTRIES;  // Preemption table entries (should be >= MAX_STREAM_IDS_PER_TYPE)
typedef 30 NUM_DEPTH;
typedef 3 NUM_RESOURCES;  // 3 PMU_3META_COMPUTE units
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
// Column 0: p-table at (0,0), PMU_3META_COMPUTE at (0,1), (0,2), (0,3)
//
// Visual layout:
//
//         1
//       -----
//   1 | p-table
//   2 | PMU_3META_COMPUTE
//   3 | PMU_3META_COMPUTE
//   4 | PMU_3META_COMPUTE
//
// Preemption table locationToLinear: map (x,y) to linear index
// Units: (0,1)->0, (0,2)->1, (0,3)->2
function UInt#(32) locationToLinear(XLoc x, YLoc y);
    UInt#(32) x_val = extend(unpack(pack(x)));
    UInt#(32) y_val = extend(unpack(pack(y)));
    if (x_val == 0) begin
        // Units: y=1->0, y=2->1, y=3->2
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
        ComputeType_PMU: return 0;
        default: return 0;
    endcase;
    return truncate(base_offset + extend(x.sid.id));
endfunction

function GlobalPortID storageLocationToId(UInt#(TLog#(NUM_ENTRIES)) x);
    // Reverse mapping - determine compute_type from storage location
    UInt#(32) loc = extend(x);
    ComputeType ct = ComputeType_PMU;
    UInt#(32) base_offset = 0;
    return GlobalPortID {sid: StreamID {id: truncate(loc - base_offset), compute_type: ct}, pid: 0};
endfunction

(* synthesize *)
module mkSimplePMU3MetaComputePreemptionTable(MultiPortPreemptionTable_IFC#(NUM_ENTRIES, NUM_DEPTH, NUM_RESOURCES, NUM_PORTS));
    let p <- mkMultiPortPreemptionTable(idToStorageLocation, storageLocationToId, locationToLinear);
    return p;
endmodule

module mkSimplePMU3MetaComputeSystemTest (Test);

    // Instantiate the C grid to ensure the tick rule runs
    // This is necessary for the C-side PMU processing to work
    Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, PMU_IFC)) pmus <- mkCPMUGrid;

    // Create multiple interconnects (one per port)
    Vector#(NUM_PORTS, InterconnectIfc#(1, 4)) interconnect = newVector;
    for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
        interconnect[i] <- mkInterconnect_1x4_5(truncate(pack(i)));
    end

    NeighborInterconnectIfc#(NUM_PMUS_X, NUM_PMUS_Y) neighbor_interconnect <- mkNeighborInterconnect_PMUGrid;
    
    // Instantiate PMU_3META_COMPUTE units
    Vector#(3, ReconfigurablePMU_3META_COMPUTE) pmu_units = newVector;
    for (YLoc i = 0; i < 3; i = i + 1) begin
        pmu_units[i] <- mkReconfigurablePMU_3META_COMPUTE(
            Location { x: 0, y: i + 1 }, Location { x: 0, y: i }, 0
        );
    end
    
    // Multi-port preemption table
    MultiPortPreemptionTable_IFC#(NUM_ENTRIES, NUM_DEPTH, NUM_RESOURCES, NUM_PORTS) preemption_table <- mkSimplePMU3MetaComputePreemptionTable;

    // Unblock token input (combined from all units and all ports)
    // Total: 3 units × NUM_PORTS
    // Note: Units send StreamID, so we use StreamID in the arbiter
    Vector#(TMul#(NUM_RESOURCES, NUM_PORTS), FIFOF#(StreamID)) unblock_tokens <- replicateM(mkPipelineFIFOF);
    FIFONto1_IFC#(TMul#(NUM_RESOURCES, NUM_PORTS), StreamID) unblock_token_in_n <- mkFIFONto1;
    
    // Connect unblock_tokens FIFOs to the arbiter
    for (Int#(32) i = 0; i < fromInteger(valueOf(TMul#(NUM_RESOURCES, NUM_PORTS))); i = i + 1) begin
        mkConnection(unblock_token_in_n.inputs[i], unblock_tokens[i]);
    end
    
    // Convert StreamID to GlobalPortID for scheduler (pid=0 since we don't care about port ID for unblock tokens)
    FIFOF#(GlobalPortID) unblock_token_global <- mkPipelineFIFOF;
    rule convert_streamid_to_globalportid;
        let sid = unblock_token_in_n.out.first;
        unblock_token_in_n.out.deq;
        unblock_token_global.enq(GlobalPortID {sid: sid, pid: 0});
    endrule
    
    // Activity registers for units
    Vector#(3, Reg#(NodeState)) activity_pmu <- replicateM(mkConfigRegU);
    
    // Request FIFOs for units - per unit per port
    Vector#(TMul#(3, NUM_PORTS), FIFOF#(Tuple2#(Location, RequestChannel))) request_pmu <- replicateM(mkPipelineFIFOF());
    
    // FIFONto1 arbiter for units
    FIFONto1_IFC#(TMul#(3, NUM_PORTS), Tuple2#(Location, RequestChannel)) request_pmu_n <- mkFIFONto1;

    for (Int#(32) i = 0; i < 3 * fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
        mkConnection(request_pmu[i], request_pmu_n.inputs[i]);
    end

    // Combined request to preemption table
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemptionWithDest)) requests_to_preemption_table <- replicateM(mkPipelineFIFOF());
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) startreading_to_preemption_table <- replicateM(mkPipelineFIFOF());
    
    Vector#(NUM_PORTS, FIFOF#(ResponseChannel)) lookup_response <- replicateM(mkBypassFIFOF());
    Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) invalidate_target <- replicateM(mkPipelineFIFOF());

    // Helper function to get reconfigure_me for units
    function get_reconfigure_pmu(ReconfigurablePMU_3META_COMPUTE x);
        ReconfigurablePMU_3META_COMPUTE y = x;
        return y.reconfigure_me;
    endfunction

    // Scheduler: 3 units, column 0, y_offset=1 (units start at y=1)
    Scheduler#(3, MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config) scheduler_pmu <- mkScheduler(
        unblock_token_global,
        activity_pmu,
        map(get_reconfigure_pmu, pmu_units),
        request_pmu_n.out,
        requests_to_preemption_table,
        startreading_to_preemption_table,
        invalidate_target,
        0,  // unit_base_offset (column 0)
        1,  // num_resource_types (1 type)
        1,  // num_x_resources_total (1 column)
        1,  // num_x_for_this_type (1 column)
        1,  // unit_y_offset (units start at y=1, not y=0)
        ComputeType_PMU
    );


    // Wire units at (0,1), (0,2), (0,3) - all NUM_PORTS
    for (UInt#(32) i = 0; i < 3; i = i + 1) begin
        for (Int#(32) j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            XLoc x = 0;
            YLoc y = truncate(i) + 1;
            
            // Connect sends
            mkConnection(
                pmu_units[i].sends[j],
                interconnect[j].recv[y][x]
            );
            
            // Connect receives
            mkConnection(
                interconnect[j].get[y][x],
                pmu_units[i].recvs[j]
            );
        end
    end

    // Wire PMU neighbor ports into the neighbor interconnect at their physical locations (x=0, y=1..3)
    for (UInt#(32) i = 0; i < 3; i = i + 1) begin
        XLoc x = 0;
        YLoc y = truncate(i) + 1;
        mkConnection(pmu_units[i].neighbor_out, neighbor_interconnect.recv[y][x]);
        mkConnection(neighbor_interconnect.get[y][x], pmu_units[i].neighbor_in);
    end

    // Bridge every PMU-grid coordinate to the neighbor mesh so the full grid is wired,
    // even where no Bluespec PMU unit is instantiated. Skip positions with PMU_3META_COMPUTE units.

    // mkPMUNocBridge moved to top-level; instantiate below

    for (Integer yy = 0; yy < valueOf(NUM_PMUS_Y); yy = yy + 1) begin
        for (Integer xx = 0; xx < valueOf(NUM_PMUS_X); xx = xx + 1) begin
            Bool is_wired_pmu = (xx == 0) && (yy == 1 || yy == 2 || yy == 3);
            if (!is_wired_pmu) begin
                let bridge <- mkPMUNocBridge(xx, yy);
                // Mesh -> C NoC
                mkConnection(neighbor_interconnect.get[yy][xx], bridge.in_from_mesh);
                // C NoC -> Mesh
                mkConnection(bridge.out_to_mesh, neighbor_interconnect.recv[yy][xx]);
            end
        end
    end

    // Preemption Table connects to Interconnect at (0, 0) - all NUM_PORTS
    for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
        mkConnection(preemption_table.from_preempt[i], interconnect[i].recv[0][0]);
        mkConnection(interconnect[i].get[0][0], preemption_table.into_preempt[i]);
        mkConnection(preemption_table.preempt_request[i], startreading_to_preemption_table[i]);
        mkConnection(preemption_table.preempt_request_fwd[i], toGet(requests_to_preemption_table[i]));
    end

    // Connect unblock_token_out from each unit to unblock_tokens FIFOs
    // Units: 3 units x NUM_PORTS = indices 0 to (3*NUM_PORTS-1)
    for (Int#(32) i = 0; i < 3; i = i + 1) begin
        for (Int#(32) j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            Int#(32) idx = i * fromInteger(valueOf(NUM_PORTS)) + j;
            mkConnection(
                pmu_units[i].unblock_token_out[j],
                toPut(unblock_tokens[idx])
            );
        end
    end

    InstructionDecoder#(AnyGroupConfig, NUM_INSTRUCTIONS) i_reader <- mkInstructionDecoder_AnyGroupConfig_NUM_INSTRUCTIONS;

    let fsm <- mkAutoFSM(
        seq
            while (i_reader.hasMore()) action 
                let instr <- i_reader.readInstruction();
                case (instr) matches
                    tagged Tag_PMU_3META_COMPUTE .cfg: begin
                        scheduler_pmu.write_config(cfg, cfg.ready);
                    end
                endcase
                $display("Programmed instruction: ", fshow(instr));
            endaction
            while (!preemption_table.is_initialized()) noAction;
            scheduler_pmu.start();
            $display("Started execution.");
            action
                // Inject a single neighbor message from (0,1) to (0,2)
                let origin = Coords { x: 0, y: 1 };
                let target = Coords { x: 0, y: 2 };
                let loc    = StorageAddr { set: 0, frame: 0, coords: target };
                let payload = NoCPayload {
                    tag: 0,
                    origin: origin,
                    target: target,
                    data: PMUTaggedTile { t: 0, st: 0 },
                    loc: loc,
                    has_next: False,
                    next: loc
                };
                let msg = ChannelMessage {
                    body: tagged Tag_NoC payload,
                    id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_PMU }, pid: 0 },
                    ctr: 0
                };
                let dwt = DataWithTarget { data: msg, x: 0, y: 2 };
                neighbor_interconnect.recv[1][0].datain(dwt);
                $display("Injected neighbor message from (0,1) to (0,2): ", fshow(dwt));

                // Inject another neighbor message to a non-fabric coordinate (e.g., (3,3)) to demonstrate full-grid routing
                let target2 = Coords { x: 3, y: 3 };
                let loc2    = StorageAddr { set: 0, frame: 0, coords: target2 };
                let payload2 = NoCPayload {
                    tag: 0,
                    origin: origin,
                    target: target2,
                    data: PMUTaggedTile { t: 0, st: 0 },
                    loc: loc2,
                    has_next: False,
                    next: loc2
                };
                let msg2 = ChannelMessage {
                    body: tagged Tag_NoC payload2,
                    id: GlobalPortID { sid: StreamID { id: 2, compute_type: ComputeType_PMU }, pid: 0 },
                    ctr: 0
                };
                let dwt2 = DataWithTarget { data: msg2, x: 3, y: 3 };
                neighbor_interconnect.recv[1][0].datain(dwt2);
                $display("Injected neighbor message from (0,1) to (3,3): ", fshow(dwt2));
            endaction
            while (True) noAction;
        endseq 
    );

    /////////// LOOKUP REQUEST RULES ///////////
    rule pass_lookup_request_to_pmu_units;
        for (UInt#(32) i = 0; i < 3; i = i + 1) begin
            for (UInt#(32) j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
                if (pmu_units[i].public_output_handshakes[j].has_next_request_to_scheduler()) begin
                    let x <- pmu_units[i].public_output_handshakes[j].get_next_request_to_scheduler();
                    // Attach the physical location of the *requestor* (this unit).
                    UInt#(32) idx = i * fromInteger(valueOf(NUM_PORTS)) + j;
                    request_pmu[idx].enq(tuple2(
                        Location { x: 0, y: truncate(i) + 1 },
                        x
                    ));
                end 
            end
        end
    endrule

    /////////// LOOKUP RESPONSE RULES ///////////
    // Get lookup response from units and enqueue it in the lookup response FIFOs
    
        for (Int#(32) i = 0; i < 3; i = i + 1) begin
            for (Int#(32) j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
                rule pass_lookup_response_pmu;
                    let configuration <- pmu_units[i].get_port_responses[j].get_port_response();
                    lookup_response[j].enq(configuration);
                endrule 
            end
        end

    // Pass lookup response to units
    rule put_addr_response_channel;
        for (Int#(32) j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin
            Maybe#(ResponseChannel) response = tagged Invalid;

            if (invalidate_target[j].notEmpty) begin
                response = tagged Valid tagged Tag_Reject invalidate_target[j].first;
                $display("Passing invalidate target: ", fshow(invalidate_target[j].first));
                invalidate_target[j].deq;
            end else if (lookup_response[j].notEmpty) begin
                response = tagged Valid lookup_response[j].first;
                $display("Passing lookup response: ", fshow(lookup_response[j].first));
                lookup_response[j].deq;
            end 
            if (response matches tagged Valid .r) begin 
                for (Int#(32) i = 0; i < 3; i = i + 1) begin
                    pmu_units[i].public_output_handshakes[j].put_response(r);
                end 
            end
        end
    endrule 

    /////////// ACTIVITY UPDATE RULES ///////////
    (* no_implicit_conditions *)
    rule save_activity_pmu;
        for (Int#(32) i = 0; i < 3; i = i + 1) begin
            activity_pmu[i] <= pmu_units[i].get_activity();
        end
    endrule 

    rule print_activity_pmu;
        $display("Current activity for PMU_3META_COMPUTE units: ", fshow(readVReg(activity_pmu)));
    endrule 
endmodule

