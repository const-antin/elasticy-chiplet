import Vector::*;
import Parameters::*;
import GetPut::*;
import FIFO::*;
import FIFOF::*;
import StmtFSM::*;
import ConfigReg::*;
import Configs::*;
import ALU::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import Types::*;
import BinaryMap::*;
import GemmNode::*;

typedef enum {
    BinaryMap_Selected,
    GemmNode_Selected,
    None_Selected
} SelectedCU deriving (Bits, Eq, FShow);
    
`include "DebugFlags.bsv"
`ifdef DEBUG_RECONFIGURABLEMATMULUNIT
`define DEBUG_RECONFIGURABLEMATMULUNIT_DISPLAY(args) $display args
`else
`define DEBUG_RECONFIGURABLEMATMULUNIT_DISPLAY(args) if (False) $display args
`endif

module mkMatmulALU(ALU);
    method Tile compute_unary(Tile x, Opcode opc);
        return ?;
    endmethod

    method Tile compute_binary(Tile x, Tile y, Opcode opc);
        return ?;
    endmethod
endmodule 

interface ReconfigurableMatmulUnit;
    method ActionValue#(Maybe#(ReconfigurableMatmulUnitState)) set_new_config(Maybe#(ReconfigurableMatmulUnitConfig) cfg);
    method Action set_state(Maybe#(ReconfigurableMatmulUnitState) st);
    method Action set_default_config();
    method Bool active();
endinterface 

module mkReconfigurableMatmulUnit#(
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) inputs,
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) outputs, 
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) id
) (ReconfigurableMatmulUnit);

    ALU alu <- mkMatmulALU();
    ALU gemm_prod_alu <- mkALU();
    ALU gemm_acc_alu  <- mkALU();
    PulseWire reconfiguring <- mkPulseWire;

    function Tile gemm_product(Tile a, Tile b);
        return gemm_prod_alu.compute_binary(a, b, MUL_BF16);
    endfunction

    function Tile gemm_accum(Tile a, Tile b);
        return gemm_acc_alu.compute_binary(a, b, ADD_BF16);
    endfunction

    // Operators (always instantiated; config selects which one is active)
    let binarymap <- mkBinaryMap(alu.compute_binary, id);
    let gemmnode <- mkGemmNode(gemm_product, gemm_accum, id);

    // Logical->physical selectors (MetaUnit-style)
    Reg#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) input_selector <- mkReg(replicate(tagged Invalid));
    Reg#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) output_selector <- mkReg(replicate(tagged Invalid));
    Vector#(NUM_PORTS, Wire#(Bool)) passed_through <- replicateM(mkDWire(False));

    function Tuple2#(
        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))),
        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))
    ) decodeMatmulIndices(ReconfigurableMatmulUnitConfig cfg);
        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) input_indices = replicate(tagged Invalid);
        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) output_indices = replicate(tagged Invalid);
        case (cfg) matches
            tagged Tag_BinaryMap .x: begin
                input_indices[0] = tagged Valid x.input_idx[0];
                input_indices[1] = tagged Valid x.input_idx[1];
                output_indices[0] = tagged Valid x.output_idx;
            end
            tagged Tag_GemmNode .x: begin
                input_indices[0] = tagged Valid x.a_input_idx;
                input_indices[1] = tagged Valid x.b_input_idx;
                input_indices[2] = tagged Valid x.c_input_idx;
                output_indices[0] = tagged Valid x.a_output_idx;
                output_indices[1] = tagged Valid x.b_output_idx;
                output_indices[2] = tagged Valid x.c_output_idx;
            end
        endcase
        return tuple2(input_indices, output_indices);
    endfunction

    rule attach_inputs if (!reconfiguring);
        Vector#(NUM_PORTS, Maybe#(ChannelMessageBits)) demuxed_inputs = replicate(tagged Invalid);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (input_selector[i] matches tagged Valid .v) begin
                if (inputs[v].notEmpty) begin
                    demuxed_inputs[i] = tagged Valid inputs[v].first;
                end
            end
        end

        // BinaryMap: logical 0,1
        if (demuxed_inputs[0] matches tagged Valid .m) begin
            binarymap.recv[0].datain(m);
            gemmnode.recv_a.datain(m);
        end
        if (demuxed_inputs[1] matches tagged Valid .m) begin
            binarymap.recv[1].datain(m);
            gemmnode.recv_b.datain(m);
        end
        // GemmNode: logical 2 (C input)
        if (demuxed_inputs[2] matches tagged Valid .m) begin
            gemmnode.recv_c.datain(m);
        end
    endrule

    function Maybe#(Tuple2#(ChannelMessageBits, Action)) findOutput(Integer i);
        Maybe#(Tuple2#(ChannelMessageBits, Action)) r = tagged Invalid;
        if (i == 0) begin
            if (binarymap.send.dataout() matches tagged Valid .v)
                r = tagged Valid tuple2(pack(v), binarymap.send.ack);
            else if (gemmnode.send_a.dataout() matches tagged Valid .v)
                r = tagged Valid tuple2(pack(v), gemmnode.send_a.ack);
        end else if (i == 1) begin
            if (gemmnode.send_b.dataout() matches tagged Valid .v)
                r = tagged Valid tuple2(pack(v), gemmnode.send_b.ack);
        end else if (i == 2) begin
            if (gemmnode.send_c.dataout() matches tagged Valid .v)
                r = tagged Valid tuple2(pack(v), gemmnode.send_c.ack);
        end
        return r;
    endfunction

    function Bool notForUnit(Integer idx);
        Bool r = True;
        ChannelMessage cm_idx = unpack(inputs[idx].first);
        for (Integer logical = 0; logical < valueOf(NUM_PORTS); logical = logical + 1) begin
            if (
                input_selector[logical] matches tagged Valid .phys
                &&& phys == fromInteger(idx)
                &&& inputs[idx].notEmpty
                &&& cm_idx.body matches tagged Tag_Inner .inner_tuple
                &&& isValid(my_id)
                &&& cm_idx.id.sid == my_id.Valid.sid
                &&& tpl_3(inner_tuple) == unpack(zeroExtend(id))
            ) begin
                r = False;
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
            Bool not_for_unit_i = notForUnit(i);
            ChannelMessage cm_i = unpack(inputs[i].first);
            if (inputs[i].notEmpty &&& not_for_unit_i &&& outputs[i].notFull &&&
                cm_i.body matches tagged Tag_Inner .inner_tuple
                &&& isValid(my_id)
                &&& cm_i.id.sid == my_id.Valid.sid
                &&& tpl_3(inner_tuple) == unpack(zeroExtend(id))) begin
                let {inner_data, st, inner_count, end_token} = inner_tuple;
                let next_tuple = tuple4(inner_data, st, inner_count + 1, end_token);
                outputs[i].enq(pack(ChannelMessage { body: tagged Tag_Inner next_tuple, id: cm_i.id }));
                passed_through[i] <= True;
            end else if (sel_inverse[i] matches tagged Valid .logical
                &&& outputs[i].notFull
                &&& unit_outputs_standard_order[logical] matches tagged Valid {.out, .ack}) begin
                ack();
                outputs[i].enq(out);
            end else if (inputs[i].notEmpty &&& not_for_unit_i &&& outputs[i].notFull) begin
                outputs[i].enq(inputs[i].first);
                passed_through[i] <= True;
            end
        end
    endrule

    rule dequeue_inputs if (!reconfiguring);
        Vector#(NUM_PORTS, Bool) deq_from = replicate(False);
        deq_from[0] = binarymap.recv[0].accept || gemmnode.recv_a.accept;
        deq_from[1] = binarymap.recv[1].accept || gemmnode.recv_b.accept;
        deq_from[2] = gemmnode.recv_c.accept;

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
    
    method ActionValue#(Maybe#(ReconfigurableMatmulUnitState)) set_new_config(Maybe#(ReconfigurableMatmulUnitConfig) cfg);
        reconfiguring.send();

        if (cfg matches tagged Valid .v) begin
            let {input_indices, output_indices} = decodeMatmulIndices(v);
            input_selector <= input_indices;
            output_selector <= output_indices;
        end else begin
            input_selector <= replicate(tagged Invalid);
            output_selector <= replicate(tagged Invalid);
        end

        // Dispatch to the right operator, deselect the other
        Maybe#(ReconfigurableMatmulUnitState) prev_state = tagged Invalid;
        case (cfg) matches
            tagged Valid (tagged Tag_BinaryMap .bm_cfg): begin
                let bm_st <- binarymap.set_new_config_raw(tagged Valid bm_cfg);
                let _unused <- gemmnode.set_new_config_raw(tagged Invalid);
                if (bm_st matches tagged Valid .s)
                    prev_state = tagged Valid tagged Tag_BinaryMap s;
            end
            tagged Valid (tagged Tag_GemmNode .gn_cfg): begin
                let _unused <- binarymap.set_new_config_raw(tagged Invalid);
                let gn_st <- gemmnode.set_new_config_raw(tagged Valid gn_cfg);
                if (gn_st matches tagged Valid .s)
                    prev_state = tagged Valid tagged Tag_GemmNode s;
            end
            default: begin
                let _unused1 <- binarymap.set_new_config_raw(tagged Invalid);
                let _unused2 <- gemmnode.set_new_config_raw(tagged Invalid);
            end
        endcase

        return prev_state;
    endmethod

    method Action set_state(Maybe#(ReconfigurableMatmulUnitState) st);
        reconfiguring.send();
        if (st matches tagged Valid .v) begin
            case (v) matches
                tagged Tag_BinaryMap .bm_st: binarymap.set_state_raw(tagged Valid bm_st);
                tagged Tag_GemmNode .gn_st: gemmnode.set_state_raw(tagged Valid gn_st);
            endcase
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        binarymap.set_default_config();
        gemmnode.set_default_config();
    endmethod

    method Bool active();
        return binarymap.active() || gemmnode.active();
    endmethod
endmodule 
