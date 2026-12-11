
import Types::*;
import Vector::*;
import Parameters::*;
import FIFOF::*;
import Configs::*;
import CommitIfc::*;
import Connectable::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_ACCUMLOGICALTILE 0
`define DEBUG_ACCUMLOGICALTILE_DISPLAY(args) (`DEBUG_ACCUMLOGICALTILE != 0 ? $display args : noAction)

interface AccumLogicalTile_IFC;
    interface RecvCommit#(ChannelMessageBits) recv_from_ext;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_to_ext;
    interface RecvCommit#(ChannelMessageBits) recv_from_pmu;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_to_pmu;

    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);

    method Bool all_outputs_end_token_dequeued();
endinterface

typedef enum {
    AccumLogicalTile_Fill,
    AccumLogicalTile_Accum,
    AccumLogicalTile_Drain
} AccumLogicalTileState deriving (Bits, FShow, Eq);

module mkAccumLogicalTile#(
    // Interface to ALU
`ifdef RTL_FREEZE
    function ActionValue#(Tile) compute_binary(Tile x, Tile y, Opcode opc),
`else
    function Tile compute_binary(Tile x, Tile y, Opcode opc),
`endif
    Bit#(4) stage_position
`ifdef RTL_FREEZE
    , Wire#(Bool) alu_requested
`endif
    ) (AccumLogicalTile_IFC);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    PulseWire reconfiguring <- mkPulseWire;
    Reg#(StopToken) rank <- mkReg(0);
    
    Reg#(Opcode) opc <- mkReg(ADD_BF16);

    Reg#(AccumLogicalTileState) state <- mkReg(AccumLogicalTile_Fill);
    Wire#(AccumLogicalTileState) next_state <- mkWire;
    // dfsim's local `ext_ended`: latched once recv_ext's End is seen (in Fill
    // or Accum phase), so Drain knows not to loop back to Fill and instead
    // waits for the PMU's own End echo before forwarding the real terminal
    // End to send_ext.
    Reg#(Bool) rg_ext_ended <- mkReg(False);

    Reg#(Bool) rg_end_ext[2] <- mkCReg(2, True);
    Reg#(Bool) rg_end_pmu[2] <- mkCReg(2, True);

    Wire#(Maybe#(ChannelMessage)) input_from_ext <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) input_from_pmu <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) output_to_ext <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) output_to_pmu <- mkDWire(tagged Invalid);

    Wire#(Bool) input_from_ext_used <- mkDWire(False);
    Wire#(Bool) input_from_pmu_used_a <- mkDWire(False);
    Wire#(Bool) input_from_pmu_used_b <- mkDWire(False);

`ifdef RTL_FREEZE
    rule request_arithmetic (!reconfiguring && configured == CONFIGURED && state == AccumLogicalTile_Accum);
        if (input_from_ext matches tagged Valid .a &&& a.body matches tagged Tag_Data {.ad,.as_,.al} &&& ad matches tagged Tag_Tile .x
            &&& input_from_pmu matches tagged Valid .b &&& b.body matches tagged Tag_Data {.bd,.bs,.bl} &&& bd matches tagged Tag_Tile .y)
            alu_requested <= True;
    endrule
`endif

    rule compute if (configured == CONFIGURED && !reconfiguring);
        if (input_from_ext matches tagged Valid .cur &&& state == AccumLogicalTile_Fill) begin
            if (cur.body matches tagged Tag_Data .inner_tuple) begin
                let data = tpl_1(inner_tuple); let st = tpl_2(inner_tuple); let t_st = tpl_3(inner_tuple);
                if (st >= rank) begin
                    next_state <= AccumLogicalTile_Drain;
                end else if (st == 2) begin
                    next_state <= AccumLogicalTile_Accum;
                end else begin
                    next_state <= AccumLogicalTile_Fill;
                end

                output_to_pmu <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple3(data, st, t_st), id: cur.id};
            end else if (cur.body matches tagged Tag_EndToken) begin
                // dfsim Fill: forward End to the PMU feedback loop, then wait
                // in Drain for the PMU's own End echo before telling our real
                // downstream (send_ext) we're done.
                next_state <= AccumLogicalTile_Drain;
                rg_ext_ended <= True;
                output_to_pmu <= tagged Valid ChannelMessage {body: tagged Tag_EndToken, id: cur.id};
            end
        end // accumulate
        else if (
            input_from_ext matches tagged Valid .cur &&&
            input_from_pmu matches tagged Valid .acc &&&
            state == AccumLogicalTile_Accum) begin
            if (cur.body matches tagged Tag_Data .cur_inner &&& acc.body matches tagged Tag_Data .acc_inner) begin
                `ifdef RTL_FREEZE
                let out <- compute_binary(tpl_1(cur_inner).Tag_Tile, tpl_1(acc_inner).Tag_Tile, opc);
`else
                let out = compute_binary(tpl_1(cur_inner).Tag_Tile, tpl_1(acc_inner).Tag_Tile, opc);
`endif

                let st = tpl_2(cur_inner);
                if (st >= rank) begin
                    next_state <= AccumLogicalTile_Drain;
                end else begin
                    next_state <= AccumLogicalTile_Accum;
                end

                output_to_pmu <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile out, st, tpl_3(cur_inner)), id: cur.id};
            end else if (cur.body matches tagged Tag_EndToken) begin
                // dfsim: recv_ext End in Accum phase arrives lockstep with
                // recv_pmu's own End; forward End onward to the PMU loop and
                // move to Drain to wait for its echo.
                next_state <= AccumLogicalTile_Drain;
                rg_ext_ended <= True;
                output_to_pmu <= tagged Valid ChannelMessage {body: tagged Tag_EndToken, id: cur.id};
            end
        end // drain
        else if (
            input_from_pmu matches tagged Valid .cur &&&
            state == AccumLogicalTile_Drain) begin
            if (cur.body matches tagged Tag_Data .cur_inner) begin
                let data = tpl_1(cur_inner); let st = tpl_2(cur_inner); let t_st = tpl_3(cur_inner);

                StopToken out_st;
                if (st >= rank) begin
                    out_st = st - rank + 2;
                end else begin
                    out_st = st;
                end

                if (st >= rank && !rg_ext_ended) begin
                    next_state <= AccumLogicalTile_Fill;
                end else begin
                    next_state <= AccumLogicalTile_Drain;
                end

                output_to_ext <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple3(data, out_st, t_st), id: cur.id};
            end else if (cur.body matches tagged Tag_EndToken) begin
                // dfsim: recv_pmu's End in Drain is the PMU's echo confirming
                // the feedback loop has drained; forward the real terminal
                // End to send_ext (our actual downstream).
                next_state <= AccumLogicalTile_Drain;
                output_to_ext <= tagged Valid ChannelMessage {body: tagged Tag_EndToken, id: cur.id};
            end
        end
    endrule

    rule update_state if (input_from_ext_used || input_from_pmu_used_a || input_from_pmu_used_b);
        state <= next_state;
    endrule
    
    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
        
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_AccumLogicalTile .x) begin
            rank <= x.rank; opc <= x.opc;
            state <= AccumLogicalTile_Fill;
            rg_ext_ended <= False;
            configured <= CONFIGURED;
            rg_end_ext[0] <= False;
            rg_end_pmu[0] <= False;
        end else begin 
            configured <= NOT_SELECTED;
            rg_end_ext[0] <= True;
            rg_end_pmu[0] <= True;
        end
    endmethod
    

    interface RecvCommit recv_from_ext;
        method Action datain(ChannelMessageBits msg_bits);
            input_from_ext <= tagged Valid unpack(msg_bits);
        endmethod

        method Bool accept();
            return input_from_ext_used;
        endmethod
    endinterface
    
    interface SendCommit send_to_ext;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_to_ext)) begin
                rg_end_ext[1] <= True;
            end
            if (output_to_ext matches tagged Valid .msg) begin
                input_from_pmu_used_a <= True;
            end 
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_to_ext);
        endmethod
    endinterface
    
    interface RecvCommit recv_from_pmu;
        method Action datain(ChannelMessageBits msg_bits);
            input_from_pmu <= tagged Valid unpack(msg_bits);
        endmethod

        method Bool accept();
            return input_from_pmu_used_a || input_from_pmu_used_b;
        endmethod
    endinterface
    
    interface SendCommit send_to_pmu;
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_to_pmu);
        endmethod

        method Action ack();
            if (maybe_channel_inner_stream_end(output_to_pmu)) begin
                rg_end_pmu[1] <= True;
            end
            if (output_to_pmu matches tagged Valid .msg) begin
                if (state == AccumLogicalTile_Fill) begin 
                    input_from_ext_used <= True;
                end else if (state == AccumLogicalTile_Accum) begin
                    input_from_pmu_used_b <= True;
                    input_from_ext_used <= True;
                end
            end 
        endmethod
    endinterface

    method Bool all_outputs_end_token_dequeued();
        return rg_end_ext[1] && rg_end_pmu[1];
    endmethod
endmodule
