import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_COLWISEAPPEND
`define DEBUG_COLWISEAPPEND_DISPLAY(args) $display args
`else
`define DEBUG_COLWISEAPPEND_DISPLAY(args) if (False) $display args
`endif

// ColWiseAppend: ports dfsim hwsim-df/operators/col_wise_append.rs's
// consumption/timing FSM -- structurally identical to RowWiseAppend's
// (the Rust references for both operators are the same code). Tile/
// vector/index content is not modeled -- every message is treated as an
// opaque tag_tile (Data's Tag_Tile arm), discriminated only by its stop
// token (st) and end token (et).
//
// Every step: stall until tensor, vector and index all have a message
// present. tensor is always forwarded and dequeued unchanged. If all
// three are simultaneously at end-of-stream, emit one end token and
// stop -- only tensor's end token is dequeued; vector's and index's are
// left un-consumed, matching the Rust reference's asymmetric early
// `return`. Exactly one or two (but not all three) inputs at
// end-of-stream is a desync error (`$fatal`, mirroring the Rust
// `panic!`).
//
// Otherwise tensor's tile is forwarded as-is. When its stop token
// reaches the Rust reference's hardcoded threshold of 2 (not the
// config's `num_cols`, which the Rust reference never reads), the FSM
// drains vector -- without producing any further output -- until an
// element with st >= 2 arrives, then consumes exactly one index element
// before resuming normal forwarding. The Rust reference performs this
// drain within a single simulated step (one `self.time.incr_cycles(1)`
// covers the whole thing); here each dequeue costs one real clock
// cycle, since a CommitIfc port can only accept one element per cycle.
interface ColWiseAppend_IFC;
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);

    interface RecvCommit#(ChannelMessageBits) recv_tensor;
    interface RecvCommit#(ChannelMessageBits) recv_vector;
    interface RecvCommit#(ChannelMessageBits) recv_index;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
    method Bool all_outputs_end_token_dequeued();
endinterface

typedef enum {
    CWA_MAIN,
    CWA_DRAIN_VECTOR,
    CWA_DRAIN_INDEX
} ColWiseAppendState deriving (Bits, Eq, FShow);

(* synthesize *)
module mkColWiseAppend#(
    Bit#(4) stage_position
    ) (ColWiseAppend_IFC);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    PulseWire reconfiguring <- mkPulseWireOR;

    Reg#(ColWiseAppendState) state <- mkRegU;

    Wire#(ChannelMessage) tensor_message <- mkWire;
    Wire#(ChannelMessage) vector_message <- mkWire;
    Wire#(ChannelMessage) index_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(Bool) pending_boundary <- mkDWire(False);

    PulseWire tensor_dequeued <- mkPulseWire;
    Wire#(Bool) consume_vector <- mkDWire(False);
    Wire#(Bool) consume_index <- mkDWire(False);

    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, False);

    // Ordinary step: tensor is always dequeued (gated on downstream ack,
    // below) and forwarded; vector and index are only peeked here --
    // mirrors `peek_next` in the Rust `run` loop. Their real dequeue, if
    // any, happens in the drain states below.
    rule compute_main if (configured == CONFIGURED &&& !reconfiguring &&& state == CWA_MAIN &&&
                          tensor_message.body matches tagged Tag_Inner .t_tuple &&&
                          tpl_1(t_tuple) matches tagged Tag_Tile .* &&&
                          vector_message.body matches tagged Tag_Inner .v_tuple &&&
                          tpl_1(v_tuple) matches tagged Tag_Tile .* &&&
                          index_message.body matches tagged Tag_Inner .i_tuple &&&
                          tpl_1(i_tuple) matches tagged Tag_Tile .*);
        let {t_data, t_st, t_et, t_tst} = t_tuple;
        let {v_data, v_st, v_et, v_tst} = v_tuple;
        let {i_data, i_st, i_et, i_tst} = i_tuple;

        Bool all_end = (t_et == 1) && (v_et == 1) && (i_et == 1);
        Bool any_end = (t_et == 1) || (v_et == 1) || (i_et == 1);

        if (any_end && !all_end) begin
            `DEBUG_COLWISEAPPEND_DISPLAY(("ERROR: ColWiseAppend streams desynchronised at End"));
            $fatal(-1);
        end else begin
            // Always forward tensor's own tuple unchanged -- vector and
            // index never contribute to the output value, matching the
            // Rust reference's `Message::Tile(tt) => Message::Tile(tt)`.
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner t_tuple,
                id: tensor_message.id
            };
            pending_boundary <= (!all_end && (t_st >= 2));
        end
    endrule

    // Boundary reached: drain vector one element per cycle (no output
    // produced) until an element with st >= 2 arrives.
    rule compute_drain_vector if (configured == CONFIGURED &&& !reconfiguring &&& state == CWA_DRAIN_VECTOR &&&
                                  vector_message.body matches tagged Tag_Inner .v_tuple &&&
                                  tpl_1(v_tuple) matches tagged Tag_Tile .*);
        let {v_data, v_st, v_et, v_tst} = v_tuple;
        if (v_et == 1) begin
            `DEBUG_COLWISEAPPEND_DISPLAY(("ERROR: ColWiseAppend vector stream ended before tensor"));
            $fatal(-1);
        end else begin
            consume_vector <= True;
            state <= (v_st >= 2) ? CWA_DRAIN_INDEX : CWA_DRAIN_VECTOR;
        end
    endrule

    // Boundary drain complete: consume exactly one index element
    // (content irrelevant), then resume normal forwarding.
    rule compute_drain_index if (configured == CONFIGURED &&& !reconfiguring &&& state == CWA_DRAIN_INDEX &&&
                                 index_message.body matches tagged Tag_Inner .i_tuple &&&
                                 tpl_1(i_tuple) matches tagged Tag_Tile .*);
        consume_index <= True;
        state <= CWA_MAIN;
    endrule

    interface RecvCommit recv_tensor;
        method Action datain(ChannelMessageBits msg_bits);
            tensor_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return tensor_dequeued;
        endmethod
    endinterface

    interface RecvCommit recv_vector;
        method Action datain(ChannelMessageBits msg_bits);
            vector_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return consume_vector;
        endmethod
    endinterface

    interface RecvCommit recv_index;
        method Action datain(ChannelMessageBits msg_bits);
            index_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return consume_index;
        endmethod
    endinterface

    interface SendCommit send;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message)) rg_outputs_end_token_acked[1] <= True;
            if (state == CWA_MAIN) begin
                tensor_dequeued.send();
                state <= (pending_boundary ? CWA_DRAIN_VECTOR : CWA_MAIN);
            end
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_ColWiseAppend .*) begin
            state <= CWA_MAIN;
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
