import Vector::*;
import Routing::*;
import Types::*;
import Parameters::*;
import FIFO::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Scheduler::*;
import GetPut::*;
import Interconnect::*;
import Connectable::*;
import InterconnectTypes::*;
import PreemptionTable::*;
import StmtFSM::*;
import ActivityTypes::*;
import SerDesInstruction::*;
import DReg::*;
import FIFONto1::*;
import ReconfigurableScalarGroup::*;
import Configs::*;
import CommitToFIFO::*;
import CommitIfc::*;

typedef 10 NUM_ENTRIES;

typedef 1 NUM_PCUS;

// Map from (compute type, cx, cy) to global (x, y)
function Tuple2#(XLoc, YLoc) compute_type_to_coord(ComputeType t, XLoc x, YLoc y);
    case (t) matches
        ComputeType_IO: return tuple2(x, y);
        ComputeType_PMU: return tuple2(x, y);
        ComputeType_MMU: return tuple2(x, y);
        ComputeType_CU: return tuple2(x, y);
        ComputeType_MU: return tuple2(x, y);
    endcase
endfunction 

module mkReconfigurableFabric (Empty);
    Vector#(NUM_PORTS, InterconnectIfc#(NUM_PCUS, NUM_PCUS)) interconnects <- replicateM(mkInterconnect(1));

    // Preemption wiring across all units and ports (flattened)
    Vector#(TMul#(NUM_PCUS, TMul#(NUM_PCUS,NUM_PORTS)), FIFOF#(GlobalPortID)) preempt_request <- replicateM(mkFIFOF);
    Vector#(TMul#(NUM_PCUS, TMul#(NUM_PCUS,NUM_PORTS)), FIFOF#(ChannelMessage)) frompreempt <- replicateM(mkPipelineFIFOF);
    Vector#(TMul#(NUM_PCUS, TMul#(NUM_PCUS,NUM_PORTS)), FIFOF#(ChannelMessage)) topreempt <- replicateM(mkPipelineFIFOF);

    // Interconnect output translators per tile/port
    Vector#(NUM_PCUS, Vector#(NUM_PCUS, Vector#(NUM_PORTS, FIFOF#(ChannelMessage)))) outputs = newVector;

    // Reconfigurable groups and activity
    Vector#(TMul#(NUM_PCUS, NUM_PCUS), ReconfigurableScalarGroup) tile_units = newVector;
    Vector#(TMul#(NUM_PCUS, NUM_PCUS), Reg#(NodeState)) active <- replicateM(mkRegU);

    // Interconnect scheduling wires (flattened per tile/port)
    Vector#(TMul#(NUM_PCUS, TMul#(NUM_PCUS, NUM_PORTS)), FIFOF#(StreamID)) unblock_tokens <- replicateM(mkPipelineFIFOF);
    Vector#(TMul#(NUM_PCUS, TMul#(NUM_PCUS, NUM_PORTS)), FIFOF#(StreamID)) lookup_request <- replicateM(mkPipelineFIFOF);

    Reg#(Maybe#(Entry)) lookup_response <- mkDReg(tagged Invalid);
    Reg#(Maybe#(StreamID)) invalidate_target <- mkDReg(tagged Invalid);

    // Build all Reconfigurable Scalar Groups
    for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PCUS)); i = i + 1) begin 
        for (UInt#(32) j = 0; j < fromInteger(valueOf(NUM_PCUS)); j = j + 1) begin 
            let unit_idx = fromInteger(valueOf(NUM_PCUS)) * i + j;
            tile_units[unit_idx] <- mkReconfigurableScalarGroup;

            // Bridges to move between Recv/SendCommit and FIFOFs for each port
            Vector#(NUM_PORTS, FIFOFToSendCommit#(ChannelMessage)) in_send <- replicateM(mkFIFOFToSendCommitChannelMessage);
            Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessage)) out_recv <- replicateM(mkFIFOFToRecvCommitChannelMessage);

            for (UInt#(32) k = 0; k < fromInteger(valueOf(NUM_PORTS)); k = k + 1) begin 
                // Build routing translator per (i,j,k)
                let flat_idx = i*fromInteger(valueOf(NUM_PCUS))*fromInteger(valueOf(NUM_PORTS))+j*fromInteger(valueOf(NUM_PORTS))+k;
                let out_translator <- mkRoutingTranslator(
                    lookup_request[flat_idx],
                    lookup_response,
                    invalidate_target
                );

                // Connect group outputs to interconnect via translator
                outputs[i][j][k] = out_translator.put;
                mkConnection(out_translator.get, interconnects[k].put[i][j]);

                // Connect interconnect to group inputs via commit bridges
                mkConnection(interconnects[k].get[i][j], toPut(in_send[k].fifof));
                mkConnection(in_send[k].send, tile_units[unit_idx].recvs[k]);

                // Group sends back into fabric outputs via commit bridges
                mkConnection(tile_units[unit_idx].sends[k], out_recv[k].recv);
                mkConnection(toGet(out_recv[k].fifof), toPut(outputs[i][j][k]));

                // Preemption wiring bridges
                let to_pre_bridge <- mkFIFOFToRecvCommitChannelMessage;
                mkConnection(tile_units[unit_idx].topreempt[k], to_pre_bridge.recv);
                mkConnection(toGet(to_pre_bridge.fifof), toPut(topreempt[flat_idx]));

                let from_pre_send <- mkFIFOFToSendCommitChannelMessage;
                mkConnection(toGet(frompreempt[flat_idx]), toPut(from_pre_send.fifof));
                mkConnection(from_pre_send.send, tile_units[unit_idx].frompreempt[k]);

                RecvCommitToFIFOF#(GlobalPortID) preq_bridge <- mkRecvCommitToFIFOF;
                mkConnection(tile_units[unit_idx].preempt_request[k], preq_bridge.recv);
                mkConnection(toGet(preq_bridge.fifof), toPut(preempt_request[flat_idx]));

                RecvCommitToFIFOF#(StreamID) unblk_bridge <- mkRecvCommitToFIFOF;
                mkConnection(tile_units[unit_idx].unblock_token_out[k], unblk_bridge.recv);
                mkConnection(toGet(unblk_bridge.fifof), toPut(unblock_tokens[flat_idx]));
            end

            // Track activity
            rule update_activity;
                active[unit_idx] <= tile_units[unit_idx].get_activity;
            endrule
        end 
    end 

    // Helper to access reconfigure method
    function getReconfigure(ReconfigurableScalarGroup x);
        ReconfigurableScalarGroup ifc = x;
        return ifc.reconfigure;
    endfunction

    let unblock_tokens_arbiter <- mkFIFONto1(unblock_tokens);
    let lookup_request_arbiter <- mkFIFONto1(lookup_request);

    // Build the scheduler (single compute type: CU)
    Scheduler#(TMul#(NUM_PCUS, NUM_PCUS), NUM_ENTRIES, ReconfigurableScalarGroupConfig, ReconfigurableScalarGroupState) scheduler <- mkScheduler(
        unblock_tokens_arbiter.out,
        active,
        map(getReconfigure, tile_units),
        lookup_request_arbiter.out,
        lookup_response, 
        invalidate_target,
        0,                           // unit_base_offset
        1,                           // num_resource_types
        valueOf(NUM_PCUS),           // num_x_resources_total
        valueOf(NUM_PCUS),           // num_x_for_this_type
        ComputeType_CU               // my_compute_type
    );

    // Map StreamID/Port to preemption table storage location
    function UInt#(TLog#(TMul#(NUM_ENTRIES, NUM_PORTS))) idToStorageLocation(GlobalPortID x);
        return truncate(x.sid.id * fromInteger(valueOf(NUM_PORTS)) + extend(x.pid));
    endfunction

    PreemptionTable_IFC#(
        TMul#(NUM_ENTRIES, NUM_PORTS), 
        5,
        TMul#(TMul#(NUM_PCUS, NUM_PCUS), NUM_PORTS)
    ) p_table <- mkPreemptionTable(
        topreempt,
        map(fifofToFifo, frompreempt),
        preempt_request,
        idToStorageLocation
    );

    // Instruction loading for Scalar Groups
    InstructionDecoder#(ReconfigurableScalarGroupConfig, NUM_ENTRIES) i_reader <- mkInstructionDecoder;

    mkAutoFSM(
        seq
            while (i_reader.hasMore()) action 
                let instr <- i_reader.readInstruction();
                scheduler.write_config(instr, instr.ready);
                $display("Writing config: ", fshow(instr));
            endaction
            scheduler.start();
            $display("Started execution.");
            while (True) noAction;
        endseq 
    );

endmodule