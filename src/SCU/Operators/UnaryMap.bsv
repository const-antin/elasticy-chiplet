
import Types::*;
import Vector::*;
import Parameters::*;
import FIFOF::*;
import FIFO::*;
import Configs::*;
import StmtFSM::*;
import FShow::*;
import CommitIfc::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_UNARYMAP
    `define DEBUG_UNARYMAP_DISPLAY(args) $display args
`else
    `define DEBUG_UNARYMAP_DISPLAY(args) if (False) $display args
`endif

interface UnaryMap_IFC;
    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;

    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
    method Action set_state(ReconfigurableComputeUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

module mkUnaryMap#(
    // ALU Interface
    function Tile compute_unary(Tile x, Opcode opc),
    Bit#(4) stage_position
    ) (UnaryMap_IFC);

    PulseWire reconfiguring <- mkPulseWire;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(Opcode) opc <- mkReg(ADD_BF16);
    
    PulseWire dequeued <- mkPulseWire;
    Wire#(Bool) activityWire <- mkDWire(False);

    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    rule compute if (!reconfiguring &&& configured == CONFIGURED); 
        if (input_message.body matches tagged Tag_Inner .inner_tuple) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            if (inner_data matches tagged Tag_Tile .in_tile) begin
                let out = compute_unary(in_tile, opc);
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile out, st, inner_count + 1, end_token),
                    id: input_message.id
                };
            end
        end
    endrule

    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_UnaryMap .x) begin 
            opc <= x.opc;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin 
            configured <= NOT_SELECTED;
        end 
        Maybe#(ReconfigurableComputeUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin 
            state = tagged Valid tagged Tag_UnaryMap UnaryMapState {};
        end
        return state;
    endmethod
    
    method Action set_state(ReconfigurableComputeUnitState state);
        reconfiguring.send();
        // UnaryMap currently has no internal state to restore
        if (state matches tagged Tag_UnaryMap .* &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        // UnaryMap has no internal state to reset
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
        end
    endmethod
    
    method Bool active();
        return activityWire;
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
            activityWire <= True;
            dequeued.send();
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface
endmodule

// Simple compute_unary function for testing
function Tile test_compute_unary(Tile x, Opcode opc);
    case (opc) matches
        NEGATE_BF16: return negate_tile(x);
        ID: return x;
        default: return x;
    endcase
endfunction
