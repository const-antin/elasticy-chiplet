
import Types::*;
import Vector::*;
import Parameters::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;
import TestBase::*;
import ConfigReg::*;

`include "src/SCU/Operators/GemmNode.bsv"

// Change this to test different interconnect latency assumptions.
typedef 6 PipeDepth;

// Fixed-latency shift-register pipe with FIFOF interface.
// Chains PipeDepth 1-element pipeline FIFOs. Data enters stage 0 and shifts
// forward one stage per cycle. Unlike mkSizedFIFOF, data ALWAYS takes exactly
// PipeDepth cycles to traverse (no bypass when empty).
// Backpressure propagates naturally: if the consumer stalls, the pipe fills
// and eventually stalls the producer.
module mkShiftPipe(FIFOF#(element_type))
    provisos (Bits#(element_type, sz));

    Vector#(PipeDepth, FIFOF#(element_type)) stages <- replicateM(mkPipelineFIFOF);

    for (Integer i = 0; i < valueOf(PipeDepth) - 1; i = i + 1)
        rule shift;
            stages[i + 1].enq(stages[i].first);
            stages[i].deq;
        endrule

    method Action enq(element_type x);
        stages[0].enq(x);
    endmethod

    method element_type first() = stages[valueOf(PipeDepth) - 1].first;

    method Action deq();
        stages[valueOf(PipeDepth) - 1].deq;
    endmethod

    method Bool notEmpty() = stages[valueOf(PipeDepth) - 1].notEmpty;
    method Bool notFull()  = stages[0].notFull;

    method Action clear();
        for (Integer i = 0; i < valueOf(PipeDepth); i = i + 1)
            stages[i].clear;
    endmethod
endmodule

// 4x4 systolic array with fixed-latency pipeline stages between all nodes.
// Same config as TestSystolicArray4x4 but inter-node links use mkShiftPipe
// (PipeDepth cycles of fixed latency) instead of mkSizedFIFOF(2).
//
// This tests whether added latency (without contention) causes throughput
// degradation. If throughput is sustained, the bottleneck in the full system
// is specifically the VC interconnect's shared-link arbitration.

module mkSystolicArray4x4PipelineTest(Test);

    function Tile id_prod(Tile a, Tile b); return a; endfunction
    function Tile id_acc(Tile a, Tile b); return a; endfunction

    Vector#(16, GemmNode_IFC) n <- replicateM(mkGemmNode(id_prod, id_acc, 0));

    Reg#(UInt#(32)) cc <- mkReg(0);
    rule count_cycles; cc <= cc + 1; endrule

    Integer sz = 4;
    Integer num_batches = 8;

    Vector#(4, FIFOF#(ChannelMessageBits)) b_in <- replicateM(mkSizedFIFOF(64));
    Vector#(4, FIFOF#(ChannelMessageBits)) a_in <- replicateM(mkSizedFIFOF(128));

    function ChannelMessageBits make_msg(Tile t, StopToken st);
        return pack(ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile t, st, 0, 0),
            id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 },
            ctr: 0
        });
    endfunction

    function UInt#(32) umin(UInt#(32) a, UInt#(32) b) = (a < b) ? a : b;
    function UInt#(32) umax(UInt#(32) a, UInt#(32) b) = (a > b) ? a : b;

    // ======== External input driving ========

    for (Integer c = 0; c < 4; c = c + 1) begin
        rule drive_b_top;
            n[c].recv_b.datain(b_in[c].first);
        endrule
        rule consume_b_top if (n[c].recv_b.accept());
            b_in[c].deq;
        endrule
    end

    for (Integer c = 0; c < 4; c = c + 1) begin
        rule drive_a_bot;
            n[12 + c].recv_a.datain(a_in[c].first);
        endrule
        rule consume_a_bot if (n[12 + c].recv_a.accept());
            a_in[c].deq;
        endrule
    end

    // ======== Inter-node shift pipes (fixed-latency) ========
    Vector#(12, FIFOF#(ChannelMessageBits)) fb <- replicateM(mkShiftPipe);
    Vector#(12, FIFOF#(ChannelMessageBits)) fa <- replicateM(mkShiftPipe);
    Vector#(12, FIFOF#(ChannelMessageBits)) fc <- replicateM(mkShiftPipe);

    // B flows down: row hop -> row hop+1
    for (Integer c = 0; c < 4; c = c + 1)
        for (Integer hop = 0; hop < 3; hop = hop + 1) begin
            Integer src = hop * 4 + c;
            Integer dst = (hop + 1) * 4 + c;
            Integer fi = c * 3 + hop;
            rule enq_b if (n[src].send_b.dataout() matches tagged Valid .msg);
                fb[fi].enq(msg); n[src].send_b.ack();
            endrule
            rule drive_b;
                n[dst].recv_b.datain(fb[fi].first);
            endrule
            rule deq_b if (n[dst].recv_b.accept());
                fb[fi].deq;
            endrule
        end

    // A flows up: row (3-hop) -> row (2-hop)
    for (Integer c = 0; c < 4; c = c + 1)
        for (Integer hop = 0; hop < 3; hop = hop + 1) begin
            Integer src = (3 - hop) * 4 + c;
            Integer dst = (3 - hop - 1) * 4 + c;
            Integer fi = c * 3 + hop;
            rule enq_a if (n[src].send_a.dataout() matches tagged Valid .msg);
                fa[fi].enq(msg); n[src].send_a.ack();
            endrule
            rule drive_a;
                n[dst].recv_a.datain(fa[fi].first);
            endrule
            rule deq_a if (n[dst].recv_a.accept());
                fa[fi].deq;
            endrule
        end

    // C flows right: col hop -> col hop+1
    for (Integer r = 0; r < 4; r = r + 1)
        for (Integer hop = 0; hop < 3; hop = hop + 1) begin
            Integer src = r * 4 + hop;
            Integer dst = r * 4 + hop + 1;
            Integer fi = r * 3 + hop;
            rule enq_c if (n[src].send_c.dataout() matches tagged Valid .msg);
                fc[fi].enq(msg); n[src].send_c.ack();
            endrule
            rule drive_c;
                n[dst].recv_c.datain(fc[fi].first);
            endrule
            rule deq_c if (n[dst].recv_c.accept());
                fc[fi].deq;
            endrule
        end

    // ======== Output capture from col 3 ========
    Vector#(4, Reg#(UInt#(32))) c_out   <- replicateM(mkReg(0));
    Vector#(4, Reg#(UInt#(32))) cc_first <- replicateM(mkReg(0));
    Vector#(4, Reg#(UInt#(32))) cc_last  <- replicateM(mkReg(0));

    for (Integer r = 0; r < 4; r = r + 1) begin
        rule ack_c_out if (n[r * 4 + 3].send_c.dataout() matches tagged Valid ._);
            n[r * 4 + 3].send_c.ack();
            if (c_out[r] == 0) cc_first[r] <= cc;
            cc_last[r] <= cc;
            c_out[r] <= c_out[r] + 1;
            $display("[cc=%0d] C_out row%0d #%0d", cc, r, c_out[r]);
        endrule
    end

    // ======== FSM ========
    Reg#(UInt#(32)) enq_idx <- mkReg(0);
    UInt#(32) expected_per_row = fromInteger(num_batches * sz);

    mkAutoFSM(
        seq
            action
                for (Integer r = 0; r < 4; r = r + 1)
                    for (Integer c = 0; c < 4; c = c + 1) begin
                        let _s <- n[r * 4 + c].set_new_config_raw(tagged Valid GemmNodeConfig {
                            a_input_idx: 0, b_input_idx: 0, c_input_idx: 0,
                            a_output_idx: 0, b_output_idx: 0, c_output_idx: 0,
                            num_weight_loads: fromInteger(4 - r),
                            size: fromInteger(sz),
                            is_left: (c == 0),
                            is_top: (r == 0)
                        });
                    end
            endaction
            action endaction

            action enq_idx <= 0; endaction
            while (enq_idx < fromInteger(num_batches * 4))
                action
                    for (Integer c = 0; c < 4; c = c + 1)
                        b_in[c].enq(make_msg(scalar_to_tile(fromInteger(c + 1)), 0));
                    enq_idx <= enq_idx + 1;
                endaction

            action enq_idx <= 0; endaction
            while (enq_idx < fromInteger(num_batches * sz))
                action
                    for (Integer c = 0; c < 4; c = c + 1)
                        a_in[c].enq(make_msg(scalar_to_tile(fromInteger(c + 10)), 0));
                    enq_idx <= enq_idx + 1;
                endaction

            action $display("[cc=%0d] All inputs enqueued (pipe_depth=%0d)", cc, valueOf(PipeDepth)); endaction

            await(c_out[0] >= expected_per_row
               && c_out[1] >= expected_per_row
               && c_out[2] >= expected_per_row
               && c_out[3] >= expected_per_row);

            action
                UInt#(32) total = c_out[0] + c_out[1] + c_out[2] + c_out[3];
                UInt#(32) first_out = umin(umin(cc_first[0], cc_first[1]),
                                           umin(cc_first[2], cc_first[3]));
                UInt#(32) last_out  = umax(umax(cc_last[0], cc_last[1]),
                                           umax(cc_last[2], cc_last[3]));
                UInt#(32) span = last_out - first_out;

                UInt#(32) ideal = expected_per_row - 1;
                UInt#(32) s0 = cc_last[0] - cc_first[0];
                UInt#(32) s1 = cc_last[1] - cc_first[1];
                UInt#(32) s2 = cc_last[2] - cc_first[2];
                UInt#(32) s3 = cc_last[3] - cc_first[3];
                Bool all_perfect = (s0 <= ideal) && (s1 <= ideal)
                                && (s2 <= ideal) && (s3 <= ideal);

                $display("");
                $display("=== 4x4 SYSTOLIC ARRAY + PIPELINE PERFORMANCE ===");
                $display("Grid: 4x4, size=%0d, batches=%0d, pipe_depth=%0d",
                    sz, num_batches, valueOf(PipeDepth));
                $display("Outputs: %0d total", total);
                $display("");
                for (Integer r = 0; r < 4; r = r + 1) begin
                    UInt#(32) s = cc_last[r] - cc_first[r];
                    $display("Row %0d: first=%0d last=%0d span=%0d cycles for %0d outputs",
                        r, cc_first[r], cc_last[r], s, c_out[r]);
                end
                $display("");
                $display("Overall: first=%0d last=%0d span=%0d cycles", first_out, last_out, span);
                $display("Ideal per row: %0d cycles (1 tile/cycle)", ideal);
                if (all_perfect)
                    $display("PERFECT: all 4 rows sustain 1 tile/cycle despite %0d-cycle link latency!", valueOf(PipeDepth));
                else begin
                    $display("NOT PERFECT: pipeline latency causes throughput degradation");
                    $display("  Row 0 overhead: %0d", s0 > ideal ? s0 - ideal : 0);
                    $display("  Row 1 overhead: %0d", s1 > ideal ? s1 - ideal : 0);
                    $display("  Row 2 overhead: %0d", s2 > ideal ? s2 - ideal : 0);
                    $display("  Row 3 overhead: %0d", s3 > ideal ? s3 - ideal : 0);
                end
                $display("=================================================");
                $display("");
                $display("SUCCESS: 4x4 Pipeline systolic array test passed");
                test_success();
            endaction
        endseq
    );

    rule timeout if (cc > 10000);
        $display("FAIL: timeout at cc=%0d (pipe_depth=%0d)", cc, valueOf(PipeDepth));
        for (Integer r = 0; r < 4; r = r + 1)
            $display("  row%0d: %0d outputs", r, c_out[r]);
        test_failure();
    endrule

endmodule
