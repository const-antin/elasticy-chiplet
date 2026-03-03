import Interconnect::*;
import Scheduler::*;
import Types::*;
import InterconnectTypes::*;
import Vector::*;
import PreemptionTable::*;
import FIFOF::*;
import ActivityTypes::*;
import Configs::*;
import Reconfigurable_IO_3META::*;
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
import HandshakeTypes::*;
import SchedulerToPreemptionTypes::*;
import TestBase::*;
 
typedef 80 NUM_ENTRIES;  // Preemption table entries (should be >= MAX_STREAM_IDS_PER_TYPE)
typedef 30 NUM_DEPTH;
typedef 3 NUM_RESOURCES;  // 3 IO units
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
// Column 0: p-table at (0,0), IO at (0,1), (0,2), (0,3)
//
// Visual layout:
//
//         1
//       -----
//   1 | p-table
//   2 | IO
//   3 | IO
//   4 | IO
 
// Preemption table locationToLinear: map (x,y) to linear index
// IO: (0,1)->0, (0,2)->1, (0,3)->2
function UInt#(32) locationToLinear(XLoc x, YLoc y);
    UInt#(32) x_val = extend(unpack(pack(x)));
    UInt#(32) y_val = extend(unpack(pack(y)));
    if (x_val == 0) begin
        // IO units: y=1->0, y=2->1, y=3->2
        return y_val - 1;
    end else begin
        return 0;  // Should not happen in 1x4 grid
    end
endfunction
 
function UInt#(TLog#(NUM_ENTRIES)) idToStorageLocation(GlobalPortID x);
    // Single-type test: IO only
    UInt#(32) base_offset = case (x.sid.compute_type) matches
        ComputeType_IO: return 0;
        default: return 0;
    endcase;
    return truncate(base_offset + extend(x.sid.id));
endfunction
 
function GlobalPortID storageLocationToId(UInt#(TLog#(NUM_ENTRIES)) x);
    ComputeType ct = ComputeType_IO;
    UInt#(32) base_offset = 0;
    UInt#(32) loc = extend(x);
    return GlobalPortID {sid: StreamID {id: truncate(loc - base_offset), compute_type: ct}, pid: 0};
endfunction
 
(* synthesize *)
module mkSimpleIOPreemptionTable(MultiPortPreemptionTable_IFC#(NUM_ENTRIES, NUM_DEPTH, NUM_RESOURCES, NUM_PORTS));
    let p <- mkMultiPortPreemptionTable(idToStorageLocation, storageLocationToId, locationToLinear);
    return p;
endmodule
 
module mkSimpleIOSystemTest (Test);
 
    // Create multiple interconnects (one per port)
    Vector#(NUM_PORTS, InterconnectIfc#(1, 4)) interconnect = newVector;
    for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
        interconnect[i] <- mkInterconnect_1x4_5(truncate(pack(i)));
    end
    
    // Instantiate IO units
    Vector#(3, ReconfigurableIO_3META) io_units = newVector;
    for (YLoc i = 0; i < 3; i = i + 1) begin
        io_units[i] <- mkReconfigurableIO_3META(Location { x: 0, y: i + 1 });
    end
    
    // Multi-port preemption table
    MultiPortPreemptionTable_IFC#(NUM_ENTRIES, NUM_DEPTH, NUM_RESOURCES, NUM_PORTS) preemption_table <- mkSimpleIOPreemptionTable;
 
    // Unblock token input (combined from all IO units and all ports)
    // Total: 3 IO × NUM_PORTS
    Vector#(TMul#(NUM_RESOURCES, NUM_PORTS), FIFOF#(StreamID)) unblock_tokens <- replicateM(mkPipelineFIFOF);
    FIFONto1_IFC#(TMul#(NUM_RESOURCES, NUM_PORTS), StreamID) unblock_token_in_n <- mkFIFONto1;
    
    // Connect unblock_tokens FIFOs to the arbiter
    for (Int#(32) i = 0; i < fromInteger(valueOf(TMul#(NUM_RESOURCES, NUM_PORTS))); i = i + 1) begin
        mkConnection(unblock_token_in_n.inputs[unpack(pack(i))], unblock_tokens[unpack(pack(i))]);
    end
    
    // Convert StreamID to GlobalPortID for scheduler (pid=0 since we don't care about port ID for unblock tokens)
    FIFOF#(GlobalPortID) unblock_token_global <- mkPipelineFIFOF;
    rule convert_streamid_to_globalportid;
        let sid = unblock_token_in_n.out.first;
        unblock_token_in_n.out.deq;
        unblock_token_global.enq(GlobalPortID {sid: sid, pid: 0});
    endrule
    
    // Activity registers for IO units
    Vector#(3, Reg#(NodeState)) activity_io <- replicateM(mkConfigRegU);
    
    // Request FIFOs for IO units - per unit per port
    Vector#(TMul#(3, NUM_PORTS), FIFOF#(Tuple2#(Location, RequestChannel))) request_io <- replicateM(mkPipelineFIFOF());
    
    // FIFONto1 arbiter for IO units
    FIFONto1_IFC#(TMul#(3, NUM_PORTS), Tuple2#(Location, RequestChannel)) request_io_n <- mkFIFONto1;
 
    for (Int#(32) i = 0; i < 3 * fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
        mkConnection(request_io[unpack(pack(i))], request_io_n.inputs[unpack(pack(i))]);
    end
 
    // Combined request to preemption table
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemptionWithDest)) requests_to_preemption_table <- replicateM(mkPipelineFIFOF());
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) startreading_to_preemption_table <- replicateM(mkPipelineFIFOF());
    
    Vector#(NUM_PORTS, FIFOF#(ResponseChannel)) lookup_response <- replicateM(mkBypassFIFOF());
    Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) invalidate_target <- replicateM(mkPipelineFIFOF());
 
    // Helper function to get reconfigure_me for IO units
    function get_reconfigure_io(ReconfigurableIO_3META x);
        ReconfigurableIO_3META y = x;
        return y.reconfigure_me;
    endfunction
 
    // IO scheduler: 3 units, column 0, y_offset=1 (units start at y=1)
    Scheduler#(3, MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config) scheduler_io <- mkScheduler(
        unblock_token_global,
        activity_io,
        map(get_reconfigure_io, io_units),
        request_io_n.out,
        requests_to_preemption_table,
        startreading_to_preemption_table,
        invalidate_target,
        0,  // unit_base_offset (column 0)
        1,  // num_resource_types (1 type: IO)
        1,  // num_x_resources_total (1 column)
        1,  // num_x_for_this_type (1 column)
        1,  // unit_y_offset (IO units start at y=1, not y=0)
        ComputeType_IO
    );
 
    // Helper functions to get x,y coordinates for IO units
    function XLoc getX_IO(UInt#(32) i) = 0;
    function YLoc getY_IO(UInt#(32) i) = truncate(i + 1);  // Actual y position (1, 2, 3)
 
    // Wire IO units at (0,1), (0,2), (0,3) - all NUM_PORTS
    UInt#(32) np = fromInteger(valueOf(NUM_PORTS));
    for (UInt#(32) i = 0; i < 3; i = i + 1) begin 
        for (UInt#(32) j = 0; j < np; j = j + 1) begin
            XLoc x = getX_IO(i);
            YLoc y = getY_IO(i);
            
            // Connect sends
            mkConnection(io_units[unpack(pack(i))].sends[unpack(pack(j))], interconnect[unpack(pack(j))].recv[y][x]);
            
            // Connect receives
            mkConnection(interconnect[unpack(pack(j))].get[y][x], io_units[unpack(pack(i))].recvs[unpack(pack(j))]);
        end
    end
 
    // Preemption Table connects to Interconnect at (0, 0) - all NUM_PORTS
    for (UInt#(32) i = 0; i < np; i = i + 1) begin 
        mkConnection(preemption_table.from_preempt[i], interconnect[i].recv[0][0]);
        mkConnection(interconnect[i].get[0][0], preemption_table.into_preempt[i]);
        mkConnection(preemption_table.preempt_request[i], startreading_to_preemption_table[i]);
        mkConnection(preemption_table.preempt_request_fwd[i], toGet(requests_to_preemption_table[i]));
    end
 
    // Connect unblock_token_out from each IO unit to unblock_tokens FIFOs
    // IO units: 3 units x NUM_PORTS = indices 0 to (3*NUM_PORTS-1)
    for (UInt#(32) i = 0; i < 3; i = i + 1) begin
        for (UInt#(32) j = 0; j < np; j = j + 1) begin
            UInt#(32) idx = i * np + j;
            mkConnection(io_units[i].unblock_token_out[j], toPut(unblock_tokens[idx]));
        end
    end
 
    InstructionDecoder#(AnyGroupConfig, NUM_INSTRUCTIONS) i_reader <- mkInstructionDecoder_AnyGroupConfig_NUM_INSTRUCTIONS;
 
    let fsm <- mkAutoFSM(
        seq
            while (i_reader.hasMore()) action 
                let instr <- i_reader.readInstruction();
                case (instr) matches
                    tagged Tag_IO_3META .cfg: begin
                        scheduler_io.write_config(cfg, cfg.ready);
                    end
                endcase
                $display("Programmed instruction: ", fshow(instr));
            endaction
            while (!preemption_table.is_initialized()) noAction;
            scheduler_io.start();
            $display("Started execution.");
            while (True) noAction;
        endseq 
    );
 
    /////////// LOOKUP REQUEST RULES ///////////
    rule pass_lookup_request_to_io_units;
        for (UInt#(32) i = 0; i < 3; i = i + 1) begin 
            for (UInt#(32) j = 0; j < np; j = j + 1) begin 
                if (io_units[i].public_output_handshakes[j].has_next_request_to_scheduler()) begin 
                    let x <- io_units[i].public_output_handshakes[j].get_next_request_to_scheduler();
                    // Attach the physical location of the *requestor* (this IO unit).
                    UInt#(32) idx = i * np + j;
                    request_io[idx].enq(tuple2(
                        Location { x: getX_IO(i), y: getY_IO(i) },
                        x
                    ));
                end 
            end
        end
    endrule
 
    /////////// LOOKUP RESPONSE RULES ///////////
    // Drain ONE input-side response per cycle into the per-port FIFO
    rule collect_one_port_response;
        Bool done = False;
        for (UInt#(32) j = 0; j < np; j = j + 1) begin
            for (UInt#(32) i = 0; i < 3; i = i + 1) begin
                if (!done &&& io_units[i].get_port_responses[j].has_port_response() &&& lookup_response[j].notFull) begin
                    let r <- io_units[i].get_port_responses[j].get_port_response();
                    lookup_response[j].enq(r);
                    done = True;
                end
            end
        end
    endrule
 
    // Pass lookup response (or invalidate) to IO units
    rule put_addr_response_channel;
        for (UInt#(32) j = 0; j < np; j = j + 1) begin 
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
                    io_units[unpack(pack(i))].public_output_handshakes[unpack(pack(j))].put_response(r);
                end 
            end
        end
    endrule 
 
    /////////// ACTIVITY UPDATE RULES ///////////
    (* no_implicit_conditions *)
    rule save_activity_io;
        for (Int#(32) i = 0; i < 3; i = i + 1) begin 
            activity_io[unpack(pack(i))] <= io_units[unpack(pack(i))].get_activity();
        end
    endrule 
 
    rule print_activity_io;
        $display("Current activity for IO units: ", fshow(readVReg(activity_io)));
    endrule 
endmodule

