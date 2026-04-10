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
import Connectable::*;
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
    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
    (* always_ready *)
    method Bool all_outputs_end_token_dequeued();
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
            output_indices[0] = tagged Valid x.output_idx;
            output_indices[1] = tagged Valid x.partial_output_idx;
        end
    endcase

    return tuple2(input_indices, output_indices);
endfunction

(* mutually_exclusive = "accum_run_accum, accumbigtile_compute, unarymap_push_request, binarymap_push_request" *)
module mkReconfigurableComputeUnit#(
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) inputs,
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) outputs,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) id
) (ReconfigurableComputeUnit_IFC);

    SharedALU#(3, 1) alu <- mkSharedScalarALU();
    PulseWire reconfiguring <- mkPulseWire;

    // Operators (always instantiated; config selects which one is active)
    let accum        <- mkAccum(alu.binary[0].compute, id);
    let accumbigtile <- mkAccumBigTile(alu.binary[1].compute, id);
    let binarymap    <- mkBinaryMap(id);
    let unarymap     <- mkUnaryMap(id);

    // Bridge: BinaryMap CommitIfc ↔ SharedScalarALU binary port 2
    FIFOF#(BinaryALURequest) bin_bridge_req <- mkFIFOF;
    FIFOF#(Tile)             bin_bridge_res <- mkFIFOF;

    rule binary_bridge;
        let {x, y, o} = bin_bridge_req.first;
        bin_bridge_req.deq;
        let r <- alu.binary[2].compute(x, y, o);
        bin_bridge_res.enq(r);
    endrule

    RecvCommit#(BinaryALURequest) bin_bridge_recv <- mkRecvCommit(bin_bridge_req);
    SendCommit#(Tile)             bin_bridge_send <- mkSendCommit(bin_bridge_res);

    mkConnection(binarymap.to_alu,  bin_bridge_recv);
    mkConnection(bin_bridge_send,   binarymap.from_alu);

    // Bridge: UnaryMap CommitIfc ↔ SharedScalarALU unary port 0
    FIFOF#(UnaryALURequest) un_bridge_req <- mkFIFOF;
    FIFOF#(Tile)            un_bridge_res <- mkFIFOF;

    rule unary_bridge;
        let {x, o} = un_bridge_req.first;
        un_bridge_req.deq;
        let r <- alu.unary[0].compute(x, o);
        un_bridge_res.enq(r);
    endrule

    RecvCommit#(UnaryALURequest) un_bridge_recv <- mkRecvCommit(un_bridge_req);
    SendCommit#(Tile)            un_bridge_send <- mkSendCommit(un_bridge_res);

    mkConnection(unarymap.to_alu,  un_bridge_recv);
    mkConnection(un_bridge_send,   unarymap.from_alu);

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

    function Maybe#(Tuple2#(ChannelMessageBits, Action)) findOutput(Integer i);
        Maybe#(Tuple2#(ChannelMessageBits, Action)) r = tagged Invalid;
        if (i == 0) begin
            if (accum.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(pack(v), accum.send.ack);
            end else if (accumbigtile.send_to_ext.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(pack(v), accumbigtile.send_to_ext.ack);
            end else if (unarymap.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(pack(v), unarymap.send.ack);
            end else if (binarymap.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(pack(v), binarymap.send.ack);
            end
        end else if (i == 1) begin
            if (accumbigtile.send_to_pmu.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(pack(v), accumbigtile.send_to_pmu.ack);
            end
        end
        return r;
    endfunction

    function ChannelMessage as_channel_message(ChannelMessageBits data);
        return unpack(data);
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

        accum.set_new_config(new_config);
        accumbigtile.set_new_config(new_config);
        unarymap.set_new_config(new_config);
        binarymap.set_new_config(new_config);
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return accum.all_outputs_end_token_dequeued()
            && accumbigtile.all_outputs_end_token_dequeued()
            && unarymap.all_outputs_end_token_dequeued()
            && binarymap.all_outputs_end_token_dequeued();
    endmethod
endmodule