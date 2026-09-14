import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_FILTERLASTTILE 0
`define DEBUG_FILTERLASTTILE_DISPLAY(args) (`DEBUG_FILTERLASTTILE != 0 ? $display args : noAction)

// FilterLastTile: expands a scalar sequence-length n (carried as the input
// tile's payload) into n 2-bit routing tokens - the first n-1 are 2 (0b10,
// "not last"), the n-th is 1 (0b01, "last"). Mirrors dfsim
// hwsim-df/operators/filter_last_tile.rs. Non-Tile payloads (Ref/Scalar/
// EndToken-only) pass through unchanged. n == 0 is not modeled: no real
// graph drives a zero-length sequence into this op, and dfsim has no bound
// check either.
interface FilterLastTile_IFC;
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);

    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkFilterLastTile#(
    Bit#(4) stage_position
    ) (FilterLastTile_IFC);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    PulseWire reconfiguring <- mkPulseWireOR;

    // State (uninitialized here; reset by set_new_config, mirroring Reshape.bsv)
    Reg#(Bool) held <- mkRegU;
    Reg#(UInt#(32)) num_tokens <- mkRegU;
    Reg#(UInt#(32)) emit_idx <- mkRegU;
    Reg#(StopToken) trigger_st <- mkRegU;
    Reg#(TileSt) trigger_t_st <- mkRegU;
    // The triggering ChannelMessage's id, latched so held-replay cycles (which
    // have no fresh input - the trigger tile was already dequeued) don't need
    // to read the (unwritten-that-cycle) input_message wire for `id`.
    Reg#(GlobalPortID) trigger_id <- mkRegU;

    // Next-state wires, committed in ack() (Reshape.bsv-style staging)
    RWire#(Bool) next_held <- mkRWire();
    RWire#(UInt#(32)) next_num_tokens <- mkRWire();
    RWire#(UInt#(32)) next_emit_idx <- mkRWire();
    RWire#(StopToken) next_trigger_st <- mkRWire();
    RWire#(TileSt) next_trigger_t_st <- mkRWire();
    RWire#(GlobalPortID) next_trigger_id <- mkRWire();
    RWire#(Bool) next_dequeue_input <- mkRWire();

    Wire#(Bool) input_used <- mkDWire(False);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, False);

    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    function Tile encodeMarker(Bool is_last);
        return zeroExtend(is_last ? 2'b01 : 2'b10);
    endfunction

    rule compute if (configured == CONFIGURED &&& !reconfiguring);
        if (held) begin
            Bool is_last = (emit_idx + 1 == num_tokens);
            StopToken out_st = is_last ? trigger_st + 1 : 2;
            TileSt out_t_st = is_last ? trigger_t_st + 1 : 0;
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile encodeMarker(is_last), out_st, out_t_st),
                id: trigger_id
            };
            if (is_last) begin
                next_held.wset(False);
            end else begin
                next_emit_idx.wset(emit_idx + 1);
            end
        end else if (input_message.body matches tagged Tag_Data .inner_tuple) begin
            let data = tpl_1(inner_tuple);
            let st = tpl_2(inner_tuple);
            let t_st = tpl_3(inner_tuple);
            if (data matches tagged Tag_Tile .t) begin
                UInt#(32) n = unpack(truncate(t));
                Bool is_last0 = (n <= 1);
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Data tuple3(
                        tagged Tag_Tile encodeMarker(is_last0),
                        is_last0 ? st + 1 : 2,
                        is_last0 ? t_st + 1 : 0),
                    id: input_message.id
                };
                next_dequeue_input.wset(True);
                if (!is_last0) begin
                    next_held.wset(True);
                    next_num_tokens.wset(n);
                    next_emit_idx.wset(1);
                    next_trigger_st.wset(st);
                    next_trigger_t_st.wset(t_st);
                    next_trigger_id.wset(input_message.id);
                end
            end else begin
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Data inner_tuple,
                    id: input_message.id
                };
                next_dequeue_input.wset(True);
            end
        end else if (input_message.body matches tagged Tag_EndToken) begin
            // Only reachable when !held (the branch above takes priority),
            // i.e. once any in-flight replay has fully drained. dfsim only
            // ever looks at the next input after finishing the current
            // scalar's expansion, so End can't interleave with a replay in
            // flight; the unaccepted input simply stays presented on the
            // wire until we get here.
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_EndToken,
                id: input_message.id
            };
            next_dequeue_input.wset(True);
        end
    endrule

    interface RecvCommit recv;
        method Action datain(ChannelMessageBits msg_bits);
            input_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return input_used;
        endmethod
    endinterface

    interface SendCommit send;
        method Action ack();
            if (output_message matches tagged Valid .m &&& m.body matches tagged Tag_EndToken) begin
                rg_outputs_end_token_acked[1] <= True;
            end
            if (next_dequeue_input.wget() matches tagged Valid .v) input_used <= v;
            if (next_held.wget() matches tagged Valid .v) held <= v;
            if (next_num_tokens.wget() matches tagged Valid .v) num_tokens <= v;
            if (next_emit_idx.wget() matches tagged Valid .v) emit_idx <= v;
            if (next_trigger_st.wget() matches tagged Valid .v) trigger_st <= v;
            if (next_trigger_t_st.wget() matches tagged Valid .v) trigger_t_st <= v;
            if (next_trigger_id.wget() matches tagged Valid .v) trigger_id <= v;
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_FilterLastTile .x) begin
            held <= False;
            num_tokens <= 0;
            emit_idx <= 0;
            trigger_st <= 0;
            trigger_t_st <= 0;
            trigger_id <= unpack(0);
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
        end
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule
