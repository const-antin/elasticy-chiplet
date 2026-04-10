
import Types::*;
import Vector::*;
import Parameters::*;
import FIFOF::*;
import FIFO::*;
import Configs::*;
import StmtFSM::*;
import FShow::*;
import CommitIfc::*;
import Connectable::*;
import ALU::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_UNARYMAP
    `define DEBUG_UNARYMAP_DISPLAY(args) $display args
`else
    `define DEBUG_UNARYMAP_DISPLAY(args) if (False) $display args
`endif

interface UnaryMap_IFC;
    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;

    interface SendCommit#(UnaryALURequest) to_alu;
    interface RecvCommit#(ChannelMessageBodyBits) from_alu;

    method Bool all_outputs_end_token_dequeued();

    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
endinterface

module mkUnaryMap#(Bit#(4) stage_position) (UnaryMap_IFC);

    PulseWire reconfiguring <- mkPulseWire;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(Opcode) opc <- mkReg(ADD_BF16);

    PulseWire input_consumed <- mkPulseWire;

    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    FIFOF#(UnaryALURequest) alu_req_fifo <- mkFIFOF;
    FIFOF#(Tile) alu_res_fifo <- mkFIFOF;

    FIFOF#(ChannelMessage) meta_fifo <- mkFIFOF;

    rule push_request if (!reconfiguring && configured == CONFIGURED);
        if (input_message.body matches tagged Tag_Inner .inner_tuple) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            if (inner_data matches tagged Tag_Tile .in_tile) begin
                alu_req_fifo.enq(tuple2(in_tile, opc));
                meta_fifo.enq(input_message);
                input_consumed.send();
            end
        end
    endrule

    rule pull_result;
        let result = alu_res_fifo.first;
        alu_res_fifo.deq;
        let orig = meta_fifo.first;
        meta_fifo.deq;
        if (orig.body matches tagged Tag_Inner .inner_tuple) begin
            let {_d, st, cnt, et} = inner_tuple;
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(tagged Tag_Tile result, st, cnt + 1, et),
                id: orig.id
            };
        end
    endrule

    SendCommit#(UnaryALURequest) to_alu_ifc <- mkSendCommit(alu_req_fifo);
    RecvCommit#(Tile) from_alu_ifc <- mkRecvCommit(alu_res_fifo);

    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_UnaryMap .x) begin
            opc <= x.opc;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
        end
    endmethod

    interface RecvCommit recv;
        method Action datain(ChannelMessageBits msg_bits);
            input_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return input_consumed;
        endmethod
    endinterface

    interface SendCommit send;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
            end
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    interface to_alu  = to_alu_ifc;
    interface from_alu = from_alu_ifc;

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule

function Tile test_compute_unary(Tile x, Opcode opc);
    case (opc) matches
        NEGATE_BF16: return negate_tile(x);
        ID: return x;
        default: return x;
    endcase
endfunction
