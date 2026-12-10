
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
`ifdef RTL_FREEZE
    function ActionValue#(Tile) compute_binary(Tile x, Tile y, Opcode opc),
`else
    function Tile compute_binary(Tile x, Tile y, Opcode opc),
`endif
    Bit#(4) stage_position
`ifdef RTL_FREEZE
    , Wire#(Bool) alu_requested
`endif
    ) (Accum_IFC);

    PulseWire reconfiguring <- mkPulseWire;

    Reg#(StopToken) rank <- mkReg(0);
    Reg#(Bool) retile_mode <- mkReg(False);
    Reg#(UInt#(TAdd#(TLog#(TILE_SIZE), 1))) col_ptr <- mkReg(0);
    Wire#(UInt#(TAdd#(TLog#(TILE_SIZE), 1))) next_col_ptr <- mkDWire(0);
    Reg#(Opcode) opc <- mkReg(ADD_BF16);
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    
    Reg#(Maybe#(Tile)) acc <- mkReg(tagged Invalid);
    Wire#(Maybe#(Tile)) next_acc <- mkWire;

    PulseWire input_used <- mkPulseWireOR;

    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(Bool) flushing_before_end <- mkDWire(False);
    Reg#(Bool) rg_pending_end_token <- mkReg(False);
    Reg#(GlobalPortID) rg_pending_end_id <- mkRegU;
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

`ifdef RTL_FREEZE
    rule request_arithmetic (!reconfiguring && configured == CONFIGURED && !rg_pending_end_token && !retile_mode && isValid(acc));
        if (input_message.body matches tagged Tag_Data {.d,.st,.lt} &&& d matches tagged Tag_Tile .t)
            alu_requested <= True;
    endrule
`endif

    rule run_accum if (!reconfiguring &&& configured == CONFIGURED &&& !rg_pending_end_token);
        // Only operate on our selected input port)
        if (input_message.body matches tagged Tag_Data .inner_tuple) begin
            // If accumulator is invalid, start new accumulation
            let in_tile = tpl_1(inner_tuple).Tag_Tile;
            Tile new_acc = ?;
            if (retile_mode) begin
                UInt#(32) shift_bits = fromInteger(valueOf(SizeOf#(Scalar)) * valueOf(TILE_SIZE)) * zeroExtend(col_ptr);
                new_acc = fromMaybe(0, acc) | ((in_tile & ((1 << (valueOf(SizeOf#(Scalar))*valueOf(TILE_SIZE))) - 1)) << shift_bits);
            end else if (isValid(acc)) begin
`ifdef RTL_FREEZE
                let computed <- compute_binary(acc.Valid, in_tile, opc);
                new_acc = computed;
`else
                new_acc = compute_binary(acc.Valid, in_tile, opc);
`endif
            end else begin
                new_acc = in_tile;
            end

            // If the stage counter >= rank, produce output and clear accumulator
            if (tpl_2(inner_tuple) >= rank || (retile_mode && col_ptr + 1 == fromInteger(valueOf(TILE_SIZE)))) begin
                // Physical capacity can close a retile group before a logical
                // rank boundary; it must not wrap subtraction into a high stop.
                let out_rank = tpl_2(inner_tuple) >= rank ? tpl_2(inner_tuple) - rank : 0;
                // t_st passes through from the drain-triggering flit; any
                // logical-level decrement happens in the PMU bufferize
                // (accum_reduces_t_st_level), mirroring dfsim accum.rs.
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Data tuple3(tagged Tag_Tile new_acc, out_rank, tpl_3(inner_tuple)),
                    id: input_message.id
                };
                next_acc <= tagged Invalid;
                next_col_ptr <= 0;
            end else begin
                next_acc <= tagged Valid new_acc;
                if (retile_mode) next_col_ptr <= col_ptr + 1;
                input_used.send();
            end
        end else if (input_message.body matches tagged Tag_EndToken) begin
            if (isValid(acc) && !retile_mode) begin
                // Emit remaining accumulated state before end token
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Data tuple3(tagged Tag_Tile acc.Valid, rank, 0),
                    id: input_message.id
                };
                next_acc <= tagged Invalid;
                flushing_before_end <= True;
            end else begin
                next_acc <= tagged Invalid;
                next_col_ptr <= 0;
                // No pending arithmetic state, just forward end token
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_EndToken,
                    id: input_message.id
                };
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
        col_ptr <= next_col_ptr;
    endrule

    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
        col_ptr <= 0;
        acc <= tagged Invalid;
        
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Accum .x) begin
            rank <= x.rank; opc <= x.opc;
            retile_mode <= False;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
            rg_pending_end_token <= False;
        end else if (new_config matches tagged Valid .v &&& v matches tagged Tag_AccumRetile .x) begin
            rank <= x.rank;
            retile_mode <= True;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
            rg_pending_end_token <= False;
        end else begin
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
            rg_pending_end_token <= False;
        end 
    endmethod 


    interface SendCommit send;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
                rg_pending_end_token <= False;
            end else if (flushing_before_end) begin
                rg_pending_end_token <= True;
                rg_pending_end_id <= input_message.id;
            end
            if (!rg_pending_end_token) input_used.send();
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
