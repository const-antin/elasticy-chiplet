import Vector::*;
import Routing::*;
import Types::*;
import Parameters::*;
// import ReconfigurableTileUnit::*;
import ReconfigurableMU::*;
import Reconfigurable_COMPUTE_DIRECT::*;
import FIFO::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Scheduler::*;
import GetPut::*;
import Interconnect::*;
import InputAdapter::*;
import Connectable::*;
import InterconnectTypes::*;
import PreemptionTable::*;
import ReconfigurableCU::*;
import StmtFSM::*;
import ActivityTypes::*;
import SerDesInstruction::*;
import DReg::*;
import FIFONto1::*;

typedef 10 NUM_ENTRIES;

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
    Vector#(TMul#(NUM_PCUS, TMul#(NUM_PCUS,NUM_PORTS)), FIFOF#(GlobalPortID)) preempt_request <- replicateM(mkFIFOF);
    Vector#(TMul#(NUM_PCUS, TMul#(NUM_PCUS,NUM_PORTS)), FIFOF#(ChannelMessage)) frompreempt <- replicateM(mkPipelineFIFOF);
    Vector#(TMul#(NUM_PCUS, TMul#(NUM_PCUS,NUM_PORTS)), FIFOF#(ChannelMessage)) topreempt <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PCUS, Vector#(NUM_PCUS, Vector#(NUM_PORTS, FIFOF#(ChannelMessage)))) outputs = newVector;
    Vector#(NUM_PCUS, Vector#(NUM_PCUS, Vector#(NUM_PORTS, InputAdapter_IFC))) input_adapters = newVector;
    Vector#(TMul#(NUM_PCUS, NUM_PCUS), COMPUTE_DIRECT_IFC) tile_units = newVector;
    Vector#(TMul#(NUM_PCUS, NUM_PCUS), Reg#(NodeState)) active <- replicateM(mkRegU);

    Vector#(TMul#(NUM_PCUS, TMul#(NUM_PCUS, NUM_PORTS)), FIFOF#(StreamID)) unblock_tokens <- replicateM(mkPipelineFIFOF);
    Vector#(TMul#(NUM_PCUS, TMul#(NUM_PCUS, NUM_PORTS)), FIFOF#(StreamID)) lookup_request <- replicateM(mkPipelineFIFOF);

    Reg#(Maybe#(Entry)) lookup_response <- mkDReg(tagged Invalid);
    Reg#(Maybe#(StreamID)) invalidate_target <- mkDReg(tagged Invalid);

    // Build all Reconfigurable Tile Units
    for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PCUS)); i = i + 1) begin 
        for (UInt#(32) j = 0; j < fromInteger(valueOf(NUM_PCUS)); j = j + 1) begin 

            for (UInt#(32) k = 0; k < fromInteger(valueOf(NUM_PORTS)); k = k + 1) begin 

                FIFOF#(ChannelMessage) f_in <- mkPipelineFIFOF;
                let out_translator <- mkRoutingTranslator(
                    lookup_request[i*fromInteger(valueOf(NUM_PCUS))*fromInteger(valueOf(NUM_PORTS))+j*fromInteger(valueOf(NUM_PORTS))+k],
                    lookup_response,
                    invalidate_target
                );

                input_adapters[i][j][k] <- mkInputAdapter(
                    f_in,
                    preempt_request[i*fromInteger(valueOf(NUM_PCUS))*fromInteger(valueOf(NUM_PORTS))+j*fromInteger(valueOf(NUM_PORTS))+k],
                    frompreempt[i*fromInteger(valueOf(NUM_PCUS))*fromInteger(valueOf(NUM_PORTS))+j*fromInteger(valueOf(NUM_PORTS))+k],
                    topreempt[i*fromInteger(valueOf(NUM_PCUS))*fromInteger(valueOf(NUM_PORTS))+j*fromInteger(valueOf(NUM_PORTS))+k],
                    unblock_tokens[i*fromInteger(valueOf(NUM_PCUS))*fromInteger(valueOf(NUM_PORTS))+j*fromInteger(valueOf(NUM_PORTS))+k],
                    truncate(k),
                    "InputAdapter"
                );

                outputs[i][j][k] = out_translator.put;
                mkConnection(out_translator.get, interconnects[k].put[i][j]);
                mkConnection(interconnects[k].get[i][j], toPut(f_in));
            end

            tile_units[i * fromInteger(valueOf(NUM_PCUS)) + j] <- mkCOMPUTE_DIRECT(
                input_adapters[i][j],
                outputs[i][j],
                active[i * fromInteger(valueOf(NUM_PCUS)) + j]
            );
        end 
    end 

    function toReconfigure(x) = x.reconfigure;

    let unblock_tokens_arbiter <- mkFIFONto1(unblock_tokens);
    let lookup_request_arbiter <- mkFIFONto1(lookup_request);

    // Build the scheduler
    Scheduler#(TMul#(NUM_PCUS, NUM_PCUS), NUM_ENTRIES) scheduler <- mkScheduler(
        unblock_tokens_arbiter.out,
        active,
        map(toReconfigure, tile_units),
        lookup_request_arbiter.out,
        lookup_response, 
        invalidate_target
    );

    PreemptionTable_IFC#(
        TMul#(NUM_ENTRIES, NUM_PORTS), 
        5,
            TMul#(TMul#(NUM_PCUS, NUM_PCUS), NUM_PORTS)
        ) p_table <- mkPreemptionTable(
            map(toGet, topreempt),
            map(toPut, frompreempt),
            map(toGet, preempt_request)
    );

    InstructionDecoder#(ReconfigurableCOMPUTE_DIRECT_Config, NUM_ENTRIES) i_reader <- mkInstructionDecoder;

    mkAutoFSM(
        seq
            while (i_reader.hasMore()) action 
                let instr <- i_reader.readInstruction();
                scheduler.write_config(instr);
                $display("Writing config: ", fshow(instr));
            endaction
            scheduler.start();
            $display("Started execution.");
            while (True) noAction;
        endseq 
    );

endmodule