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
`ifndef RTL_FREEZE
import GemmNode::*;
`endif
`ifdef PIPELINE_ALUS
import PipelinedMatmulMap::*;
`endif

typedef enum {
    BinaryMap_Selected,
    GemmNode_Selected,
    None_Selected
} SelectedCU deriving (Bits, Eq, FShow);
    
// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_RECONFIGURABLEMATMULUNIT 0
`define DEBUG_RECONFIGURABLEMATMULUNIT_DISPLAY(args) (`DEBUG_RECONFIGURABLEMATMULUNIT != 0 ? $display args : noAction)

`ifdef RTL_FREEZE
// Combinational golden reference for arithmetic regressions (and used when
// RTL_FREEZE is built without PIPELINE_ALUS).
(* noinline *)
function Tile gemmTile(Tile a, Tile b, Bool transposeB);
 Tile transposed = 0;
 for (Integer i=0;i<16;i=i+1)
  for (Integer j=0;j<16;j=j+1) begin
   Bit#(16) lane = b[(j*16+i)*16+15:(j*16+i)*16];
   transposed[(i*16+j)*16+15:(i*16+j)*16] = lane;
  end
 return matmul_t_tile(a, transposeB ? b : transposed);
endfunction
`else
module mkMatmulALU(ALU);
    method Tile compute_unary(Tile x, Opcode opc);
        return ?;
    endmethod

    method Tile compute_binary(Tile x, Tile y, Opcode opc);
        return ?;
    endmethod
endmodule
`endif

interface ReconfigurableMatmulUnit;
    method Action set_new_config(Maybe#(ReconfigurableMatmulUnitConfig) cfg);
    (* always_ready *)
    method Bool all_outputs_end_token_dequeued();
endinterface 

module mkReconfigurableMatmulUnit#(
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) inputs,
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) outputs, 
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) id
) (ReconfigurableMatmulUnit);

`ifndef RTL_FREEZE
    ALU gemm_prod_alu <- mkALU();
    ALU gemm_acc_alu  <- mkALU();
`endif
    PulseWire reconfiguring <- mkPulseWire;

`ifdef PIPELINE_ALUS
    let binarymap <- mkPipelinedMatmulMap;
`elsif RTL_FREEZE
    function ActionValue#(Tile) computeGemm(Tile a, Tile b, Opcode op);
        actionvalue
            return gemmTile(a, b, op == MATMUL_T_BF16);
        endactionvalue
    endfunction
    Wire#(Bool) unused_demand <- mkDWire(False);
    let binarymap <- mkBinaryMap(computeGemm, id, unused_demand);
`else
    ALU alu <- mkMatmulALU();
    let binarymap <- mkBinaryMap(alu.compute_binary, id);
`endif

`ifndef RTL_FREEZE
    function Tile gemm_product(Tile a, Tile b);
        return gemm_prod_alu.compute_binary(a, b, MUL_BF16);
    endfunction

    function Tile gemm_accum(Tile a, Tile b);
        return gemm_acc_alu.compute_binary(a, b, ADD_BF16);
    endfunction

    // Operators (always instantiated; config selects which one is active)
    let gemmnode <- mkGemmNode(gemm_product, gemm_accum, id);
`endif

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
`ifndef RTL_FREEZE
            gemmnode.recv_a.datain(m);
`endif
        end
        if (demuxed_inputs[1] matches tagged Valid .m) begin
            binarymap.recv[1].datain(m);
`ifndef RTL_FREEZE
            gemmnode.recv_b.datain(m);
`endif
        end
`ifndef RTL_FREEZE
        // GemmNode: logical 2 (C input)
        if (demuxed_inputs[2] matches tagged Valid .m) begin
            gemmnode.recv_c.datain(m);
        end
`endif
    endrule

    function Maybe#(Tuple2#(ChannelMessageBits, Action)) findOutput(Integer i);
        Maybe#(Tuple2#(ChannelMessageBits, Action)) r = tagged Invalid;
        if (i == 0) begin
            if (binarymap.send.dataout() matches tagged Valid .v)
                r = tagged Valid tuple2(pack(v), binarymap.send.ack);
`ifndef RTL_FREEZE
            else if (gemmnode.send_a.dataout() matches tagged Valid .v)
                r = tagged Valid tuple2(pack(v), gemmnode.send_a.ack);
        end else if (i == 1) begin
            if (gemmnode.send_b.dataout() matches tagged Valid .v)
                r = tagged Valid tuple2(pack(v), gemmnode.send_b.ack);
        end else if (i == 2) begin
            if (gemmnode.send_c.dataout() matches tagged Valid .v)
                r = tagged Valid tuple2(pack(v), gemmnode.send_c.ack);
`endif
        end
        return r;
    endfunction

    function Bool notForUnit(Integer idx);
        Bool r = True;
        if (inputs[idx].notEmpty) begin
            ChannelMessage cm_idx = unpack(inputs[idx].first);
            // A message claimable by a configured operator is either Tag_Data
            // or Tag_EndToken -- both must be excluded from generic passthrough
            // when some operator's input_selector claims this physical port,
            // otherwise a lane's own end token (which has no data tuple to
            // match against) falls through to the passthrough branch below and
            // gets duplicated onward in addition to being consumed here.
            Bool claimable_tag = case (cm_idx.body) matches
                tagged Tag_Data .*: True;
                tagged Tag_EndToken: True;
                default: False;
            endcase;
            for (Integer logical = 0; logical < valueOf(NUM_PORTS); logical = logical + 1) begin
                if (
                    input_selector[logical] matches tagged Valid .phys
                    &&& phys == fromInteger(idx)
                    &&& claimable_tag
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
                    let {inner_data, st, t_st} = inner_tuple;
                    let next_tuple = tuple3(inner_data, st, t_st);
                    outputs[i].enq(pack(ChannelMessage { body: tagged Tag_Data next_tuple, id: cm_i.id }));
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
`ifndef RTL_FREEZE
        deq_from[0] = binarymap.recv[0].accept || gemmnode.recv_a.accept;
        deq_from[1] = binarymap.recv[1].accept || gemmnode.recv_b.accept;
        deq_from[2] = gemmnode.recv_c.accept;
`else
        deq_from[0] = binarymap.recv[0].accept;
        deq_from[1] = binarymap.recv[1].accept;
`endif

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
    
    method Action set_new_config(Maybe#(ReconfigurableMatmulUnitConfig) cfg);
        reconfiguring.send();

        if (cfg matches tagged Valid .v) begin
            let {input_indices, output_indices} = decodeMatmulIndices(v);
            input_selector <= input_indices;
            output_selector <= output_indices;
        end else begin
            input_selector <= replicate(tagged Invalid);
            output_selector <= replicate(tagged Invalid);
        end

        case (cfg) matches
            tagged Valid (tagged Tag_BinaryMap .bm_cfg): begin
                binarymap.set_new_config_raw(tagged Valid bm_cfg);
`ifndef RTL_FREEZE
                gemmnode.set_new_config_raw(tagged Invalid);
`endif
            end
            tagged Valid (tagged Tag_GemmNode .gn_cfg): begin
                binarymap.set_new_config_raw(tagged Invalid);
`ifndef RTL_FREEZE
                gemmnode.set_new_config_raw(tagged Valid gn_cfg);
`endif
            end
            default: begin
                binarymap.set_new_config_raw(tagged Invalid);
`ifndef RTL_FREEZE
                gemmnode.set_new_config_raw(tagged Invalid);
`endif
            end
        endcase
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return binarymap.all_outputs_end_token_dequeued()
`ifndef RTL_FREEZE
            && gemmnode.all_outputs_end_token_dequeued()
`endif
            ;
    endmethod
endmodule 
