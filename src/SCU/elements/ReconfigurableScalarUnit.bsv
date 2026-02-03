import Vector::*;
import GetPut::*;
import FIFOF::*;
import FIFO::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import ConfigReg::*;
import Configs::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import ALU::*;
import AccumBigTile::*;

import Accum::*;
import UnaryMap::*;
import BinaryMap::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_RECONFIGURABLESCALARUNIT
`define DEBUG_RECONFIGURABLESCALARUNIT_DISPLAY(args) $display args
`else
`define DEBUG_RECONFIGURABLESCALARUNIT_DISPLAY(args) if (False) $display args
`endif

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

function Tuple2#(
    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))),
    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))
) decodeComputeUnitIndices(ReconfigurableComputeUnitConfig cfg);
    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) input_indices = replicate(tagged Invalid);
    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) output_indices = replicate(tagged Invalid);

    case (cfg) matches
        tagged Tag_Accum .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_UnaryMap .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_BinaryMap .x: begin
            input_indices[0] = tagged Valid x.input_idx[0];
            input_indices[1] = tagged Valid x.input_idx[1];
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_AccumBigTile .x: begin
            // NOTE: AccumBigTile operator is currently not wired in this unit.
            // We still decode indices so future wiring is drop-in.
            input_indices[0] = tagged Valid x.input_idx;
            input_indices[1] = tagged Valid x.partial_input_idx;
            output_indices[0] = tagged Valid x.partial_output_idx;
            output_indices[1] = tagged Valid x.output_idx;
        end
    endcase

    return tuple2(input_indices, output_indices);
endfunction

module mkReconfigurableComputeUnit#(
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) inputs,
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outputs,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) id
) (ReconfigurableComputeUnit_IFC);

    // NOTE: BSV interface methods are single-ported resources. Since we feed
    // `compute_binary` into multiple operators, we instantiate separate ALUs
    // to avoid "needs more than 1 ports" elaboration errors.
    ALU alu_accum <- mkALU();
    ALU alu_unary <- mkALU();
    ALU alu_binary <- mkALU();
    ALU alu_accumbigtile <- mkALU();
    PulseWire reconfiguring <- mkPulseWire;

    // Operators (always instantiated; config selects which one is active)
    let accum <- mkAccum(alu_accum.compute_binary, id);
    let accumbigtile <- mkAccumBigTile(alu_accumbigtile.compute_binary, id);
    let unarymap <- mkUnaryMap(alu_unary.compute_unary, id);
    let binarymap <- mkBinaryMap(alu_binary.compute_binary, id);

    // Logical -> physical port selectors (MetaUnit-style)
    Reg#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) input_selector <- mkReg(replicate(tagged Invalid));
    Reg#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) output_selector <- mkReg(replicate(tagged Invalid));
    Vector#(NUM_PORTS, Wire#(Bool)) passed_through <- replicateM(mkDWire(False));

    rule attach_inputs if (!reconfiguring);
        Vector#(NUM_PORTS, Maybe#(ChannelMessage)) demuxed_inputs = replicate(tagged Invalid);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (input_selector[i] matches tagged Valid .v) begin
                if (inputs[v].notEmpty) begin
                    demuxed_inputs[i] = tagged Valid inputs[v].first;
                end
            end
        end

        // Logical input 0: primary stream
        if (demuxed_inputs[0] matches tagged Valid .m) begin
            accum.recv.datain(m);
            accumbigtile.recv_from_ext.datain(m);
            unarymap.recv.datain(m);
            binarymap.recv[0].datain(m);
        end

        // Logical input 1: secondary stream (BinaryMap second operand)
        if (demuxed_inputs[1] matches tagged Valid .m) begin
            binarymap.recv[1].datain(m);
            accumbigtile.recv_from_pmu.datain(m);
        end
    endrule

    function Maybe#(Tuple2#(ChannelMessage, Action)) findOutput(Integer i);
        Maybe#(Tuple2#(ChannelMessage, Action)) r = tagged Invalid;
        if (i == 0) begin
            if (accum.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, accum.send.ack);
            end else if (accumbigtile.send_to_ext.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, accumbigtile.send_to_ext.ack);
            end else if (unarymap.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, unarymap.send.ack);
            end else if (binarymap.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, binarymap.send.ack);
            end
        end else if (i == 1) begin
            if (accumbigtile.send_to_pmu.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, accumbigtile.send_to_pmu.ack);
            end
        end
        return r;
    endfunction

    function Bool notForUnit(Integer idx);
        Bool r = True;
        for (Integer logical = 0; logical < valueOf(NUM_PORTS); logical = logical + 1) begin
            if (
                input_selector[logical] matches tagged Valid .phys
                &&& phys == fromInteger(idx)
                &&& inputs[idx].notEmpty
                &&& inputs[idx].first.body matches tagged Tag_Inner .inner_tuple
                &&& isValid(my_id)
                &&& inputs[idx].first.id.sid == my_id.Valid.sid
                &&& tpl_3(inner_tuple) == unpack(zeroExtend(id))
            ) begin
                r = False;
            end
        end
        return r;
    endfunction

    rule enqueue_outputs if (!reconfiguring);
        Vector#(NUM_PORTS, Maybe#(Tuple2#(ChannelMessage, Action))) unit_outputs_standard_order = genWith(findOutput);

        // 1) Ack outputs first (commit), only if the selected physical output has space.
        for (Integer logical = 0; logical < valueOf(NUM_PORTS); logical = logical + 1) begin
            if (output_selector[logical] matches tagged Valid .phys
                &&& outputs[phys].notFull
                &&& unit_outputs_standard_order[logical] matches tagged Valid {.out, .ack}) begin
                ack();
            end
        end

        // 2) Build inverse mapping physical -> logical
        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) sel_inverse = replicate(tagged Invalid);
        for (Integer logical = 0; logical < valueOf(NUM_PORTS); logical = logical + 1) begin
            if (output_selector[logical] matches tagged Valid .phys) begin
                sel_inverse[phys] = tagged Valid fromInteger(logical);
            end
        end

        // 3) Enqueue unit outputs to selected physical outputs, otherwise passthrough
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (sel_inverse[i] matches tagged Valid .logical
                &&& outputs[i].notFull
                &&& unit_outputs_standard_order[logical] matches tagged Valid {.out, .ack}) begin
                outputs[i].enq(out);
            end else if (inputs[i].notEmpty &&& notForUnit(i) &&& outputs[i].notFull) begin
                if (inputs[i].first.body matches tagged Tag_Inner .inner_tuple
                    &&& isValid(my_id)
                    &&& inputs[i].first.id.sid == my_id.Valid.sid
                    &&& tpl_3(inner_tuple) == unpack(zeroExtend(id))) begin
                    let {inner_data, st, inner_count, end_token} = inner_tuple;
                    let next_tuple = tuple4(inner_data, st, inner_count + 1, end_token);
                    outputs[i].enq(ChannelMessage { body: tagged Tag_Inner next_tuple, id: inputs[i].first.id });
                end else begin
                    outputs[i].enq(inputs[i].first);
                end
                passed_through[i] <= True;
            end
        end
    endrule

    rule dequeue_inputs if (!reconfiguring);
        Vector#(NUM_PORTS, Bool) deq_from = replicate(False);

        // Logical input 0 can be consumed by Accum/AccumBigTile/UnaryMap/BinaryMap(op0)
        deq_from[0] =
            accum.recv.accept
            || accumbigtile.recv_from_ext.accept
            || unarymap.recv.accept
            || binarymap.recv[0].accept;

        // Logical input 1 is consumed by BinaryMap(op1)
        deq_from[1] =
            accumbigtile.recv_from_pmu.accept || 
            binarymap.recv[1].accept;

        Vector#(NUM_PORTS, Bool) to_deq = replicate(False);
        for (Integer logical = 0; logical < valueOf(NUM_PORTS); logical = logical + 1) begin
            if (input_selector[logical] matches tagged Valid .phys &&& deq_from[logical]) begin
                to_deq[phys] = True;
            end
        end

        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if ((to_deq[i] || passed_through[i]) &&& inputs[i].notEmpty) begin
                inputs[i].deq;
            end
        end
    endrule

    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();

        // Decode input/output indices from config
        if (new_config matches tagged Valid .cfg) begin
            let {input_indices, output_indices} = decodeComputeUnitIndices(cfg);
            input_selector <= input_indices;
            output_selector <= output_indices;
        end else begin
            input_selector <= replicate(tagged Invalid);
            output_selector <= replicate(tagged Invalid);
        end

        Vector#(4, Maybe#(ReconfigurableComputeUnitState)) c_old = replicate(tagged Invalid);
        c_old[0] <- accum.set_new_config(new_config);
        c_old[1] <- accumbigtile.set_new_config(new_config);
        c_old[2] <- unarymap.set_new_config(new_config);
        c_old[3] <- binarymap.set_new_config(new_config);

        Maybe#(ReconfigurableComputeUnitState) c_to_store = tagged Invalid;
        for (UInt#(32) i = 0; i < 4; i = i + 1) begin
            if (c_old[i] matches tagged Valid .c) begin
                c_to_store = c_old[i];
            end
        end

        return c_to_store;
    endmethod

    method Action set_state(Maybe#(ReconfigurableComputeUnitState) state);
        reconfiguring.send();
        if (state matches tagged Valid .v) begin
            accum.set_state(v);
            accumbigtile.set_state(v);
            unarymap.set_state(v);
            binarymap.set_state(v);
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        accum.set_default_config();
        accumbigtile.set_default_config();
        unarymap.set_default_config();
        binarymap.set_default_config();
    endmethod

    method Bool active();
        return accum.active() || accumbigtile.active() || unarymap.active() || binarymap.active();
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