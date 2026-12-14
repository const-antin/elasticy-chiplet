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
`ifdef PIPELINE_ALUS
import PipelinedReduction::*;
`endif
import AccumLogicalTile::*;

import Accum::*;
import RowWiseAppend::*;
import ColWiseAppend::*;
import TiledRetileStreamify::*;
import UnaryMap::*;
import BinaryMap::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_RECONFIGURABLESCALARUNIT 0
`define DEBUG_RECONFIGURABLESCALARUNIT_DISPLAY(args) (`DEBUG_RECONFIGURABLESCALARUNIT != 0 ? $display args : noAction)

typedef enum {
    Accum_Selected,
    UnaryMap_Selected,
    BinaryMap_Selected,
    AccumLogicalTile_Selected,
    RowWiseAppend_Selected,
    ColWiseAppend_Selected,
    RetileStreamify_Selected,
    None_Selected
} SelectedCU deriving (Bits, Eq, FShow);

// Definition of encompassing unit
interface ReconfigurableComputeUnit_IFC;
    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
    (* always_ready *)
    method Bool all_outputs_end_token_dequeued();
endinterface

function SelectedCU get_selected_cu(Maybe#(ReconfigurableComputeUnitConfig) new_config);
    if (new_config matches tagged Valid .v) begin
        case (v) matches
            tagged Tag_AccumRetile .x: return Accum_Selected;
            tagged Tag_RowWiseAppend .x: return RowWiseAppend_Selected;
            tagged Tag_ColWiseAppend .x: return ColWiseAppend_Selected;
            tagged Tag_RetileStreamify .x: return RetileStreamify_Selected;
            tagged Tag_Accum .x: return Accum_Selected;
            tagged Tag_UnaryMap .x: return UnaryMap_Selected;
            tagged Tag_BinaryMap .x: return BinaryMap_Selected;
            tagged Tag_AccumLogicalTile .x: return AccumLogicalTile_Selected;
        endcase
    end else begin
        return None_Selected;
    end
endfunction



module mkReconfigurableComputeUnit#(
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) inputs,
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) outputs,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) id
`ifdef RTL_FREEZE
    , SharedALU shared_alu
`endif
`ifdef PIPELINE_ALUS
    , BF16ReductionPort reduction
`endif
) (ReconfigurableComputeUnit_IFC);

`ifndef RTL_FREEZE
    // NOTE: BSV interface methods are single-ported resources. Since we feed
    // `compute_binary` into multiple operators, we instantiate separate ALUs
    // to avoid "needs more than 1 ports" elaboration errors.
    ALU alu_accum <- mkALU();
    ALU alu_unary <- mkALU();
    ALU alu_binary <- mkALU();
    ALU alu_accumlogicaltile <- mkALU();
`endif
    PulseWire reconfiguring <- mkPulseWire;

    // Operators (always instantiated; config selects which one is active)
    let row_wise_append <- mkRowWiseAppend(id);
    let col_wise_append <- mkColWiseAppend(id);
    let tiledretilestreamify <- mkTiledRetileStreamify(id);
`ifdef RTL_FREEZE
    function ActionValue#(Tile) unaryCompute(Tile x, Opcode op);
        return shared_alu.compute(x,0,op);
    endfunction
    Vector#(4,Wire#(Bool)) alu_requests <- replicateM(mkDWire(False));
    rule advertise_arithmetic;
        shared_alu.request(alu_requests[0] || alu_requests[1] || alu_requests[2] || alu_requests[3]);
    endrule
    let accum <- mkAccum(shared_alu.compute, id, alu_requests[0]);
    let accumlogicaltile <- mkAccumLogicalTile(shared_alu.compute, id, alu_requests[1]);
    let unarymap <- mkUnaryMap(unaryCompute, id, alu_requests[2]
`ifdef PIPELINE_ALUS
        , reduction
`endif
    );
    let binarymap <- mkBinaryMap(shared_alu.compute, id, alu_requests[3]);
`else
    let accum <- mkAccum(alu_accum.compute_binary, id);
    let accumlogicaltile <- mkAccumLogicalTile(alu_accumlogicaltile.compute_binary, id);
    let unarymap <- mkUnaryMap(alu_unary.compute_unary, id
`ifdef PIPELINE_ALUS
        , reduction
`endif
    );
    let binarymap <- mkBinaryMap(alu_binary.compute_binary, id);
`endif

    // Logical -> physical port selectors (MetaUnit-style)
    Reg#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) input_selector <- mkReg(replicate(tagged Invalid));
    Reg#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) output_selector <- mkReg(replicate(tagged Invalid));
    Vector#(NUM_PORTS, Wire#(Bool)) passed_through <- replicateM(mkDWire(False));

    rule attach_inputs if (!reconfiguring);
        Vector#(NUM_PORTS, Maybe#(ChannelMessageBits)) demuxed_inputs = replicate(tagged Invalid);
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
            row_wise_append.recv_tensor.datain(m);
            col_wise_append.recv_tensor.datain(m);
            tiledretilestreamify.recv.datain(m);
            accumlogicaltile.recv_from_ext.datain(m);
            unarymap.recv.datain(m);
            binarymap.recv[0].datain(m);
        end

        // Logical input 1: secondary stream (BinaryMap second operand)
        if (demuxed_inputs[1] matches tagged Valid .m) begin
            binarymap.recv[1].datain(m);
            row_wise_append.recv_vector.datain(m);
            col_wise_append.recv_vector.datain(m);
            accumlogicaltile.recv_from_pmu.datain(m);
        end
        if (demuxed_inputs[2] matches tagged Valid .m) begin
            row_wise_append.recv_index.datain(m);
            col_wise_append.recv_index.datain(m);
        end
    endrule

    function Maybe#(Tuple2#(ChannelMessageBits, Action)) findOutput(Integer i);
        Maybe#(Tuple2#(ChannelMessageBits, Action)) r = tagged Invalid;
        if (i == 0) begin
            if (accum.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(pack(v), accum.send.ack);
            end else if (row_wise_append.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, row_wise_append.send.ack);
            end else if (col_wise_append.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, col_wise_append.send.ack);
            end else if (tiledretilestreamify.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, tiledretilestreamify.send.ack);
            end else if (accumlogicaltile.send_to_ext.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(pack(v), accumlogicaltile.send_to_ext.ack);
            end else if (unarymap.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(pack(v), unarymap.send.ack);
            end else if (binarymap.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(pack(v), binarymap.send.ack);
            end
        end else if (i == 1) begin
            if (accumlogicaltile.send_to_pmu.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(pack(v), accumlogicaltile.send_to_pmu.ack);
            end
        end
        return r;
    endfunction

    function ChannelMessage as_channel_message(ChannelMessageBits data);
        return unpack(data);
    endfunction

    function Bool notForUnit(Integer idx);
        Bool r = True;
        if (inputs[idx].notEmpty) begin
            ChannelMessage cm_idx = unpack(inputs[idx].first);
            // A message destined for one of this unit's active sub-operators
            // can be either real data or that lane's trailing Tag_EndToken --
            // matching only Tag_Data here would misclassify a genuine
            // end-of-stream marker as foreign passthrough traffic below,
            // spuriously forwarding it straight to the output alongside
            // whatever the real sub-operator eventually produces.
            Bool is_data_or_end = case (cm_idx.body) matches
                tagged Tag_Data .*  : True;
                tagged Tag_EndToken : True;
                default             : False;
            endcase;
            for (Integer logical = 0; logical < valueOf(NUM_PORTS); logical = logical + 1) begin
                if (
                    input_selector[logical] matches tagged Valid .phys
                    &&& phys == fromInteger(idx)
                    &&& is_data_or_end
                    &&& isValid(my_id)
                    &&& cm_idx.id.sid == my_id.Valid.sid
                ) begin
                    r = False;
                end
            end
        end
        return r;
    endfunction

    rule enqueue_outputs if (!reconfiguring);
        Vector#(NUM_PORTS, Maybe#(Tuple2#(ChannelMessageBits, Action))) unit_outputs_standard_order = genWith(findOutput);

        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) sel_inverse = replicate(tagged Invalid);
        for (Integer logical = 0; logical < valueOf(NUM_PORTS); logical = logical + 1) begin
            if (output_selector[logical] matches tagged Valid .phys) begin
                sel_inverse[phys] = tagged Valid fromInteger(logical);
            end
        end

        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (inputs[i].notEmpty) begin
                Bool not_for_unit_i = notForUnit(i);
                ChannelMessage cm_i = unpack(inputs[i].first);
                if (not_for_unit_i &&& outputs[i].notFull &&&
                    cm_i.body matches tagged Tag_Data .inner_tuple
                    &&& isValid(my_id)
                    &&& cm_i.id.sid == my_id.Valid.sid) begin
                    outputs[i].enq(pack(cm_i));
                    passed_through[i] <= True;
                end else if (sel_inverse[i] matches tagged Valid .logical
                    &&& outputs[i].notFull
                    &&& unit_outputs_standard_order[logical] matches tagged Valid {.out, .ack}) begin
                    ack();
                    outputs[i].enq(out);
                end else if (not_for_unit_i &&& outputs[i].notFull) begin
                    outputs[i].enq(inputs[i].first);
                    passed_through[i] <= True;
                end
            end else if (sel_inverse[i] matches tagged Valid .logical
                &&& outputs[i].notFull
                &&& unit_outputs_standard_order[logical] matches tagged Valid {.out, .ack}) begin
                ack();
                outputs[i].enq(out);
            end
        end
    endrule

    rule dequeue_inputs if (!reconfiguring);
        Vector#(NUM_PORTS, Bool) deq_from = replicate(False);

        // Logical input 0 can be consumed by Accum/AccumLogicalTile/UnaryMap/BinaryMap(op0)
        deq_from[0] =
            row_wise_append.recv_tensor.accept || col_wise_append.recv_tensor.accept || tiledretilestreamify.recv.accept ||
            accum.recv.accept
            || accumlogicaltile.recv_from_ext.accept
            || unarymap.recv.accept
            || binarymap.recv[0].accept;

        // Logical input 1 is consumed by BinaryMap(op1)
        deq_from[1] =
            row_wise_append.recv_vector.accept || col_wise_append.recv_vector.accept ||
            accumlogicaltile.recv_from_pmu.accept || 
            binarymap.recv[1].accept;

        deq_from[2] = row_wise_append.recv_index.accept || col_wise_append.recv_index.accept;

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

    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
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

        row_wise_append.set_new_config(new_config);
        col_wise_append.set_new_config(new_config);
        tiledretilestreamify.set_new_config(new_config);
        accum.set_new_config(new_config);
        accumlogicaltile.set_new_config(new_config);
        unarymap.set_new_config(new_config);
        binarymap.set_new_config(new_config);
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return row_wise_append.all_outputs_end_token_dequeued()
            && col_wise_append.all_outputs_end_token_dequeued()
            && tiledretilestreamify.all_outputs_end_token_dequeued()
            && accum.all_outputs_end_token_dequeued()
            && accumlogicaltile.all_outputs_end_token_dequeued()
            && unarymap.all_outputs_end_token_dequeued()
            && binarymap.all_outputs_end_token_dequeued();
    endmethod
endmodule
