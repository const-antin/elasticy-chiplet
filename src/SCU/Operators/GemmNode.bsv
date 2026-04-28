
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

`define DEBUG_GEMMNODE 1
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

    // Phase = compute count (UInt#(8)), reset to 0 after drain
    Reg#(UInt#(8)) phase <- mkConfigReg(0);

    // Stored weight: ConfigReg avoids CReg port scheduling edges
    // that would create cycles through RL_apply_state/reconfiguring.
    Reg#(Maybe#(Tile)) stored_weight <- mkConfigReg(tagged Invalid);

    // Weight prefetch buffer: circular buffer of depth 4.
    // Replaces the single next_weight register to absorb interconnect latency.
    // ConfigReg avoids CReg scheduling cycles with enqueue_outputs.
    Integer weight_buf_depth = 4;
    Vector#(4, Reg#(Maybe#(Tile))) weight_buf <- replicateM(mkConfigReg(tagged Invalid));
    Reg#(UInt#(2)) wb_wr <- mkConfigReg(0);
    Reg#(UInt#(2)) wb_rd <- mkConfigReg(0);
    // CReg: port [0] for load_weights (increment), port [1] for accept (decrement)
    Reg#(UInt#(3)) wb_count[2] <- mkCReg(2, 0);

    // Input wires
    Wire#(ChannelMessage) input_a <- mkWire;
    Wire#(Maybe#(ChannelMessage)) input_b <- mkDWire(tagged Invalid);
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
    Wire#(Bool) do_dequeue_b_wire <- mkDWire(False);

    Reg#(Bool) rg_end_a[2] <- mkCReg(2, True);
    Reg#(Bool) rg_end_b[2] <- mkCReg(2, True);
    Reg#(Bool) rg_end_c[2] <- mkCReg(2, True);

    // ======== PRODUCE RULES ========

    rule load_weights if (
        !reconfiguring &&&
        configured == CONFIGURED &&&
        load_weights_ctr[0] < num_weight_loads_reg
    );
        if (input_b matches tagged Valid .b_msg &&&
            b_msg.body matches tagged Tag_Inner .inner_tuple) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            if (inner_data matches tagged Tag_Tile .b_tile) begin
                if (load_weights_ctr[0] + 1 < num_weight_loads_reg) begin
                    output_b <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(inner_data, st, inner_count + 1, end_token),
                        id: b_msg.id,
                        ctr: 0
                    };
                    // `DEBUG_GEMMNODE_DISPLAY(("GemmNode[%0d]: loading PASSTHROUGH cur=%0d tile=%0h st=%0d", stage_position, load_weights_ctr[0], b_tile, st));
                end else if (!isValid(stored_weight)) begin
                    stored_weight <= tagged Valid b_tile;
                    dequeue_b.send();
                    load_weights_ctr[0] <= 0;
                    if (end_token != 0)
                        rg_end_b[0] <= True;
                end else if (wb_count[0] < fromInteger(weight_buf_depth)) begin
                    weight_buf[wb_wr] <= tagged Valid b_tile;
                    wb_wr <= wb_wr + 1;
                    wb_count[0] <= wb_count[0] + 1;
                    dequeue_b.send();
                    load_weights_ctr[0] <= 0;
                    if (end_token != 0)
                        rg_end_b[0] <= True;
                end
            end
        end
    endrule

    rule compute if (
        !reconfiguring &&&
        configured == CONFIGURED &&&
        stored_weight matches tagged Valid .sw_tile &&&
        (is_left_reg || isValid(input_c))
    );
        if (input_a.body matches tagged Tag_Inner .inner_tuple_a) begin
            let {a_data, a_st, a_inner_count, a_end_token} = inner_tuple_a;
            if (a_data matches tagged Tag_Tile .a_tile) begin
                let pres = compute_product(a_tile, sw_tile);

                if (is_left_reg) begin
                    if (!c_has_been_dequeued[0]) begin
                        output_c <= tagged Valid ChannelMessage {
                            body: tagged Tag_Inner tuple4(tagged Tag_Tile pres, a_st, a_inner_count + 1, a_end_token),
                            id: input_a.id,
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
                        id: input_a.id,
                        ctr: input_a.ctr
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
                if (wb_count[1] > 0) begin
                    stored_weight <= weight_buf[wb_rd];
                    wb_rd <= wb_rd + 1;
                    wb_count[1] <= wb_count[1] - 1;
                end else begin
                    stored_weight <= tagged Invalid;
                end
                phase <= 0;
            end else begin
                phase <= phase + 1;
            end

            a_has_been_dequeued[2] <= False;
            c_has_been_dequeued[2] <= False;
        end
    endrule

    rule do_dequeue_b_rule if (dequeue_b);
        do_dequeue_b_wire <= True;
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
            for (Integer i = 0; i < 4; i = i + 1)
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
            input_a <= unpack(msg_bits);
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
            return do_dequeue_b_wire;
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
            end
            c_has_been_dequeued[1] <= True;
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_c);
        endmethod
    endinterface

endmodule
