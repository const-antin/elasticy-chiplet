
import Types::*;
import Vector::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Connectable::*;
import Configs::*;
import FShow::*;
import ConfigReg::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_GEMMNODE 0

`define DEBUG_GEMMNODE_DISPLAY(args) (`DEBUG_GEMMNODE != 0 ? $display args : noAction)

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

    // Compute-phase termination sequence (mirrors dfsim gemm_node.rs: `in_a`'s
    // Tag_EndToken is the trigger; out_c's (and, if !is_top, out_a's) End is
    // offered immediately, `in_b` (and, if !is_left, `in_c`) are drained for
    // their own trailing End independently/concurrently, and only once those
    // drains complete is out_b's End offered (plus out_a's End, deferred, for
    // is_top nodes which never otherwise write out_a).
    Reg#(Bool) rg_a_ended   <- mkConfigReg(False);
    Reg#(Bool) rg_b_drained <- mkConfigReg(False);
    Reg#(Bool) rg_c_drained <- mkConfigReg(False);
    Reg#(GlobalPortID) rg_end_id <- mkRegU;

    // ======== PRODUCE RULES ========

    rule load_weights if (
        !reconfiguring &&&
        configured == CONFIGURED &&&
        load_weights_ctr[0] < num_weight_loads_reg &&&
        input_b matches tagged Valid .b_msg
    );
        if (b_msg.body matches tagged Tag_Data .inner_tuple) begin
            let data = tpl_1(inner_tuple); let st = tpl_2(inner_tuple); let t_st = tpl_3(inner_tuple);
            if (data matches tagged Tag_Tile .b_tile) begin
                if (load_weights_ctr[0] + 1 < num_weight_loads_reg) begin
                    output_b <= tagged Valid ChannelMessage {
                        body: tagged Tag_Data tuple3(data, st, t_st),
                        id: b_msg.id
                    };
                end else if (!isValid(stored_weight)) begin
                    stored_weight <= tagged Valid b_tile;
                    dequeue_b.send();
                    load_weights_ctr[0] <= 0;
                end else if (wb_count[0] < fromInteger(weight_buf_depth)) begin
                    weight_buf[wb_wr] <= tagged Valid b_tile;
                    wb_wr <= wb_wr + 1;
                    wb_count[0] <= wb_count[0] + 1;
                    dequeue_b.send();
                    load_weights_ctr[0] <= 0;
                end else if (rg_end_c[0]) begin
                    // Computation done, drain excess weights to clear backpressure
                    dequeue_b.send();
                    load_weights_ctr[0] <= 0;
                end
            end
        end
    endrule

    rule compute if (
        !reconfiguring &&&
        configured == CONFIGURED &&&
        !rg_a_ended &&&
        stored_weight matches tagged Valid .sw_tile &&&
        isValid(input_a) &&&
        (is_left_reg || isValid(input_c))
    );
        let cur_a = input_a.Valid;
        if (cur_a.body matches tagged Tag_Data .inner_tuple_a) begin
            let a_data = tpl_1(inner_tuple_a); let a_st = tpl_2(inner_tuple_a); let a_t_st = tpl_3(inner_tuple_a);
            if (a_data matches tagged Tag_Tile .a_tile) begin
                let pres = compute_product(a_tile, sw_tile);

                if (is_left_reg) begin
                    if (!c_has_been_dequeued[0]) begin
                        output_c <= tagged Valid ChannelMessage {
                            body: tagged Tag_Data tuple3(tagged Tag_Tile pres, a_st, a_t_st),
                            id: cur_a.id
                        };
                    end
                end else if (input_c matches tagged Valid .c_msg &&&
                             c_msg.body matches tagged Tag_Data .inner_tuple_c) begin
                    let c_data = tpl_1(inner_tuple_c); let c_st = tpl_2(inner_tuple_c); let c_t_st = tpl_3(inner_tuple_c);
                    if (c_data matches tagged Tag_Tile .c_tile) begin
                        let out_tile = accumulate(pres, c_tile);
                        if (!c_has_been_dequeued[0])
                            output_c <= tagged Valid ChannelMessage {
                                body: tagged Tag_Data tuple3(tagged Tag_Tile out_tile, c_st, c_t_st),
                                id: c_msg.id
                            };
                    end
                end

                if (!is_top_reg && !a_has_been_dequeued[0]) begin
                    output_a <= tagged Valid ChannelMessage {
                        body: tagged Tag_Data tuple3(a_data, a_st, a_t_st),
                        id: cur_a.id
                    };
                end else begin
                    a_has_been_dequeued[0] <= True;
                end
            end
        end
    endrule

    // ======== ACCEPT RULE ========

    rule accept if (!reconfiguring &&& configured == CONFIGURED);
        if (!rg_a_ended) begin
            if (input_a matches tagged Valid .end_a_msg &&& end_a_msg.body matches tagged Tag_EndToken) begin
                // in_a's End is the termination trigger (dfsim gemm_node.rs
                // phase 2): consume it and kick off the ending sequence.
                accept_a_wire <= True;
                rg_a_ended <= True;
                rg_end_id <= end_a_msg.id;
            end else if (a_has_been_dequeued[2] && c_has_been_dequeued[2]) begin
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
        end else begin
            // Ending sequence in progress: drain in_b (and, if !is_left,
            // in_c) for their own trailing End -- independently, in either
            // order (no dependency between the two channels).
            if (!rg_b_drained &&& input_b matches tagged Valid .end_b_msg &&&
                end_b_msg.body matches tagged Tag_EndToken) begin
                rg_b_drained <= True;
                dequeue_b.send();
            end
            if (!is_left_reg &&& !rg_c_drained &&& input_c matches tagged Valid .end_c_msg &&&
                end_c_msg.body matches tagged Tag_EndToken) begin
                rg_c_drained <= True;
                accept_c_wire <= True;
            end
        end
    endrule

    // Emitted the instant in_a's End is seen (out_c always; out_a too unless
    // is_top, which never writes out_a for real data either and instead
    // defers its End trailer to `emit_end_a_deferred` below). Guarded on the
    // persistent `rg_a_ended`/`!rg_end_*[1]` pair rather than a one-shot
    // pulse so the DWire keeps re-offering the End every cycle until
    // SendCommit.ack() genuinely consumes it (and stops once it has, instead
    // of re-offering a duplicate forever).
    rule emit_end_c if (!reconfiguring &&& configured == CONFIGURED &&& rg_a_ended &&& !rg_end_c[1]);
        output_c <= tagged Valid ChannelMessage { body: tagged Tag_EndToken, id: rg_end_id };
    endrule

    rule emit_end_a_immediate if (!reconfiguring &&& configured == CONFIGURED &&&
                                  !is_top_reg &&& rg_a_ended &&& !rg_end_a[1]);
        output_a <= tagged Valid ChannelMessage { body: tagged Tag_EndToken, id: rg_end_id };
    endrule

    // Only once both cascade inputs have delivered their own End (in_c's
    // check is skipped when is_left, matching dfsim) does out_b's End go
    // out, so a downstream PE in the column sees it only after every real
    // weight tile has already flowed through. is_top nodes emit their
    // (otherwise never-written) out_a trailer here too, deferred to the same
    // point (dfsim: "is_top PEs never wrote to out_a above; still need to
    // emit the trailer").
    rule emit_end_b if (!reconfiguring &&& configured == CONFIGURED &&& rg_a_ended &&&
                        rg_b_drained &&& (is_left_reg || rg_c_drained) &&& !rg_end_b[1]);
        output_b <= tagged Valid ChannelMessage { body: tagged Tag_EndToken, id: rg_end_id };
    endrule

    rule emit_end_a_deferred if (!reconfiguring &&& configured == CONFIGURED &&& is_top_reg &&&
                                 rg_a_ended &&& rg_b_drained &&& (is_left_reg || rg_c_drained) &&&
                                 !rg_end_a[1]);
        output_a <= tagged Valid ChannelMessage { body: tagged Tag_EndToken, id: rg_end_id };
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
            // Both out_a (unless !is_top, immediate) and out_b are
            // unconditionally given a real terminal Tag_EndToken by the
            // ending-sequence rules below (dfsim: out_b's End is emitted
            // regardless of num_weight_loads; out_a's is emitted for every
            // node, just deferred for is_top) -- so neither is pre-satisfied
            // here; `send_a.ack()`/`send_b.ack()` are what genuinely flip
            // these once that real End is forwarded and acked.
            rg_end_a[0] <= False;
            rg_end_b[0] <= False;
            rg_end_c[0] <= False;
            rg_a_ended <= False;
            rg_b_drained <= False;
            rg_c_drained <= False;
        end else begin
            configured <= NOT_SELECTED;
            rg_end_a[0] <= True;
            rg_end_b[0] <= True;
            rg_end_c[0] <= True;
            rg_a_ended <= False;
            rg_b_drained <= False;
            rg_c_drained <= False;
        end
    endmethod


    method Bool all_outputs_end_token_dequeued();
        // Every node now genuinely forwards+awaits ack on a real terminal
        // Tag_EndToken on all three ports (see the ending-sequence rules
        // above), so there's no more need for the is_top-conditional
        // substitution this used to have -- all three are required.
        return (rg_end_a[1] && rg_end_b[1] && rg_end_c[1]);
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
