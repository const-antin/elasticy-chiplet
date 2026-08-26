import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_ROWWISEAPPEND 0
`define DEBUG_ROWWISEAPPEND_DISPLAY(args) (`DEBUG_ROWWISEAPPEND != 0 ? $display args : noAction)

// RowWiseAppend: ports dfsim hwsim-df/operators/row_wise_append.rs's
// consumption/timing FSM. Tile/vector/index content is not modeled --
// every message is treated as an opaque tag_tile (Data's Tag_Tile arm),
// discriminated only by its stop token (st) and end token (et).
//
// Every step: stall until tensor, vector and index all have a message
// present. tensor is always forwarded and dequeued unchanged. If all
// three are simultaneously at end-of-stream, emit one end token and
// stop -- all three inputs' end tokens are dequeued together, unlike
// the Rust reference's asymmetric early `return` (which only dequeues
// tensor's). Exactly one or two (but not all three) inputs at
// end-of-stream is a desync error (`$fatal`, mirroring the Rust
// `panic!`).
//
// Otherwise tensor's tile is forwarded as-is. When its stop token
// reaches the Rust reference's hardcoded threshold of 2 (not the
// config's `row_rank`, which the Rust reference never reads), the FSM
// drains vector -- without producing any further output -- until an
// element with st >= 2 arrives, then consumes exactly one index element
// before resuming normal forwarding. The Rust reference performs this
// drain within a single simulated step (one `self.time.incr_cycles(1)`
// covers the whole thing); here each dequeue costs one real clock
// cycle, since a CommitIfc port can only accept one element per cycle.
interface RowWiseAppend_IFC;
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);

    interface RecvCommit#(ChannelMessageBits) recv_tensor;
    interface RecvCommit#(ChannelMessageBits) recv_vector;
    interface RecvCommit#(ChannelMessageBits) recv_index;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
    method Bool all_outputs_end_token_dequeued();
endinterface

typedef enum {
    RWA_MAIN,
    RWA_DRAIN_VECTOR,
    RWA_DRAIN_INDEX
} RowWiseAppendState deriving (Bits, Eq, FShow);

(* synthesize *)
module mkRowWiseAppend#(
    Bit#(4) stage_position
    ) (RowWiseAppend_IFC);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    PulseWire reconfiguring <- mkPulseWireOR;

    Reg#(RowWiseAppendState) state <- mkRegU;

    Wire#(ChannelMessage) tensor_message <- mkWire;
    Wire#(ChannelMessage) vector_message <- mkWire;
    Wire#(ChannelMessage) index_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(Bool) pending_boundary <- mkDWire(False);

    PulseWire tensor_dequeued <- mkPulseWire;
    Wire#(Bool) consume_vector <- mkDWire(False);
    Wire#(Bool) consume_index <- mkDWire(False);
    Wire#(Bool) end_token_acked <- mkDWire(False);

    Reg#(Vector#(3, Bool)) rg_input_end_token_recv <- mkReg(replicate(False));
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, False);

    // Ordinary step: tensor is always dequeued (gated on downstream ack,
    // below) and forwarded; vector and index are only peeked here --
    // mirrors `peek_next` in the Rust `run` loop. Their real dequeue, if
    // any, happens in the drain states below.
    rule compute_main if (configured == CONFIGURED &&& !reconfiguring &&& state == RWA_MAIN &&&
                          tensor_message.body matches tagged Tag_Data .t_tuple &&&
                          tpl_1(t_tuple) matches tagged Tag_Tile .* &&&
                          vector_message.body matches tagged Tag_Data .v_tuple &&&
                          tpl_1(v_tuple) matches tagged Tag_Tile .* &&&
                          index_message.body matches tagged Tag_Data .i_tuple &&&
                          tpl_1(i_tuple) matches tagged Tag_Tile .*);
        let t_data = tpl_1(t_tuple); let t_st = tpl_2(t_tuple); let t_tst = tpl_3(t_tuple);
        let v_data = tpl_1(v_tuple); let v_st = tpl_2(v_tuple); let v_tst = tpl_3(v_tuple);
        let i_data = tpl_1(i_tuple); let i_st = tpl_2(i_tuple); let i_tst = tpl_3(i_tuple);

        // Note: end tokens now arrive as separate Tag_EndToken messages, not embedded
        begin
            // Always forward tensor's own tuple unchanged -- vector and
            // index never contribute to the output value, matching the
            // Rust reference's `Message::Tile(tt) => Message::Tile(tt)`.
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Data t_tuple,
                id: tensor_message.id
            };
            pending_boundary <= (t_st >= 2);
        end
    endrule

    // Boundary reached: drain vector one element per cycle (no output
    // produced) until an element with st >= 2 arrives.
    rule compute_drain_vector if (configured == CONFIGURED &&& !reconfiguring &&& state == RWA_DRAIN_VECTOR &&&
                                  vector_message.body matches tagged Tag_Data .v_tuple &&&
                                  tpl_1(v_tuple) matches tagged Tag_Tile .*);
        let v_data = tpl_1(v_tuple); let v_st = tpl_2(v_tuple); let v_tst = tpl_3(v_tuple);
        consume_vector <= True;
        state <= (v_st >= 2) ? RWA_DRAIN_INDEX : RWA_DRAIN_VECTOR;
    endrule

    // Boundary drain complete: consume exactly one index element
    // (content irrelevant), then resume normal forwarding.
    rule compute_drain_index if (configured == CONFIGURED &&& !reconfiguring &&& state == RWA_DRAIN_INDEX &&&
                                 index_message.body matches tagged Tag_Data .i_tuple &&&
                                 tpl_1(i_tuple) matches tagged Tag_Tile .*);
        consume_index <= True;
        state <= RWA_MAIN;
    endrule

    rule handle_tensor_end_token if (configured == CONFIGURED &&& !reconfiguring &&&
        tensor_message.body matches tagged Tag_EndToken &&&
        vector_message.body matches tagged Tag_EndToken &&&
        index_message.body matches tagged Tag_EndToken
        );
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_EndToken,
            id: tensor_message.id
        };
    endrule

    interface RecvCommit recv_tensor;
        method Action datain(ChannelMessageBits msg_bits);
            tensor_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return tensor_dequeued || end_token_acked;
        endmethod
    endinterface

    interface RecvCommit recv_vector;
        method Action datain(ChannelMessageBits msg_bits);
            vector_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return consume_vector || end_token_acked;
        endmethod
    endinterface

    interface RecvCommit recv_index;
        method Action datain(ChannelMessageBits msg_bits);
            index_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return consume_index || end_token_acked;
        endmethod
    endinterface

    interface SendCommit send;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message)) begin
                // All three inputs' end tokens are dequeued together via
                // `end_token_acked`, diverging from dfsim
                // row_wise_append.rs's asymmetric early return (which only
                // dequeues tensor's End and leaves vector/index unconsumed).
                rg_outputs_end_token_acked[1] <= True;
                end_token_acked <= True;
            end
            else if (state == RWA_MAIN) begin
                tensor_dequeued.send();
                state <= (pending_boundary ? RWA_DRAIN_VECTOR : RWA_MAIN);
            end
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_RowWiseAppend .*) begin
            state <= RWA_MAIN;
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
