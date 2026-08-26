
import Types::*;
import Vector::*;
import Parameters::*;
import FIFOF::*;
import Configs::*;
import CommitIfc::*;
import StmtFSM::*;
import Connectable::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_ACCUM 0
`define DEBUG_ACCUM_DISPLAY(args) (`DEBUG_ACCUM != 0 ? $display args : noAction)

interface Accum_IFC;
    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;

    method Bool all_outputs_end_token_dequeued();

    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
endinterface

module mkAccum#(
    function Tile compute_binary(Tile x, Tile y, Opcode opc),
    Bit#(4) stage_position
    ) (Accum_IFC);

    PulseWire reconfiguring <- mkPulseWire;

    Reg#(StopToken) rank <- mkReg(0);
    Reg#(Opcode) opc <- mkReg(ADD_BF16);
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    
    Reg#(Maybe#(Tile)) acc <- mkReg(tagged Invalid);
    Wire#(Maybe#(Tile)) next_acc <- mkWire;

    PulseWire input_used <- mkPulseWireOR;

    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Reg#(Bool) rg_input_end_token_recv <- mkReg(False);
    Reg#(Bool) rg_pending_end_token <- mkReg(False);
    Reg#(GlobalPortID) rg_pending_end_id <- mkRegU;
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    rule run_accum if (!reconfiguring &&& configured == CONFIGURED);
        // Only operate on our selected input port)
        if (input_message.body matches tagged Tag_Data .inner_tuple) begin
            // If accumulator is invalid, start new accumulation
            let in_tile = tpl_1(inner_tuple).Tag_Tile;
            Tile new_acc = ?;
            if (isValid(acc)) begin
                new_acc = compute_binary(acc.Valid, in_tile, opc);
            end else begin
                new_acc = in_tile;
            end

            // If the stage counter >= rank, produce output and clear accumulator
            if (tpl_2(inner_tuple) >= rank) begin
                let out_rank = tpl_2(inner_tuple) - rank;
                // t_st passes through from the drain-triggering flit; any
                // logical-level decrement happens in the PMU bufferize
                // (accum_reduces_t_st_level), mirroring dfsim accum.rs.
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Data tuple3(tagged Tag_Tile new_acc, out_rank, tpl_3(inner_tuple)),
                    id: input_message.id
                };
                next_acc <= tagged Invalid;
            end else begin
                next_acc <= tagged Valid new_acc;
                input_used.send();
            end
        end else if (input_message.body matches tagged Tag_EndToken) begin
            if (isValid(acc)) begin
                // Emit remaining accumulated state before end token
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Data tuple3(tagged Tag_Tile acc.Valid, rank, 0),
                    id: input_message.id
                };
                next_acc <= tagged Invalid;
                rg_pending_end_token <= True;
                rg_pending_end_id <= input_message.id;
            end else begin
                // No pending state, just forward end token
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_EndToken,
                    id: input_message.id
                };
                rg_input_end_token_recv <= True;
            end
        end
    endrule

    // Holds the trailing Tag_EndToken stable on the output wire every cycle
    // (using the id latched when we entered this state, since the
    // triggering input is long gone by now -- reading input_message here
    // would depend on it being freshly re-driven, which it won't be once
    // upstream's End was already accepted) until SendCommit.ack() actually
    // consumes it; only then does ack() clear rg_pending_end_token below.
    rule emit_pending_end_token if (!reconfiguring &&& configured == CONFIGURED &&& rg_pending_end_token);
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_EndToken,
            id: rg_pending_end_id
        };
    endrule
    
    rule update_acc if (input_used);
        acc <= next_acc;
    endrule

    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
        
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Accum .x) begin
            rank <= x.rank; opc <= x.opc;
            acc <= tagged Invalid;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
            rg_pending_end_token <= False;
            rg_input_end_token_recv <= False;
        end else begin
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
            rg_pending_end_token <= False;
            rg_input_end_token_recv <= False;
        end 
    endmethod 


    interface SendCommit send;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
                rg_pending_end_token <= False;
                rg_input_end_token_recv <= True;
            end
            input_used.send();
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface
    
    interface RecvCommit recv;
        method Action datain(ChannelMessageBits msg_bits);
            input_message <= unpack(msg_bits);
        endmethod

        method Bool accept();
            return input_used;
        endmethod
    endinterface

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule

function Tile addBF16(Tile x, Tile y, Opcode opc);
    return add_tile(x, y);
endfunction
