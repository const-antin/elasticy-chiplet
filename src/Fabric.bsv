import Vector::*;
import Routing::*;
import Types::*;
import Parameters::*;
import ReconfigurableTileUnit::*;
import ReconfigurableMU::*;
import FIFO::*;
import FIFOF::*;
import InputAdapter::*;
import Scheduler::*;
import GetPut::*;
import Interconnect::*;
import InputAdapter::*;
import Connectable::*;
import InterconnectTypes::*;
import PreemptionTable::*;
import ReconfigurableCU::*;
import StmtFSM::*;

module mkReconfigurableFabric (Empty);
    Vector#(NUM_PORTS, InterconnectIfc#(NUM_PCUS, NUM_PCUS)) interconnects <- replicateM(mkInterconnect(1));
    Vector#(TMul#(NUM_PCUS, TMul#(NUM_PCUS,NUM_PORTS)), FIFOF#(GlobalPortID)) preempt_request <- replicateM(mkFIFOF);
    Vector#(TMul#(NUM_PCUS, TMul#(NUM_PCUS,NUM_PORTS)), FIFOF#(ChannelMessage)) frompreempt <- replicateM(mkFIFOF);
    Vector#(TMul#(NUM_PCUS, TMul#(NUM_PCUS,NUM_PORTS)), FIFOF#(ChannelMessage)) topreempt <- replicateM(mkFIFOF);
    Vector#(NUM_PCUS, Vector#(NUM_PCUS, Vector#(NUM_PORTS, Put#(ChannelMessage)))) outputs = newVector;
    Vector#(NUM_PCUS, Vector#(NUM_PCUS, Vector#(NUM_PORTS, InputAdapter_IFC))) input_adapters = newVector;
    Vector#(TMul#(NUM_PCUS, NUM_PCUS), ReconfigurableTileUnit) tile_units = newVector;
    Vector#(TMul#(NUM_PCUS, NUM_PCUS), Wire#(NodeState)) active = newVector;

    FIFOF#(StreamID) unblock_token <- mkFIFOF;
    RWire#(Tuple2#(XLoc, YLoc)) block_token <- mkRWire();
    FIFOF#(StreamID) lookup_request <- mkFIFOF;
    RWire#(Entry) lookup_response <- mkRWire;
    RWire#(StreamID) invalidate_target <- mkRWire;

    // Build all Reconfigurable Tile Units
    for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PCUS)); i = i + 1) begin 
        for (UInt#(32) j = 0; j < fromInteger(valueOf(NUM_PCUS)); j = j + 1) begin 

            for (UInt#(32) k = 0; k < fromInteger(valueOf(NUM_PORTS)); k = k + 1) begin 

                FIFOF#(ChannelMessage) f_in <- mkFIFOF1;
                let out_translator <- mkRoutingTranslator(
                    lookup_request,
                    lookup_response,
                    invalidate_target
                );

                input_adapters[i][j][k] <- mkInputAdapter(
                    f_in,
                    preempt_request[i*fromInteger(valueOf(NUM_PCUS))*fromInteger(valueOf(NUM_PORTS))+j*fromInteger(valueOf(NUM_PORTS))+k],
                    frompreempt[i*fromInteger(valueOf(NUM_PCUS))*fromInteger(valueOf(NUM_PORTS))+j*fromInteger(valueOf(NUM_PORTS))+k],
                    topreempt[i*fromInteger(valueOf(NUM_PCUS))*fromInteger(valueOf(NUM_PORTS))+j*fromInteger(valueOf(NUM_PORTS))+k],
                    unblock_token,
                    truncate(k),
                    "InputAdapter"
                );

                outputs[i][j][k] = out_translator.put;
                mkConnection(out_translator.get, interconnects[k].put[i][j]);
                mkConnection(interconnects[k].get[i][j], toPut(f_in));
            end

            tile_units[i * fromInteger(valueOf(NUM_PCUS)) + j] <- mkReconfigurableTileUnit(
                input_adapters[i][j],
                outputs[i][j]
            );
        end 
    end 

    function toReconfigure(x) = x.reconfigure;

    // Build the scheduler
    Scheduler#(TMul#(NUM_PCUS, NUM_PCUS), 64) scheduler <- mkScheduler(
        toGet(unblock_token),
        toPut(block_token),
        active,
        map(toReconfigure, tile_units),
        toGet(lookup_request),
        toPut(lookup_response)
    );

    PreemptionTable_IFC#(
        64, 
        5, 
            TMul#(TMul#(NUM_PCUS, NUM_PCUS), NUM_PORTS)
        ) p_table <- mkPreemptionTable(
            map(toGet, topreempt),
            map(toPut, frompreempt),
            map(toGet, preempt_request)
    );

    function ReconfigurableTileUnitConfig make_config(in_sid, target_sid);
        return ReconfigurableTileUnitConfig {
            cu1: tagged Valid 
                tagged Tag_UnaryMap UnaryMapConfig {
                    opc: NEGATE_FP32, 
                    id: 1, 
                    input_idx: 0,
                    output_idx: 0
                },
            mu2: tagged Invalid,
            mu3: tagged Invalid,
            cu4: tagged Invalid, 
            mu5: tagged Invalid,
            mu6: tagged Invalid,
            id: in_sid,
            targets: replicate(GlobalPortID{sid: target_sid, pid: 0})
        };
    endfunction 

    mkAutoFSM(
        seq
            scheduler.write_config(make_config(0, 1));
            scheduler.write_config(make_config(1, 2));
            scheduler.write_config(make_config(2, 3));
            scheduler.start();
            action 
                outputs[0][0][0].put(ChannelMessage {
                    id: GlobalPortID{sid: 0, pid: 0},
                    body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 1),
                    ctr: 0
                });
            endaction
        endseq 
    );

endmodule