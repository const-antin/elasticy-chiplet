
import Types::*;
import ALU::*;
import Vector::*;
import Parameters::*;
import FIFOF::*;
import FIFO::*;
import Configs::*;
import StmtFSM::*;
import FShow::*;
import CommitIfc::*;
import Connectable::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_UNARYMAP 0
`define DEBUG_UNARYMAP_DISPLAY(args) (`DEBUG_UNARYMAP != 0 ? $display args : noAction)

interface UnaryMap_IFC;
    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;

    method Bool all_outputs_end_token_dequeued();

    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
endinterface

module mkUnaryMap#(
    // ALU Interface
    function Tile compute_unary(Tile x, Opcode opc),
    Bit#(4) stage_position
    ) (UnaryMap_IFC);

    PulseWire reconfiguring <- mkPulseWire;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(Opcode) opc <- mkReg(ADD_BF16);
    Reg#(Bit#(16)) constant <- mkReg(0);
    
    PulseWire dequeued <- mkPulseWire;

    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        if (input_message.body matches tagged Tag_Data .inner_tuple) begin
            let data = tpl_1(inner_tuple);
            let st = tpl_2(inner_tuple);
            let t_st = tpl_3(inner_tuple);
            if (data matches tagged Tag_Tile .in_tile) begin
                let out = (opc == MUL_CONST_U64 || opc == TO_CONST_U64)
                    ? compute_u64_unary(in_tile, opc, constant)
                    : compute_unary(in_tile, opc);
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Data tuple3(tagged Tag_Tile out, st, t_st),
                    id: input_message.id
                };
            end
        end else if (input_message.body matches tagged Tag_EndToken) begin
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_EndToken,
                id: input_message.id
            };
        end
    endrule


    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_UnaryMap .x) begin 
            opc <= x.opc;
            constant <= x.constant;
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
            return dequeued;
        endmethod
    endinterface
    
    interface SendCommit send;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
            end
            dequeued.send();
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule

// Simple compute_unary function for testing
function Tile test_compute_unary(Tile x, Opcode opc);
    case (opc) matches
        NEGATE_BF16: return negate_tile(x);
        ID: return x;
        default: return x;
    endcase
endfunction
