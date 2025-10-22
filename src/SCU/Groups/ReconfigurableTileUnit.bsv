// import ReconfigurableCU::*;
// import ReconfigurableMU::*;
// import Vector::*;
// import GetPut::*;
// import FIFOF::*;
// import Types::*;
// import FIFO::*;
// import InputAdapter::*;
// import ReconfigurationFIFO::*;
// import StmtFSM::*;
// import PreemptionTable::*;
// import OutputUnit::*;
// import Parameters::*;

// // This is a reconfigurable compute unit with the content 
// // Tile compute unit -> Meta Unit -> Meta Unit -> Tile compute unit -> Meta unit -> Meta unit

// typedef 6 NUM_STAGES;

// // Idea: Well drain the inputs independent of this.
// // Idea: This contains all intermediate registers (pipelinefifo)
// // and also this contains all state from the intermediate nodes
// typedef struct {
//     Maybe#(ReconfigurableComputeUnitConfig) cu1;
//     Maybe#(ReconfigurableMetaUnitConfig) mu2;
//     Maybe#(ReconfigurableMetaUnitConfig) mu3;
//     Maybe#(ReconfigurableComputeUnitConfig) cu4;
//     Maybe#(ReconfigurableMetaUnitConfig) mu5;
//     Maybe#(ReconfigurableMetaUnitConfig) mu6;
//     StreamID id;
//     Vector#(NUM_PORTS, GlobalPortID) targets;
// } ReconfigurableTileUnitConfig deriving (Bits, FShow);

// typedef struct {
//     Maybe#(ReconfigurableComputeUnitState) cu1;
//     Maybe#(ReconfigurableMetaUnitState) mu2;
//     Maybe#(ReconfigurableMetaUnitState) mu3;
//     Maybe#(ReconfigurableComputeUnitState) cu4;
//     Maybe#(ReconfigurableMetaUnitState) mu5;
//     Maybe#(ReconfigurableMetaUnitState) mu6;
//     Vector#(NUM_STAGES, Vector#(NUM_PORTS, Maybe#(ChannelMessage))) fifo_state;
//     Vector#(NUM_PORTS, MessageCtr) input_counters;
//     Vector#(NUM_PORTS, MessageCtr) output_counters;
// } ReconfigurableTileUnitState deriving (Bits, FShow);

// function ReconfigurableTileUnitConfig createEmptyReconfigurableTileUnitConfig(StreamID id);
//     return ReconfigurableTileUnitConfig {
//         cu1: tagged Invalid,
//         mu2: tagged Invalid,
//         mu3: tagged Invalid,
//         cu4: tagged Invalid,
//         mu5: tagged Invalid,
//         mu6: tagged Invalid,
//         id: id,
//         targets: replicate(GlobalPortID {sid: InstructionIdx { id: 0, compute_type: ComputeType_CU }, pid: 0})
//     };
// endfunction 


// function ReconfigurableTileUnitState createEmptyReconfigurableTileUnitState();
//     return ReconfigurableTileUnitState {
//         cu1: tagged Invalid,
//         mu2: tagged Invalid,
//         mu3: tagged Invalid,
//         cu4: tagged Invalid,
//         mu5: tagged Invalid,
//         mu6: tagged Invalid,
//         fifo_state: replicate(replicate(tagged Invalid)),
//         input_counters: replicate(0),
//         output_counters: replicate(0)
//     };
// endfunction 

// typedef Tuple2#(ReconfigurableTileUnitConfig, ReconfigurableTileUnitState) ReconfigurableTileUnitSnapshot;

// interface ReconfigurableTileUnit;
//     method ActionValue#(ReconfigurableTileUnitState) reconfigure(ReconfigurableTileUnitSnapshot new_state);
// endinterface 

// module mkReconfigurableTileUnit#(
//     Vector#(NUM_PORTS, InputAdapter_IFC) inputs,
//     Vector#(NUM_PORTS, Put#(ChannelMessage)) outputs
// ) (ReconfigurableTileUnit);

//     // Idea: We need to change the inputadapter_ifc.
//     // We want pipelinefifos between the nodes, but then 
//     // we also want the nodes to switch instead of dequeueing.
//     Wire#(StreamID) set_new_state <- mkWire;

//     Vector#(NUM_STAGES, Vector#(NUM_PORTS, ReconfigurationFIFO#(ChannelMessage))) internal_fifos <- replicateM(replicateM(mkReconfigurationFIFO));
//     Vector#(NUM_PORTS, OutputUnit_IFC) output_units <- mapM(mkOutputUnit, outputs);

//     function GetS#(ChannelMessage) inputAdapterToGet(InputAdapter_IFC x) = x.getS();
//     function GetS#(ChannelMessage) reconfigurationFIFOToGetS(ReconfigurationFIFO#(ChannelMessage) x) = x.getS();
//     function Put#(ChannelMessage) reconfigurationFIFOToPut(ReconfigurationFIFO#(ChannelMessage) x) = x.put();
//     function Put#(ChannelMessage) outputUnitToPut(OutputUnit_IFC x) = x.put();

//     let cu1 <- mkReconfigurableComputeUnit(map(inputAdapterToGet, inputs), map(reconfigurationFIFOToPut, internal_fifos[0]));
//     let mu2 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToGetS, internal_fifos[0]), map(reconfigurationFIFOToPut, internal_fifos[1]));
//     let mu3 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToGetS, internal_fifos[1]), map(reconfigurationFIFOToPut, internal_fifos[2]));
//     let cu4 <- mkReconfigurableComputeUnit(map(reconfigurationFIFOToGetS, internal_fifos[2]), map(reconfigurationFIFOToPut, internal_fifos[3]));
//     let mu5 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToGetS, internal_fifos[3]), map(reconfigurationFIFOToPut, internal_fifos[4]));
//     let mu6 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToGetS, internal_fifos[4]), map(outputUnitToPut, output_units));

//     function get_reconfigure(x) = tpl_1(x).get_reconfigure(tpl_2(x));
//     function ActionValue#(MessageCtr) configure_input(StreamID id, Tuple2#(MessageCtr, InputAdapter_IFC) x) = tpl_2(x).configure(id, tpl_1(x));
//     function ActionValue#(MessageCtr) configure_output(StreamID id, Tuple3#(MessageCtr, GlobalPortID, OutputUnit_IFC) x) = tpl_3(x).configure(id, tpl_1(x), tpl_2(x));

//     method ActionValue#(ReconfigurableTileUnitState) reconfigure(ReconfigurableTileUnitSnapshot new_state);
//         // ReconfigurableTileUnitState state;
//         ReconfigurableTileUnitState state = unpack(0);
//         state.cu1 <- cu1.configure(tuple2(tpl_1(new_state).cu1, tpl_2(new_state).cu1));
//         state.mu2 <- mu2.configure(tuple2(tpl_1(new_state).mu2, tpl_2(new_state).mu2));
//         state.mu3 <- mu3.configure(tuple2(tpl_1(new_state).mu3, tpl_2(new_state).mu3));
//         state.cu4 <- cu4.configure(tuple2(tpl_1(new_state).cu4, tpl_2(new_state).cu4));
//         state.mu5 <- mu5.configure(tuple2(tpl_1(new_state).mu5, tpl_2(new_state).mu5));
//         state.mu6 <- mu6.configure(tuple2(tpl_1(new_state).mu6, tpl_2(new_state).mu6));

//         for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_STAGES)); i = i + 1) begin // TODO: Rewrite this into a map 
//             for (Int#(32) j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin 
//                 state.fifo_state[i][j] <- internal_fifos[i][j].get_reconfigure(tpl_2(new_state).fifo_state[i][j]);
//             end 
//         end 
//         // state.fifo_state <- mapM(mapM(get_reconfigure), internal_fifos, new_state.fifo_state));

//         let in_counters <- mapM(configure_input(tpl_1(new_state).id), zip(tpl_2(new_state).input_counters, inputs));
//         let out_counters <- mapM(configure_output(tpl_1(new_state).id), zip3(tpl_2(new_state).output_counters, tpl_1(new_state).targets, output_units));
//         state.input_counters = in_counters;
//         state.output_counters = out_counters;
//         return state;
//     endmethod 
// endmodule 

// function ReconfigurableTileUnitSnapshot createSnapshot(Integer sid, Integer num_repeats);
//     ReconfigurableTileUnitState state_1;
//     ReconfigurableTileUnitConfig config_1;
//     config_1.id = fromInteger(sid);
//     config_1.cu1 = tagged Valid tagged Tag_UnaryMap 
//             UnaryMapConfig {
//                 opc: NEGATE_FP32, 
//                 id: 0, 
//                 input_idx: 0,
//                 output_idx: 0
//             };
//     config_1.mu2 = tagged Valid tagged Tag_RepeatStatic 
//             RepeatStaticConfig {
//                 input_idx: 0,
//                 output_idx: 0,
//                 id: 1,
//                 num_repeats: fromInteger(num_repeats)
//             };
//     config_1.mu3 = tagged Valid tagged Tag_RepeatStatic 
//                 RepeatStaticConfig {
//                     input_idx: 0,
//                     output_idx: 0,
//                     id: 2,
//                     num_repeats: fromInteger(num_repeats)
//             };
//     config_1.cu4 = tagged Valid tagged Tag_UnaryMap 
//             UnaryMapConfig {
//                 opc: NEGATE_FP32, 
//                 id: 3, 
//                 input_idx: 0,
//                 output_idx: 0
//         };
//     config_1.mu5 = tagged Valid tagged Tag_RepeatStatic 
//                 RepeatStaticConfig {
//                     input_idx: 0,
//                     output_idx: 0,
//                     id: 4,
//                     num_repeats: fromInteger(num_repeats)
//             };
//     config_1.mu6 = tagged Valid tagged Tag_RepeatStatic 
//                 RepeatStaticConfig {
//                     input_idx: 0,
//                     output_idx: 0,
//                     id: 5,
//                     num_repeats: fromInteger(num_repeats)
//             };
//     let nullid = GlobalPortID {sid: 0, pid: 0};
//     config_1.targets = cons(nullid, cons(nullid, cons(nullid, cons(nullid, nil))));

//     state_1.fifo_state = replicate(replicate(tagged Invalid));
//     state_1.input_counters = unpack(0);
//     state_1.output_counters = unpack(0);
//     state_1.cu1 = tagged Invalid;
//     state_1.mu2 = tagged Invalid;
//     state_1.mu3 = tagged Invalid;
//     state_1.cu4 = tagged Invalid;
//     state_1.mu5 = tagged Invalid;
//     state_1.mu6 = tagged Invalid;
    
//     ReconfigurableTileUnitSnapshot snap = tuple2(config_1, state_1);

//     return snap;
// endfunction 

// module mkEmpty (Empty);

//     Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) ic_fifo <- replicateM(mkFIFOF());
//     Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) preempt_fifo <- replicateM(mkFIFOF());
//     Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) topreempt_fifo <- replicateM(mkFIFOF());
//     Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) frompreempt_fifo <- replicateM(mkFIFOF());
//     Vector#(NUM_PORTS, FIFOF#(StreamID)) resume <- replicateM(mkFIFOF());

//     Reg#(UInt#(32)) i <- mkReg(0);

//     PreemptionTable_IFC#(8, 4, 4) pt <- mkPreemptionTable(
//         map(toGet, topreempt_fifo), map(toPut, frompreempt_fifo), map(toGet, preempt_fifo)
//     );

//     function make_input(Integer i);
//         return mkInputAdapter(
//             ic_fifo[i],
//             preempt_fifo[i], 
//             frompreempt_fifo[i],
//             topreempt_fifo[i],
//             resume[i],
//             fromInteger(i),
//             "no"
//         );
//     endfunction 

//     let inputs <- genWithM(make_input);
//     let outputs <- replicateM(mkFIFO());

//     let tileunit <- mkReconfigurableTileUnit(inputs, map(toPut, outputs));

//     let config_1 = createSnapshot(0, 2);
//     let config_2 = createSnapshot(1, 1);
//     Reg#(ReconfigurableTileUnitState) inter <- mkRegU;

//     let fsm <- mkAutoFSM(
//         par 
//             seq 
//                 action 
//                     $display("Reconfiguring to config 1");
//                     let r <- tileunit.reconfigure(config_1);
//                 endaction 

//                 // repeat(100) noAction;

//                 while (i < 1) 
//                     action 
//                         ic_fifo[0].enq(
//                             ChannelMessage {
//                                 id: GlobalPortID {sid: 0, pid: 0},
//                                 body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 0),
//                                 ctr: truncate(i)
//                                 });
//                         $display("Enqueued input");
//                         i <= i + 1;
//                     endaction 

//                 repeat(10) noAction;
//                 action 
//                     $display("Reconfiguring to config 2");
//                     let t <- tileunit.reconfigure(config_2);
//                     $display("Received configuration: ", fshow(t));
//                     inter <= t;
//                 endaction 

//                 while (i < 2) 
//                     action 
//                         ic_fifo[0].enq(
//                             ChannelMessage {
//                                 id: GlobalPortID {sid: 1, pid: 0},
//                                 body: tagged Tag_Data tuple2(tagged Tag_Tile 5, 0),
//                                 ctr: truncate(i-1)
//                                 });
//                         $display("Enqueued input");
//                         i <= i + 1;
//                     endaction 
// // 
//                 repeat(100) noAction;
// // 
//                 action 
//                     $display("Reconfiguring to config 1");
//                     let t <- tileunit.reconfigure(tuple2(tpl_1(config_1), inter));
//                 endaction 
//             endseq 
//             seq 
//                 while (True) 
//                     action 
//                         $display("Got: ", fshow(outputs[0].first));
//                         outputs[0].deq;
//                     endaction 
//             endseq 
//         endpar 
//     );

// endmodule 