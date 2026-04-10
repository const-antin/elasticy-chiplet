
import Types::*;
import Vector::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Connectable::*;
import Configs::*;
import FShow::*;
import ConfigReg::*;
import ALU::*;

`include "DebugFlags.bsv"

`define DEBUG_GEMMNODE 1
`ifdef DEBUG_GEMMNODE
`define DEBUG_GEMMNODE_DISPLAY(args) $display args
`else
`define DEBUG_GEMMNODE_DISPLAY(args) if (False) $display args
`endif

// Compact per-request metadata stashed across the GEMM pipeline latency.
// The c_tile itself is fed into the pipeline as the accumulation input (x),
// so only the small metadata fields need stashing — not the full tile.
typedef struct {
    Tile          a_tile;
    GlobalPortID  a_id;
    MessageCtr    a_ctr;
    StopToken     a_st;
    InnerPosition a_cnt;
    EndToken      a_et;
    GlobalPortID  c_id;
    StopToken     c_st;
    InnerPosition c_cnt;
    EndToken      c_et;
} GemmStash deriving (Bits);

interface GemmNode_IFC;
    interface RecvCommit#(ChannelMessageBits) recv_a;
    interface RecvCommit#(ChannelMessageBits) recv_b;
    interface RecvCommit#(ChannelMessageBits) recv_c;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_a;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_b;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_c;

    interface SendCommit#(ChannelMessageBodyBits) to_gemm_a;
    interface SendCommit#(ChannelMessageBodyBits) to_gemm_b;
    interface SendCommit#(ChannelMessageBodyBits) to_gemm_x;
    interface RecvCommit#(ChannelMessageBodyBits) from_gemm;

    method Action set_new_config_raw(Maybe#(GemmNodeConfig) cfg);
    method Bool all_outputs_end_token_dequeued();
endinterface

module mkGemmNode#(
    Bit#(4) stage_position
    ) (GemmNode_IFC);

    Reg#(UInt#(8)) num_weight_loads_reg <- mkReg(0);
    Reg#(UInt#(8)) size_reg <- mkReg(0);
    Reg#(Bool) is_left_reg <- mkReg(False);
    Reg#(Bool) is_top_reg <- mkReg(False);

    PulseWire reconfiguring <- mkPulseWire;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    Reg#(UInt#(8)) phase <- mkConfigReg(0);
    Reg#(Maybe#(Tile)) stored_weight <- mkConfigReg(tagged Invalid);

    // Input wires
    Wire#(ChannelMessage) input_a <- mkWire;
    Wire#(Maybe#(ChannelMessage)) input_b <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) input_c <- mkDWire(tagged Invalid);

    // Accept signals (driven directly by send_to_gemm / load_weights)
    Wire#(Bool) accept_a_wire <- mkDWire(False);
    Wire#(Bool) accept_c_wire <- mkDWire(False);

    // Weight-loading state
    Reg#(UInt#(8)) load_weights_ctr[2] <- mkCReg(2, 0);
    PulseWire dequeue_b <- mkPulseWireOR;
    Wire#(Bool) do_dequeue_b_wire <- mkDWire(False);
    Wire#(Maybe#(ChannelMessage)) output_b <- mkDWire(tagged Invalid);

    // End-token tracking
    Reg#(Bool) rg_end_a[2] <- mkCReg(2, True);
    Reg#(Bool) rg_end_b[2] <- mkCReg(2, True);
    Reg#(Bool) rg_end_c[2] <- mkCReg(2, True);

    // ---- GEMM pipeline FIFOs ----
    FIFOF#(Tile) gemm_a_fifo <- mkFIFOF;
    FIFOF#(Tile) gemm_b_fifo <- mkFIFOF;
    FIFOF#(Tile) gemm_x_fifo <- mkFIFOF;
    FIFOF#(Tile) gemm_res_fifo <- mkFIFOF;

    // Pipelined stash: one entry per in-flight GEMM, metadata only
    FIFOF#(GemmStash) stash <- mkSizedFIFOF(valueOf(TILE_SIZE));

    // Output FIFOs (buffered so recv_from_gemm doesn't block the pipeline)
    FIFOF#(ChannelMessage) out_a_fifo <- mkFIFOF;
    FIFOF#(ChannelMessage) out_c_fifo <- mkFIFOF;
    PulseWire ack_out_a <- mkPulseWire;
    PulseWire ack_out_c <- mkPulseWire;

    // ======== WEIGHT LOADING ========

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
                end else if (!isValid(stored_weight)) begin
                    stored_weight <= tagged Valid b_tile;
                    dequeue_b.send();
                    load_weights_ctr[0] <= 0;
                end
            end
        end
    endrule

    // ======== PIPELINED GEMM SEND ========
    // Fires every cycle inputs are available and FIFOs have space.
    // Accumulation tile (c or zero) goes into the pipeline as x.

    rule send_to_gemm if (
        !reconfiguring &&&
        configured == CONFIGURED &&&
        stored_weight matches tagged Valid .sw_tile &&&
        (is_left_reg || isValid(input_c))
    );
        if (input_a.body matches tagged Tag_Inner .it_a) begin
            let {a_data, a_st, a_cnt, a_et} = it_a;
            if (a_data matches tagged Tag_Tile .a_tile) begin
                Tile x_tile = 0;
                GlobalPortID  meta_c_id  = input_a.id;
                StopToken     meta_c_st  = a_st;
                InnerPosition meta_c_cnt = a_cnt;
                EndToken      meta_c_et  = a_et;

                if (!is_left_reg) begin
                    if (input_c matches tagged Valid .c_msg &&&
                        c_msg.body matches tagged Tag_Inner .it_c) begin
                        let {c_data, c_st, c_cnt, c_et} = it_c;
                        if (c_data matches tagged Tag_Tile .c_tile) begin
                            x_tile     = c_tile;
                            meta_c_id  = c_msg.id;
                            meta_c_st  = c_st;
                            meta_c_cnt = c_cnt;
                            meta_c_et  = c_et;
                        end
                    end
                end

                gemm_a_fifo.enq(a_tile);
                gemm_b_fifo.enq(sw_tile);
                gemm_x_fifo.enq(x_tile);
                stash.enq(GemmStash {
                    a_tile: a_tile, a_id: input_a.id, a_ctr: input_a.ctr,
                    a_st: a_st, a_cnt: a_cnt, a_et: a_et,
                    c_id: meta_c_id, c_st: meta_c_st, c_cnt: meta_c_cnt, c_et: meta_c_et
                });

                accept_a_wire <= True;
                if (!is_left_reg) accept_c_wire <= True;

                if (phase + 1 >= size_reg) begin
                    stored_weight <= tagged Invalid;
                    phase <= 0;
                end else begin
                    phase <= phase + 1;
                end
            end
        end
    endrule

    // ======== PIPELINED GEMM RECEIVE ========
    // Result already includes the accumulation (GEMM + x).

    rule recv_from_gemm if (
        !reconfiguring &&
        out_c_fifo.notFull &&
        (is_top_reg || out_a_fifo.notFull)
    );
        let pres = gemm_res_fifo.first;
        gemm_res_fifo.deq;
        let meta = stash.first;
        stash.deq;

        if (is_left_reg) begin
            out_c_fifo.enq(ChannelMessage {
                body: tagged Tag_Inner tuple4(tagged Tag_Tile pres, meta.a_st, meta.a_cnt + 1, meta.a_et),
                id: meta.a_id,
                ctr: 0
            });
        end else begin
            out_c_fifo.enq(ChannelMessage {
                body: tagged Tag_Inner tuple4(tagged Tag_Tile pres, meta.c_st, meta.c_cnt + 1, meta.c_et),
                id: meta.c_id,
                ctr: 0
            });
        end

        if (!is_top_reg) begin
            out_a_fifo.enq(ChannelMessage {
                body: tagged Tag_Inner tuple4(tagged Tag_Tile meta.a_tile, meta.a_st, meta.a_cnt + 1, meta.a_et),
                id: meta.a_id,
                ctr: meta.a_ctr
            });
        end
    endrule

    // Dequeue output FIFOs on ack (via PulseWire to avoid implicit conditions on ack methods)
    rule consume_out_a if (ack_out_a);
        if (channel_message_inner_stream_end(out_a_fifo.first))
            rg_end_a[1] <= True;
        out_a_fifo.deq;
    endrule

    rule consume_out_c if (ack_out_c);
        if (channel_message_inner_stream_end(out_c_fifo.first))
            rg_end_c[1] <= True;
        out_c_fifo.deq;
    endrule

    rule do_dequeue_b_rule if (dequeue_b);
        do_dequeue_b_wire <= True;
    endrule

    // ---- CommitIfc wrappers for GEMM pipeline ----
    SendCommit#(Tile) to_gemm_a_ifc <- mkSendCommit(gemm_a_fifo);
    SendCommit#(Tile) to_gemm_b_ifc <- mkSendCommit(gemm_b_fifo);
    SendCommit#(Tile) to_gemm_x_ifc <- mkSendCommit(gemm_x_fifo);
    RecvCommit#(Tile) from_gemm_ifc <- mkRecvCommit(gemm_res_fifo);

    // ---- Configuration ----
    method Action set_new_config_raw(Maybe#(GemmNodeConfig) cfg);
        reconfiguring.send();

        if (cfg matches tagged Valid .x) begin
            num_weight_loads_reg <= x.num_weight_loads;
            size_reg <= x.size;
            is_left_reg <= x.is_left;
            is_top_reg <= x.is_top;
            phase <= 0;
            stored_weight <= tagged Invalid;
            load_weights_ctr[0] <= 0;
            configured <= CONFIGURED;
            rg_end_a[0] <= x.is_top;
            rg_end_b[0] <= False;
            rg_end_c[0] <= False;
        end else begin
            configured <= NOT_SELECTED;
            rg_end_a[0] <= True;
            rg_end_b[0] <= True;
            rg_end_c[0] <= True;
        end
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return (rg_end_a[1] && rg_end_b[1] && rg_end_c[1]);
    endmethod

    // ---- External CommitIfc interfaces ----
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
            ack_out_a.send();
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            if (out_a_fifo.notEmpty)
                return tagged Valid pack(out_a_fifo.first);
            else
                return tagged Invalid;
        endmethod
    endinterface

    interface SendCommit send_b;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_b))
                rg_end_b[1] <= True;
            dequeue_b.send();
            load_weights_ctr[1] <= load_weights_ctr[1] + 1;
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_b);
        endmethod
    endinterface

    interface SendCommit send_c;
        method Action ack();
            ack_out_c.send();
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            if (out_c_fifo.notEmpty)
                return tagged Valid pack(out_c_fifo.first);
            else
                return tagged Invalid;
        endmethod
    endinterface

    interface to_gemm_a = to_gemm_a_ifc;
    interface to_gemm_b = to_gemm_b_ifc;
    interface to_gemm_x = to_gemm_x_ifc;
    interface from_gemm = from_gemm_ifc;

endmodule
