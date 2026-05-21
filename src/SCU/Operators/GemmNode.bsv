
import Types::*;
import Vector::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Connectable::*;
import Configs::*;
import FShow::*;
import ConfigReg::*;

`include "DebugFlags.bsv"

`ifdef DEBUG_GEMMNODE
`define DEBUG_GEMMNODE_DISPLAY(args) $display args
`else
`define DEBUG_GEMMNODE_DISPLAY(args) if (False) $display args
`endif

interface GemmNode_IFC;
    interface RecvCommit#(ChannelMessageBits) recv_a;
    interface RecvCommit#(ChannelMessageBits) recv_b;
    interface RecvCommit#(ChannelMessageBits) recv_c;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_a;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_b;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_c;

    method Action set_new_config_raw(Maybe#(GemmNodeConfig) cfg);

    method Bool all_outputs_end_token_dequeued();
endinterface

module mkGemmNode#(
    function Tile compute_product(Tile a, Tile b),
    function Tile accumulate(Tile partial, Tile incoming),
    Bit#(4) stage_position
    ) (GemmNode_IFC);

    // Configurable parameters
    Reg#(UInt#(8)) num_weight_loads_reg <- mkReg(0);
    Reg#(UInt#(8)) size_reg <- mkReg(0);
    Reg#(Bool) is_left_reg <- mkReg(False);
    Reg#(Bool) is_top_reg <- mkReg(False);

    PulseWire reconfiguring <- mkPulseWire;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    Reg#(UInt#(8)) phase <- mkConfigReg(0);

    Reg#(Maybe#(Tile)) stored_weight <- mkConfigReg(tagged Invalid);

    // Weight prefetch buffer: circular buffer of depth 8.
    // Covers cascade latency so the node never stalls waiting for weight rotation.
    Integer weight_buf_depth = 8;
    Vector#(8, Reg#(Maybe#(Tile))) weight_buf <- replicateM(mkConfigReg(tagged Invalid));
    Reg#(UInt#(3)) wb_wr <- mkConfigReg(0);
    Reg#(UInt#(3)) wb_rd <- mkConfigReg(0);
    Reg#(UInt#(4)) wb_count[2] <- mkCReg(2, 0);

    // Activation input (DWire, presented by IC each cycle)
    Wire#(Maybe#(ChannelMessage)) input_a <- mkDWire(tagged Invalid);
    // Weight input (DWire, presented by IC each cycle)
    Wire#(Maybe#(ChannelMessage)) input_b <- mkDWire(tagged Invalid);
    // C input (partial sum from left column)
    Wire#(Maybe#(ChannelMessage)) input_c <- mkDWire(tagged Invalid);

    // Combinational outputs (DWires)
    Wire#(Maybe#(ChannelMessage)) output_a <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) output_b <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) output_c <- mkDWire(tagged Invalid);

    // Accept signals for A and C inputs
    Wire#(Bool) accept_a_wire <- mkDWire(False);
    Wire#(Bool) accept_c_wire <- mkDWire(False);

    // CReg-based ack tracking:
    //   port [0]: produce rule (compute) writes
    //   port [1]: interface ack methods write
    //   port [2]: accept rule reads + resets
    Reg#(Bool) a_has_been_dequeued[3] <- mkCReg(3, False);
    Reg#(Bool) c_has_been_dequeued[3] <- mkCReg(3, False);

    // B-channel loading counter (CReg):
    //   port [0]: load_weights rule (reset on store)
    //   port [1]: send_b.ack() (increment on passthrough ack)
    Reg#(UInt#(8)) load_weights_ctr[2] <- mkCReg(2, 0);

    // B input acceptance: fires from store (load_weights) or passthrough ack (send_b)
    PulseWire dequeue_b <- mkPulseWireOR;

    Reg#(Bool) rg_end_a[2] <- mkCReg(2, True);
    Reg#(Bool) rg_end_b[2] <- mkCReg(2, True);
    Reg#(Bool) rg_end_c[2] <- mkCReg(2, True);

    // ======== PRODUCE RULES ========

    rule load_weights if (
        !reconfiguring &&&
        configured == CONFIGURED &&&
        load_weights_ctr[0] < num_weight_loads_reg &&&
        input_b matches tagged Valid .b_msg
    );
        if (b_msg.body matches tagged Tag_Inner .inner_tuple) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            if (inner_data matches tagged Tag_Tile .b_tile) begin
                if (load_weights_ctr[0] + 1 < num_weight_loads_reg) begin
                    output_b <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(inner_data, st, inner_count + 1, end_token),
                        id: b_msg.id,
                        ctr: 0
                    };
                end else if (!isValid(stored_weight)) begin
                    stored_weight <= tagged Valid b_tile;
                    dequeue_b.send();
                    load_weights_ctr[0] <= 0;
                    if (end_token != 0) begin
                        rg_end_b[0] <= True;
                        `DEBUG_GEMMNODE_DISPLAY(("[%0t] GemmNode[%0d] ET: rg_end_b set True (weight store, et=%0d)", $time, stage_position, end_token));
                    end
                end else if (wb_count[0] < fromInteger(weight_buf_depth)) begin
                    weight_buf[wb_wr] <= tagged Valid b_tile;
                    wb_wr <= wb_wr + 1;
                    wb_count[0] <= wb_count[0] + 1;
                    dequeue_b.send();
                    load_weights_ctr[0] <= 0;
                    if (end_token != 0) begin
                        rg_end_b[0] <= True;
                        `DEBUG_GEMMNODE_DISPLAY(("[%0t] GemmNode[%0d] ET: rg_end_b set True (weight buf, et=%0d)", $time, stage_position, end_token));
                    end
                end else if (rg_end_c[0]) begin
                    // Computation done, drain excess weights to clear backpressure
                    dequeue_b.send();
                    load_weights_ctr[0] <= 0;
                    if (end_token != 0) begin
                        rg_end_b[0] <= True;
                        `DEBUG_GEMMNODE_DISPLAY(("[%0t] GemmNode[%0d] ET: rg_end_b set True (drain, et=%0d)", $time, stage_position, end_token));
                    end
                end
            end
        end
    endrule

    rule compute if (
        !reconfiguring &&&
        configured == CONFIGURED &&&
        stored_weight matches tagged Valid .sw_tile &&&
        isValid(input_a) &&&
        (is_left_reg || isValid(input_c))
    );
        let cur_a = input_a.Valid;
        if (cur_a.body matches tagged Tag_Inner .inner_tuple_a) begin
            let {a_data, a_st, a_inner_count, a_end_token} = inner_tuple_a;
            if (a_data matches tagged Tag_Tile .a_tile) begin
                let pres = compute_product(a_tile, sw_tile);

                if (is_left_reg) begin
                    if (!c_has_been_dequeued[0]) begin
                        output_c <= tagged Valid ChannelMessage {
                            body: tagged Tag_Inner tuple4(tagged Tag_Tile pres, a_st, a_inner_count + 1, a_end_token),
                            id: cur_a.id,
                            ctr: 0
                        };
                    end
                end else if (input_c matches tagged Valid .c_msg &&&
                             c_msg.body matches tagged Tag_Inner .inner_tuple_c) begin
                    let {c_data, c_st, c_inner_count, c_end_token} = inner_tuple_c;
                    if (c_data matches tagged Tag_Tile .c_tile) begin
                        let out_tile = accumulate(pres, c_tile);
                        if (!c_has_been_dequeued[0])
                            output_c <= tagged Valid ChannelMessage {
                                body: tagged Tag_Inner tuple4(tagged Tag_Tile out_tile, c_st, c_inner_count + 1, c_end_token),
                                id: c_msg.id,
                                ctr: 0
                            };
                    end
                end

                if (!is_top_reg && !a_has_been_dequeued[0]) begin
                    output_a <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(a_data, a_st, a_inner_count + 1, a_end_token),
                        id: cur_a.id,
                        ctr: cur_a.ctr
                    };
                end else begin
                    a_has_been_dequeued[0] <= True;
                end
            end
        end
    endrule

    // ======== ACCEPT RULE ========

    rule accept if (!reconfiguring &&& configured == CONFIGURED);
        if (a_has_been_dequeued[2] && c_has_been_dequeued[2]) begin
            accept_a_wire <= True;
            if (!is_left_reg) accept_c_wire <= True;

            if (phase + 1 >= size_reg) begin
                if (wb_count[1] > 0 &&& weight_buf[wb_rd] matches tagged Valid .wb_tile) begin
                    stored_weight <= tagged Valid wb_tile;
                    weight_buf[wb_rd] <= tagged Invalid;
                    wb_rd <= wb_rd + 1;
                    wb_count[1] <= wb_count[1] - 1;
                end else if (wb_count[1] == 0) begin
                    stored_weight <= tagged Invalid;
                end
                // else: count > 0 but entry not yet visible (ConfigReg race) — wait 1 cycle
                phase <= 0;
            end else begin
                phase <= phase + 1;
            end

            a_has_been_dequeued[2] <= False;
            c_has_been_dequeued[2] <= False;
        end
    endrule

    // ---- Configuration methods ----
    method Action set_new_config_raw(Maybe#(GemmNodeConfig) cfg);
        reconfiguring.send();

        if (cfg matches tagged Valid .x) begin
            num_weight_loads_reg <= x.num_weight_loads;
            size_reg <= x.size;
            is_left_reg <= x.is_left;
            is_top_reg <= x.is_top;
            phase <= 0;
            stored_weight <= tagged Invalid;
            for (Integer i = 0; i < 8; i = i + 1)
                weight_buf[i] <= tagged Invalid;
            wb_wr <= 0;
            wb_rd <= 0;
            wb_count[0] <= 0;
            load_weights_ctr[0] <= 0;
            a_has_been_dequeued[0] <= False;
            c_has_been_dequeued[0] <= False;
            configured <= CONFIGURED;
            rg_end_a[0] <= x.is_top;
            rg_end_b[0] <= x.num_weight_loads == 1;
            rg_end_c[0] <= False;
        end else begin
            configured <= NOT_SELECTED;
            rg_end_a[0] <= True;
            rg_end_b[0] <= True;
            rg_end_c[0] <= True;
        end
    endmethod


    method Bool all_outputs_end_token_dequeued();
        Bool b_done = is_top_reg ? rg_end_b[1] : rg_end_a[1];
        return (rg_end_a[1] && b_done && rg_end_c[1]);
    endmethod

    // ---- CommitIfc interfaces ----
    interface RecvCommit recv_a;
        method Action datain(ChannelMessageBits msg_bits);
            input_a <= tagged Valid unpack(msg_bits);
        endmethod
        method Bool accept();
            return accept_a_wire;
        endmethod
    endinterface

    interface RecvCommit recv_b;
        method Action datain(ChannelMessageBits msg_bits);
            input_b <= tagged Valid unpack(msg_bits);
        endmethod
        method Bool accept();
            return dequeue_b;
        endmethod
    endinterface

    interface RecvCommit recv_c;
        method Action datain(ChannelMessageBits msg_bits);
            input_c <= tagged Valid unpack(msg_bits);
        endmethod
        method Bool accept();
            return accept_c_wire;
        endmethod
    endinterface

    interface SendCommit send_a;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_a)) begin
                rg_end_a[1] <= True;
                `DEBUG_GEMMNODE_DISPLAY(("[%0t] GemmNode[%0d] ET: rg_end_a set True", $time, stage_position));
            end
            a_has_been_dequeued[1] <= True;
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_a);
        endmethod
    endinterface

    interface SendCommit send_b;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_b)) begin
                rg_end_b[1] <= True;
                `DEBUG_GEMMNODE_DISPLAY(("[%0t] GemmNode[%0d] ET: rg_end_b set True (via ack)", $time, stage_position));
            end
            dequeue_b.send();
            load_weights_ctr[1] <= load_weights_ctr[1] + 1;
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_b);
        endmethod
    endinterface

    interface SendCommit send_c;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_c)) begin
                rg_end_c[1] <= True;
                `DEBUG_GEMMNODE_DISPLAY(("[%0t] GemmNode[%0d] ET: rg_end_c set True", $time, stage_position));
            end
            c_has_been_dequeued[1] <= True;
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_c);
        endmethod
    endinterface

endmodule
