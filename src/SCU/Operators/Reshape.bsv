import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;

`ifdef DEBUG_RESHAPE
`define DEBUG_RESHAPE_DISPLAY(args) $display args
`else
`define DEBUG_RESHAPE_DISPLAY(args) if (False) $display args
`endif

// ============================================================================
// Non-Tiled Reshape
// ============================================================================
//
// split_dim == 0: Splits the innermost dimension into chunks of chunk_size.
//   - Val elements are counted; a stop token (level 1) is inserted at each
//     chunk boundary.
//   - When a stop token arrives before the chunk is full, the remaining
//     positions are padded with pad_value and the stop is promoted by one level.
//
// split_dim > 0: Counts stop tokens at level >= split_dim. When chunk_size
//   stops have been seen, the triggering stop is promoted by one level.

interface Reshape_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();

    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
endinterface

(* synthesize *)
module mkReshape#(
    Bit#(4) stage_position
    ) (Reshape_IFC);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    PulseWire reconfiguring <- mkPulseWireOR;

    // Config
    Reg#(UInt#(8)) split_dim <- mkRegU;
    Reg#(UInt#(16)) chunk_size <- mkRegU;
    Reg#(Maybe#(Scalar)) pad_value <- mkRegU;

    // State
    Reg#(UInt#(16)) counter <- mkRegU;
    Reg#(Bool) is_padding <- mkRegU;
    Reg#(UInt#(16)) pad_remaining <- mkRegU;
    Reg#(StopToken) held_stop <- mkRegU;
    Reg#(EndToken) held_end_token <- mkRegU;

    // Next-state wires
    RWire#(UInt#(16)) next_counter <- mkRWire();
    RWire#(Bool) next_is_padding <- mkRWire();
    RWire#(UInt#(16)) next_pad_remaining <- mkRWire();
    RWire#(StopToken) next_held_stop <- mkRWire();
    RWire#(EndToken) next_held_end_token <- mkRWire();
    RWire#(Bool) next_dequeue_input <- mkRWire();

    Wire#(Bool) activityWire <- mkDWire(False);
    Wire#(Bool) input_used <- mkDWire(False);

    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    rule compute if (configured == CONFIGURED &&& !reconfiguring &&&
                     input_message.body matches tagged Tag_Inner {.inner_data, .st, .inner_count, .et});

        if (split_dim == 0) begin
            if (is_padding) begin
                // Emit pad values until the chunk is filled
                if (pad_value matches tagged Valid .pv) begin
                    Data pad_data = tagged Tag_Tile scalar_to_tile(pv);
                    if (pad_remaining == 1) begin
                        // Last pad: attach the promoted stop and preserved end token
                        output_message <= tagged Valid ChannelMessage {
                            body: tagged Tag_Inner tuple4(pad_data, held_stop, inner_count + 1, held_end_token),
                            id: input_message.id
                        };
                        next_dequeue_input.wset(True);
                        next_is_padding.wset(False);
                        next_pad_remaining.wset(0);
                    end else begin
                        output_message <= tagged Valid ChannelMessage {
                            body: tagged Tag_Inner tuple4(pad_data, 0, inner_count + 1, 0),
                            id: input_message.id
                        };
                        next_pad_remaining.wset(pad_remaining - 1);
                    end
                end
            end else begin
                let new_counter = counter + 1;

                if (st == 0 && et == 0) begin
                    // Val(x): count and insert chunk-boundary stop when full
                    if (new_counter == chunk_size) begin
                        output_message <= tagged Valid ChannelMessage {
                            body: tagged Tag_Inner tuple4(inner_data, 1, inner_count + 1, 0),
                            id: input_message.id
                        };
                        next_counter.wset(0);
                    end else begin
                        output_message <= tagged Valid ChannelMessage {
                            body: tagged Tag_Inner tuple4(inner_data, 0, inner_count + 1, 0),
                            id: input_message.id
                        };
                        next_counter.wset(new_counter);
                    end
                    next_dequeue_input.wset(True);
                end else begin
                    // ValStop(x, st) or end-of-stream: count, promote or pad
                    if (new_counter == chunk_size) begin
                        // Chunk exactly full: promote the stop by one level
                        output_message <= tagged Valid ChannelMessage {
                            body: tagged Tag_Inner tuple4(inner_data, st + 1, inner_count + 1, et),
                            id: input_message.id
                        };
                        next_counter.wset(0);
                        next_dequeue_input.wset(True);
                    end else begin
                        // Chunk not full: strip stop, output data, then pad
                        output_message <= tagged Valid ChannelMessage {
                            body: tagged Tag_Inner tuple4(inner_data, 0, inner_count + 1, 0),
                            id: input_message.id
                        };
                        next_is_padding.wset(True);
                        next_pad_remaining.wset(chunk_size - new_counter);
                        next_held_stop.wset(st + 1);
                        next_held_end_token.wset(et);
                        next_counter.wset(0);
                        // Input held (not consumed) until padding completes
                    end
                end
            end
        end else begin
            // split_dim > 0: count stops at or above split_dim, promote at chunk boundary
            if (st == 0) begin
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(inner_data, 0, inner_count + 1, et),
                    id: input_message.id
                };
            end else begin
                StopToken split_dim_st = unpack(resize(pack(split_dim)));
                if (st >= split_dim_st) begin
                    let new_counter = counter + 1;
                    if (new_counter == chunk_size) begin
                        output_message <= tagged Valid ChannelMessage {
                            body: tagged Tag_Inner tuple4(inner_data, st + 1, inner_count + 1, et),
                            id: input_message.id
                        };
                        next_counter.wset(0);
                    end else begin
                        output_message <= tagged Valid ChannelMessage {
                            body: tagged Tag_Inner tuple4(inner_data, st, inner_count + 1, et),
                            id: input_message.id
                        };
                        next_counter.wset(new_counter);
                    end
                end else begin
                    output_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(inner_data, st, inner_count + 1, et),
                        id: input_message.id
                    };
                end
            end
            next_dequeue_input.wset(True);
        end
    endrule

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Reshape .x) begin
            split_dim <= x.split_dim;
            chunk_size <= x.chunk_size;
            pad_value <= x.pad_value;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin
            configured <= NOT_SELECTED;
        end

        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_Reshape ReshapeState {
                counter: counter,
                padding: is_padding,
                pad_remaining: pad_remaining,
                held_stop: held_stop,
                held_end_token: held_end_token
            };
        end
        return state;
    endmethod

    method Action set_state(ReconfigurableMetaUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_Reshape .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            counter <= s.counter;
            is_padding <= s.padding;
            pad_remaining <= s.pad_remaining;
            held_stop <= s.held_stop;
            held_end_token <= s.held_end_token;
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            counter <= 0;
            is_padding <= False;
            pad_remaining <= 0;
            held_stop <= 0;
            held_end_token <= 0;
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
            return input_used;
        endmethod
    endinterface

    interface SendCommit send;
        method Action ack();
            activityWire <= True;

            if (next_dequeue_input.wget() matches tagged Valid .v) begin
                input_used <= v;
            end
            if (next_counter.wget() matches tagged Valid .v) begin
                counter <= v;
            end
            if (next_is_padding.wget() matches tagged Valid .v) begin
                is_padding <= v;
            end
            if (next_pad_remaining.wget() matches tagged Valid .v) begin
                pad_remaining <= v;
            end
            if (next_held_stop.wget() matches tagged Valid .v) begin
                held_stop <= v;
            end
            if (next_held_end_token.wget() matches tagged Valid .v) begin
                held_end_token <= v;
            end
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface
endmodule