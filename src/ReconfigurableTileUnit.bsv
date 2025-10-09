import ReconfigurableCU::*;
import ReconfigurableMU::*;
import Vector::*;
import GetPut::*;
import FIFOF::*;
import Types::*;
import FIFO::*;
import InputAdapter::*;
import ReconfigurationFIFO::*;
import StmtFSM::*;
import PreemptionTable::*;

// This is a reconfigurable compute unit with the content 
// Tile compute unit -> Meta Unit -> Meta Unit -> Tile compute unit -> Meta unit -> Meta unit

typedef 6 NUM_STAGES;

// Idea: We'll drain the inputs independent of this.
// Idea: This contains all intermediate registers (pipelinefifo)
// and also this contains all state from the intermediate nodes
typedef struct {
    ReconfigurableComputeUnitSnapshot cu1;
    ReconfigurableMetaUnitSnapshot mu2;
    ReconfigurableMetaUnitSnapshot mu3;
    ReconfigurableComputeUnitSnapshot cu4;
    ReconfigurableMetaUnitSnapshot mu5;
    ReconfigurableMetaUnitSnapshot mu6;
    StreamID id;
    Vector#(NUM_STAGES, Vector#(NUM_INPUTS, Maybe#(ChannelMessage))) fifo_state;
} ReconfigurableTileUnitSnapshot deriving (Bits);

typedef struct {
    Maybe#(ReconfigurableComputeUnitState) cu1;
    Maybe#(ReconfigurableMetaUnitState) mu2;
    Maybe#(ReconfigurableMetaUnitState) mu3;
    Maybe#(ReconfigurableComputeUnitState) cu4;
    Maybe#(ReconfigurableMetaUnitState) mu5;
    Maybe#(ReconfigurableMetaUnitState) mu6;
    StreamID id;
    Vector#(NUM_STAGES, Vector#(NUM_INPUTS, Maybe#(ChannelMessage))) fifo_state;
} ReconfigurableTileUnitState deriving (Bits);

interface ReconfigurableTileUnit;
    method ActionValue#(ReconfigurableTileUnitState) reconfigure(ReconfigurableTileUnitSnapshot new_state);
endinterface 

module mkReconfigurableTileUnit#(
    Vector#(NUM_INPUTS, InputAdapter_IFC) inputs,
    Vector#(NUM_OUTPUTS, Put#(ChannelMessage)) outputs
) (ReconfigurableTileUnit);

    // Idea: We need to change the inputadapter_ifc.
    // We want pipelinefifos between the nodes, but then 
    // we also want the nodes to switch instead of dequeueing.
    Wire#(StreamID) set_new_state <- mkWire;

    Vector#(NUM_STAGES, Vector#(NUM_INPUTS, ReconfigurationFIFO#(ChannelMessage))) internal_fifos <- replicateM(replicateM(mkReconfigurationFIFO));

    function GetS#(ChannelMessage) inputAdapterToGet(InputAdapter_IFC x) = x.getS();
    function GetS#(ChannelMessage) reconfigurationFIFOToGetS(ReconfigurationFIFO#(ChannelMessage) x) = x.getS();
    function Put#(ChannelMessage) reconfigurationFIFOToPut(ReconfigurationFIFO#(ChannelMessage) x) = x.put();

    let cu1 <- mkReconfigurableComputeUnit(map(inputAdapterToGet, inputs), map(reconfigurationFIFOToPut, internal_fifos[0]));
    let mu2 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToGetS, internal_fifos[0]), map(reconfigurationFIFOToPut, internal_fifos[1]));
    let mu3 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToGetS, internal_fifos[1]), map(reconfigurationFIFOToPut, internal_fifos[2]));
    let cu4 <- mkReconfigurableComputeUnit(map(reconfigurationFIFOToGetS, internal_fifos[2]), map(reconfigurationFIFOToPut, internal_fifos[3]));
    let mu5 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToGetS, internal_fifos[3]), map(reconfigurationFIFOToPut, internal_fifos[4]));
    let mu6 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToGetS, internal_fifos[4]), outputs);

    function get_reconfigure(x) = x.get_reconfigure();
    function Action configure_input(StreamID id, InputAdapter_IFC x) = x.configure(id);

    method ActionValue#(ReconfigurableTileUnitState) reconfigure(ReconfigurableTileUnitSnapshot new_state);
        // ReconfigurableTileUnitState state;
        ReconfigurableTileUnitState state = unpack(0);
        state.cu1 <- cu1.configure(new_state.cu1);
        state.mu2 <- mu2.configure(new_state.mu2);
        state.mu3 <- mu3.configure(new_state.mu3);
        state.cu4 <- cu4.configure(new_state.cu4);
        state.mu5 <- mu5.configure(new_state.mu5);
        state.mu6 <- mu6.configure(new_state.mu6);
        state.fifo_state <- mapM(mapM(get_reconfigure), internal_fifos);

        mapM(configure_input(new_state.id), inputs);
        return state;
    endmethod 
endmodule 

module mkEmpty (Empty);

    Vector#(NUM_INPUTS, FIFO#(ChannelMessage)) ic_fifo <- replicateM(mkFIFO());
    Vector#(NUM_INPUTS, FIFO#(GlobalPortID)) preempt_fifo <- replicateM(mkFIFO());
    Vector#(NUM_INPUTS, FIFO#(FromPreemptMessage)) frompreempt_fifo <- replicateM(mkFIFO());
    Vector#(NUM_INPUTS, FIFO#(IntoPreemptMessage)) topreempt_fifo <- replicateM(mkFIFO());

    Reg#(int) i <- mkReg(0);

    PreemptionTable_IFC#(8, 4, 4) pt <- mkPreemptionTable(
        map(toGet, topreempt_fifo), map(toPut, frompreempt_fifo), map(toGet, preempt_fifo)
    );

    function make_input(Integer i);
        return mkInputAdapter(
            ic_fifo[i],
            toPut(preempt_fifo[i]), 
            fifoToGetS(frompreempt_fifo[i]),
            toPut(topreempt_fifo[i]),
            fromInteger(i),
            "no"
        );
    endfunction 

    let inputs <- genWithM(make_input);
    let outputs <- replicateM(mkFIFO());

    let tileunit <- mkReconfigurableTileUnit(inputs, map(toPut, outputs));

    ReconfigurableTileUnitSnapshot config_1; 
    config_1.id = 0;
    config_1.cu1 = tuple2(
        tagged Valid tagged Tag_UnaryMap 
            UnaryMapConfig {
                opc: NEGATE_FP32, 
                id: 0, 
                input_idx: 0,
                output_idx: 0
            }
        
        , tagged Invalid
    );
    config_1.mu2 = tuple2(
        tagged Valid tagged Tag_RepeatStatic 
                RepeatStaticConfig {
                    input_idx: 0,
                    output_idx: 0,
                    id: 1,
                    num_repeats: 2
                }
            
        , tagged Invalid 
    );
    config_1.mu3 = tuple2(
        tagged Valid tagged Tag_RepeatStatic 
                RepeatStaticConfig {
                    input_idx: 0,
                    output_idx: 0,
                    id: 2,
                    num_repeats: 2
                }
            
        , tagged Invalid 
    );
    config_1.cu4 = tuple2(
        tagged Valid tagged Tag_UnaryMap 
            UnaryMapConfig {
                opc: NEGATE_FP32, 
                id: 3, 
                input_idx: 0,
                output_idx: 0
            }
        
        , tagged Invalid
    );
    config_1.mu5 = tuple2(
        tagged Valid tagged Tag_RepeatStatic 
                RepeatStaticConfig {
                    input_idx: 0,
                    output_idx: 0,
                    id: 4,
                    num_repeats: 2
                }
            
        , tagged Invalid 
    );
    config_1.mu6 = tuple2(
        tagged Valid tagged Tag_RepeatStatic 
                RepeatStaticConfig {
                    input_idx: 0,
                    output_idx: 0,
                    id: 5,
                    num_repeats: 2
                }
            
        , tagged Invalid 
    );
    config_1.fifo_state = replicate(replicate(tagged Invalid));


    let fsm <- mkAutoFSM(
        par 
            seq 
                action 
                    let r <- tileunit.reconfigure(config_1);
                endaction 

                // repeat(100) noAction;

                while (i < 1) 
                    action 
                        ic_fifo[0].enq(
                            ChannelMessage {
                                id: GlobalPortID {sid: 0, pid: 0},
                                body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 0)
                                });
                        $display("Enqueued input");
                        i <= i + 1;
                    endaction 

                action 

                endaction 
            endseq 
            seq 
                while (True) 
                    action 
                        $display("Got: ", fshow(outputs[0].first));
                        outputs[0].deq;
                    endaction 
            endseq 
        endpar 
    );

endmodule 