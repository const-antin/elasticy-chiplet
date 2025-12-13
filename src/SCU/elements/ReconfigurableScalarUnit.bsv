import Types::*;
import Vector::*;
import Parameters::*;
import GetPut::*;
import FIFO::*;
import FIFOF::*;
import PreemptionTable::*;
import StmtFSM::*;
import ReconfigurationFIFO::*;
import ConfigReg::*;
import Configs::*;
import SpecialFIFOs::*;
import ALU::*;


typedef 4 ACCUM_NUM_INPUTS;
typedef 4 ACCUM_NUM_OUTPUTS; 
typedef 4 UNARYMAP_NUM_INPUTS;
typedef 4 UNARYMAP_NUM_OUTPUTS;
typedef 4 BINARYMAP_NUM_INPUTS;
typedef 4 BINARYMAP_NUM_OUTPUTS;
typedef 4 ACCUM_BIG_TILE_NUM_INPUTS;
typedef 4 ACCUM_BIG_TILE_NUM_OUTPUTS;

typedef enum {
    Accum_Selected,
    UnaryMap_Selected,
    BinaryMap_Selected,
    AccumBigTile_Selected,
    None_Selected
} SelectedCU deriving (Bits, Eq, FShow);

// Definition of encompassing unit 
interface ReconfigurableComputeUnit_IFC;
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
    method Action set_state(Maybe#(ReconfigurableComputeUnitState) state);
    method Action set_default_config();
    method Bool active();
endinterface 

function SelectedCU get_selected_cu(Maybe#(ReconfigurableComputeUnitConfig) new_config);
    if (new_config matches tagged Valid .v) begin 
        case (v) matches
            tagged Tag_Accum .x: return Accum_Selected;
            tagged Tag_UnaryMap .x: return UnaryMap_Selected;
            tagged Tag_BinaryMap .x: return BinaryMap_Selected;
            tagged Tag_AccumBigTile .x: return AccumBigTile_Selected;
        endcase
    end else begin 
        return None_Selected;
    end
endfunction 

module mkReconfigurableComputeUnit#(
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) inputs,
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outputs, 
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) id
) (ReconfigurableComputeUnit_IFC);

    ALU alu <- mkALU();
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(SelectedCU) selected_cu <- mkReg(None_Selected);
    Reg#(SelectedCU) allocated_cu <- mkReg(None_Selected);

    // TODO: Actually insert ALU logic
    // Note: These modules need to be properly instantiated with correct interfaces
    // For now, commented out to allow compilation - this module is not used by SimpleMetaSystem
    // let accum <- mkAccum(alu.compute_binary, id);
    // let unarymap <- mkUnaryMap(alu.compute_unary, id);
    // let binarymap <- mkBinaryMap(alu.compute_binary, id);
    // let accumbigtile <- mkAccumBigTile(alu.compute_binary, inputs, outputs, allocated_cu, my_id, id);

    rule pass_none if (selected_cu == None_Selected && !reconfiguring);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (inputs[i].notEmpty &&& outputs[i].notFull) begin 
                if (inputs[i].first.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& inputs[i].first.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(id))) begin
                    let next_tuple = tuple4(tpl_1(inner_tuple), tpl_2(inner_tuple), tpl_3(inner_tuple) + 1, tpl_4(inner_tuple));
                    let outmsg = ChannelMessage {
                        body: tagged Tag_Inner next_tuple,
                        id: inputs[i].first.id
                    };
                    outputs[i].enq(outmsg);
                    inputs[i].deq;
                end else begin 
                    outputs[i].enq(inputs[i].first);
                    inputs[i].deq;
                end
            end 
        end     
    endrule 
    
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();  // Prevent pass_none and other rules from firing
        // TODO: Fix when operators are properly instantiated
        // Vector#(3, Maybe#(ReconfigurableComputeUnitState)) c_old; // todo: change back to 4
        // c_old[0] <- accum.set_new_config(new_config);
        // c_old[1] <- unarymap.set_new_config(new_config);
        // c_old[2] <- binarymap.set_new_config(new_config);
        // c_old[3] <- accumbigtile.set_new_config(new_config);

        selected_cu <= get_selected_cu(new_config);

        // Maybe#(ReconfigurableComputeUnitState) c_to_store = tagged Invalid;
        // for (UInt#(32) i = 0; i < 3; i = i + 1) begin 
        //     if (c_old[i] matches tagged Valid .c) begin 
        //         c_to_store = c_old[i];
        //     end 
        // end

        allocated_cu <= None_Selected;

        return tagged Invalid; // c_to_store;
    endmethod 
    
    method Action set_state(Maybe#(ReconfigurableComputeUnitState) state);
        if (state matches tagged Valid .v) begin
            // TODO: Fix when operators are properly instantiated
            // accum.set_state(v);
            // unarymap.set_state(v);
            // binarymap.set_state(v);
            // accumbigtile.set_state(v);

            allocated_cu <= selected_cu;
        end
    endmethod 

    method Action set_default_config();
        // TODO: Fix when operators are properly instantiated
        // accum.set_default_config();
        // unarymap.set_default_config();
        // binarymap.set_default_config();
        // accumbigtile.set_default_config();

        allocated_cu <= selected_cu;
    endmethod
    
    method Bool active();
        // TODO: Fix when operators are properly instantiated
        return False; // accum.active() || unarymap.active() || binarymap.active() ; //|| accumbigtile.active();
    endmethod
endmodule 
// 
// module mkReconfigurableComputeUnitTest (Empty);
//     Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) interconnect <- replicateM(mkFIFOF());
//     Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) into_preempt <- replicateM(mkFIFOF());
//     Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) from_preempt <- replicateM(mkFIFOF());
//     Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) preemptrequest <- replicateM(mkFIFOF());
//     FIFOF#(StreamID) unblock_token <- mkFIFOF();
// 
//     function create_input_adapter(i);
//         return mkInputAdapter(
//             interconnect[i], 
//             preemptrequest[i], 
//             from_preempt[i], 
//             into_preempt[i], 
//             unblock_token,
//             fromInteger(i), 
//             "adapter");
//     endfunction 
// 
//     let inputs <- genWithM(create_input_adapter);
//     function FIFOF#(ChannelMessage) toFIFOF(InputAdapter_IFC x) = x.fifof;
// 
//     let outputs <- replicateM(mkFIFOF());
// 
//     ReconfigurableComputeUnit_IFC compute_unit <- mkReconfigurableComputeUnit(
//         map(toFIFOF, inputs), 
//         outputs, 
//         0
//     );
// 
//     function UInt#(3) idToStorageLocation(GlobalPortID x);
//         return truncate(x.sid.id * fromInteger(valueOf(NUM_PORTS)) + extend(x.pid));
//     endfunction
// 
//     PreemptionTable_IFC#(8, 5, NUM_PORTS) preemption_table <- mkPreemptionTable(
//         into_preempt,
//         map(fifofToFifo, from_preempt),
//         preemptrequest,
//         idToStorageLocation
//     );
// 
//     ReconfigurableComputeUnitSnapshot cfg_a = tuple2(
//         tagged Valid tagged Tag_BinaryMap 
//                 BinaryMapConfig {
//                     opc: ADD_BF16,
//                     input_idx: cons(0, cons(1, nil)),
//                     output_idx: 0
//                 }
//             
//         , tagged Invalid 
//     );
//     ReconfigurableComputeUnitSnapshot cfg_b = tuple2(
//         tagged Valid tagged Tag_UnaryMap 
//             UnaryMapConfig {
//                 opc: NEGATE_BF16, 
//                 input_idx: 0,
//                 output_idx: 0
//             }
//         
//         , tagged Invalid
//     );
// 
//     let fsm <- mkAutoFSM (
//         par 
//             seq 
//                 action 
//                     let x <- compute_unit.configure(
//                         cfg_a
//                     );
//                     $display("Configured (x)");
//                 endaction 
// // 
//                 repeat (2)
//                 action 
//                     interconnect[0].enq(ChannelMessage{
//                         body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 0),
//                         id: GlobalPortID{sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid:0}
//                     });
//                     interconnect[1].enq(ChannelMessage{
//                         body: tagged Tag_Data tuple2(tagged Tag_Tile 1, 0),
//                         id: GlobalPortID{sid: StreamID { id: 1, compute_type: ComputeType_CU }, pid:1}
//                     });
//                     $display("Sent input ");
//                 endaction 
// // 
//                 action 
//                     let x <- compute_unit.configure(
//                         cfg_b
//                     );
//                     $display("Configured (y)");
//                 endaction 
//                 
//                 action 
//                     interconnect[0].enq(ChannelMessage{
//                         body: tagged Tag_Data tuple2(tagged Tag_Tile 2, 0),
//                         id: GlobalPortID{sid: StreamID { id: 1, compute_type: ComputeType_CU }, pid:0}
//                     });
//                     $display("Sent input (2)");
//                 endaction
//             endseq 
// 
//             seq 
//                 while (True) seq 
//                     $display("Output: ", fshow(outputs[0].first));
//                     outputs[0].deq;
//                 endseq
//             endseq 
//         endpar 
//     );
// 
// endmodule
// 
// module mkAccumTest (Empty);
//     ALU alu <- mkALU;
//     Vector#(ACCUM_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos <- replicateM(mkFIFOF);
//     Vector#(ACCUM_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos <- replicateM(mkFIFOF);
// 
//     Reg#(SelectedCU) accum_selected <- mkReg(Accum_Selected);
// 
//     Accum_IFC accum <- mkAccum(alu.compute_binary, input_fifos, output_fifos, accum_selected);
// 
//     mkAutoFSM(
//         par 
//         seq 
//             action 
//             let state <- accum.allocate(tuple2(
//                 tagged Valid tagged Tag_Accum AccumulateConfig {
//                     opc: ADD_BF16,
//                     rank: 0,
//                     input_idx: 0,
//                     output_idx: 0
//                 },
//                 tagged Invalid
//             ));
//             endaction 
//             action 
//                 input_fifos[0].enq(ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 10), id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0}});
//                 input_fifos[1].enq(ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile 1, 0), id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 1}});
//             endaction
//             endseq 
//             action 
//                 $display("Output: %s", fshow(output_fifos[1].first));
//                 output_fifos[1].deq;
//             endaction 
//             action 
//                 $display("Output: %s", fshow(output_fifos[0].first));
//                 output_fifos[0].deq;
//             endaction 
//         endpar 
//     );
// endmodule 