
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

// 2x2 systolic array throughput test using GemmNode.
//
//   B_in → node_00  ──C──→  node_01  → C_out (row 0)
//           B↓  A↑            B↓  A↑
//          node_10  ──C──→  node_11  → C_out (row 1)
//           A_in              A_in
//
// B enters top row, flows down. A enters bottom row, flows up.
// C partial products flow left to right; rightmost column emits final results.
// Inter-node links use 2-element FIFOs to break scheduling cycles.

module mkSystolicArrayTest(Test);

    function Tile id_prod(Tile a, Tile b); return a; endfunction
    function Tile id_acc(Tile a, Tile b); return a; endfunction

    GemmNode_IFC node_00 <- mkGemmNode(id_prod, id_acc, 0);
    GemmNode_IFC node_01 <- mkGemmNode(id_prod, id_acc, 1);
    GemmNode_IFC node_10 <- mkGemmNode(id_prod, id_acc, 2);
    GemmNode_IFC node_11 <- mkGemmNode(id_prod, id_acc, 3);

    Reg#(UInt#(32)) cc <- mkReg(0);
    rule count_cycles; cc <= cc + 1; endrule

    Integer batch_size = 8;
    Integer num_batches = 4;

    // B weight FIFOs (one per column, fed into top row)
    FIFOF#(ChannelMessage) b_fifo_0 <- mkSizedFIFOF(32);
    FIFOF#(ChannelMessage) b_fifo_1 <- mkSizedFIFOF(32);
    // A activation FIFOs (one per column, fed into bottom row)
    FIFOF#(ChannelMessage) a_fifo_0 <- mkSizedFIFOF(64);
    FIFOF#(ChannelMessage) a_fifo_1 <- mkSizedFIFOF(64);

    function ChannelMessage make_msg(Tile t, StopToken st);
        return ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile t, st, 0, 0),
            id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 },
            ctr: 0
        };
    endfunction

    // ======== External input driving ========

    rule drive_b_00; node_00.recv_b.datain(b_fifo_0.first); endrule
    rule consume_b_00 if (node_00.recv_b.accept()); b_fifo_0.deq; endrule

    rule drive_b_01; node_01.recv_b.datain(b_fifo_1.first); endrule
    rule consume_b_01 if (node_01.recv_b.accept()); b_fifo_1.deq; endrule

    rule drive_a_10; node_10.recv_a.datain(a_fifo_0.first); endrule
    rule consume_a_10 if (node_10.recv_a.accept()); a_fifo_0.deq; endrule

    rule drive_a_11; node_11.recv_a.datain(a_fifo_1.first); endrule
    rule consume_a_11 if (node_11.recv_a.accept()); a_fifo_1.deq; endrule

    // ======== Inter-node connections via FIFOs ========
    // All inter-node links use 2-element FIFOs to fully decouple node scheduling.
    // This avoids circular scheduling dependencies in the mesh topology.
    // Adds 1 cycle latency per hop but preserves 1 activation/cycle steady-state throughput.

    FIFOF#(ChannelMessage) fifo_b_col0 <- mkSizedFIFOF(2);
    FIFOF#(ChannelMessage) fifo_b_col1 <- mkSizedFIFOF(2);
    FIFOF#(ChannelMessage) fifo_a_col0 <- mkSizedFIFOF(2);
    FIFOF#(ChannelMessage) fifo_a_col1 <- mkSizedFIFOF(2);
    FIFOF#(ChannelMessage) fifo_c_row0 <- mkSizedFIFOF(2);
    FIFOF#(ChannelMessage) fifo_c_row1 <- mkSizedFIFOF(2);

    // B flows down: top row → FIFO → bottom row
    rule enq_b_col0 if (node_00.send_b.dataout() matches tagged Valid .msg);
        fifo_b_col0.enq(msg); node_00.send_b.ack();
    endrule
    rule drive_b_10; node_10.recv_b.datain(fifo_b_col0.first); endrule
    rule deq_b_col0 if (node_10.recv_b.accept()); fifo_b_col0.deq; endrule

    rule enq_b_col1 if (node_01.send_b.dataout() matches tagged Valid .msg);
        fifo_b_col1.enq(msg); node_01.send_b.ack();
    endrule
    rule drive_b_11; node_11.recv_b.datain(fifo_b_col1.first); endrule
    rule deq_b_col1 if (node_11.recv_b.accept()); fifo_b_col1.deq; endrule

    // A flows up: bottom row → FIFO → top row
    rule enq_a_col0 if (node_10.send_a.dataout() matches tagged Valid .msg);
        fifo_a_col0.enq(msg); node_10.send_a.ack();
    endrule
    rule drive_a_00; node_00.recv_a.datain(fifo_a_col0.first); endrule
    rule deq_a_col0 if (node_00.recv_a.accept()); fifo_a_col0.deq; endrule

    rule enq_a_col1 if (node_11.send_a.dataout() matches tagged Valid .msg);
        fifo_a_col1.enq(msg); node_11.send_a.ack();
    endrule
    rule drive_a_01; node_01.recv_a.datain(fifo_a_col1.first); endrule
    rule deq_a_col1 if (node_01.recv_a.accept()); fifo_a_col1.deq; endrule

    // C flows right: left column → FIFO → right column
    rule enq_c_row0 if (node_00.send_c.dataout() matches tagged Valid .msg);
        fifo_c_row0.enq(msg); node_00.send_c.ack();
    endrule
    rule drive_c_01; node_01.recv_c.datain(fifo_c_row0.first); endrule
    rule deq_c_row0 if (node_01.recv_c.accept()); fifo_c_row0.deq; endrule

    rule enq_c_row1 if (node_10.send_c.dataout() matches tagged Valid .msg);
        fifo_c_row1.enq(msg); node_10.send_c.ack();
    endrule
    rule drive_c_11; node_11.recv_c.datain(fifo_c_row1.first); endrule
    rule deq_c_row1 if (node_11.recv_c.accept()); fifo_c_row1.deq; endrule

    // ======== Output capture from rightmost column ========
    // Per-row counters avoid cross-rule conflicts so both ack rules can fire in parallel.

    Reg#(UInt#(32)) c_out_row0 <- mkReg(0);
    Reg#(UInt#(32)) c_out_row1 <- mkReg(0);
    Reg#(UInt#(32)) cc_first_row0 <- mkReg(0);
    Reg#(UInt#(32)) cc_first_row1 <- mkReg(0);
    Reg#(UInt#(32)) cc_last_row0 <- mkReg(0);
    Reg#(UInt#(32)) cc_last_row1 <- mkReg(0);

    rule ack_c_row0 if (node_01.send_c.dataout() matches tagged Valid ._);
        node_01.send_c.ack();
        if (c_out_row0 == 0) cc_first_row0 <= cc;
        cc_last_row0 <= cc;
        c_out_row0 <= c_out_row0 + 1;
        $display("[cc=%0d] C_out row0 #%0d", cc, c_out_row0);
    endrule

    rule ack_c_row1 if (node_11.send_c.dataout() matches tagged Valid ._);
        node_11.send_c.ack();
        if (c_out_row1 == 0) cc_first_row1 <= cc;
        cc_last_row1 <= cc;
        c_out_row1 <= c_out_row1 + 1;
        $display("[cc=%0d] C_out row1 #%0d", cc, c_out_row1);
    endrule

    // ======== FSM ========

    Reg#(UInt#(32)) enq_idx <- mkReg(0);
    UInt#(32) expected_per_row = fromInteger(num_batches * batch_size);

    mkAutoFSM(
        seq
            // Configure all 4 nodes in parallel
            action
                let _s0 <- node_00.set_new_config_raw(tagged Valid GemmNodeConfig {
                    a_input_idx: 0, b_input_idx: 0, c_input_idx: 0,
                    a_output_idx: 0, b_output_idx: 0, c_output_idx: 0,
                    num_weight_loads: 2, size: fromInteger(batch_size),
                    is_left: True, is_top: True
                });
                let _s1 <- node_01.set_new_config_raw(tagged Valid GemmNodeConfig {
                    a_input_idx: 0, b_input_idx: 0, c_input_idx: 0,
                    a_output_idx: 0, b_output_idx: 0, c_output_idx: 0,
                    num_weight_loads: 2, size: fromInteger(batch_size),
                    is_left: False, is_top: True
                });
                let _s2 <- node_10.set_new_config_raw(tagged Valid GemmNodeConfig {
                    a_input_idx: 0, b_input_idx: 0, c_input_idx: 0,
                    a_output_idx: 0, b_output_idx: 0, c_output_idx: 0,
                    num_weight_loads: 1, size: fromInteger(batch_size),
                    is_left: True, is_top: False
                });
                let _s3 <- node_11.set_new_config_raw(tagged Valid GemmNodeConfig {
                    a_input_idx: 0, b_input_idx: 0, c_input_idx: 0,
                    a_output_idx: 0, b_output_idx: 0, c_output_idx: 0,
                    num_weight_loads: 1, size: fromInteger(batch_size),
                    is_left: False, is_top: False
                });
            endaction
            action
                node_00.set_default_config();
                node_01.set_default_config();
                node_10.set_default_config();
                node_11.set_default_config();
            endaction

            // Enqueue B weights: 2 per batch per column = num_batches*2 per column
            action enq_idx <= 0; endaction
            while (enq_idx < fromInteger(num_batches * 2))
                action
                    b_fifo_0.enq(make_msg(scalar_to_tile(1), 0));
                    b_fifo_1.enq(make_msg(scalar_to_tile(2), 0));
                    enq_idx <= enq_idx + 1;
                endaction

            // Enqueue A activations: batch_size per batch per column
            action enq_idx <= 0; endaction
            while (enq_idx < fromInteger(num_batches * batch_size))
                action
                    a_fifo_0.enq(make_msg(scalar_to_tile(3), 0));
                    a_fifo_1.enq(make_msg(scalar_to_tile(4), 0));
                    enq_idx <= enq_idx + 1;
                endaction

            action $display("[cc=%0d] All inputs enqueued", cc); endaction

            await(c_out_row0 >= expected_per_row && c_out_row1 >= expected_per_row);

            action
                UInt#(32) total = c_out_row0 + c_out_row1;
                UInt#(32) first_out = (cc_first_row0 < cc_first_row1) ? cc_first_row0 : cc_first_row1;
                UInt#(32) last_out = (cc_last_row0 > cc_last_row1) ? cc_last_row0 : cc_last_row1;
                UInt#(32) span = last_out - first_out;

                UInt#(32) span0 = cc_last_row0 - cc_first_row0;
                UInt#(32) span1 = cc_last_row1 - cc_first_row1;

                $display("");
                $display("=== SYSTOLIC ARRAY PERFORMANCE ===");
                $display("Grid: 2x2, batch_size=%0d, batches=%0d", batch_size, num_batches);
                $display("Outputs: %0d total (row0=%0d, row1=%0d)", total, c_out_row0, c_out_row1);
                $display("");
                $display("Row 0: first=%0d last=%0d span=%0d cycles for %0d outputs",
                    cc_first_row0, cc_last_row0, span0, c_out_row0);
                $display("Row 1: first=%0d last=%0d span=%0d cycles for %0d outputs",
                    cc_first_row1, cc_last_row1, span1, c_out_row1);
                $display("");
                $display("Overall: first=%0d last=%0d span=%0d cycles", first_out, last_out, span);
                UInt#(32) ideal_span = expected_per_row - 1;
                $display("Ideal per row: %0d cycles (1 tile/cycle)", ideal_span);
                if (span0 <= ideal_span && span1 <= ideal_span)
                    $display("PERFECT: both rows sustain 1 tile/cycle!");
                else
                    $display("Row0 overhead: %0d, Row1 overhead: %0d",
                        span0 - ideal_span, span1 - ideal_span);
                $display("==================================");
                $display("");
                $display("SUCCESS: Systolic array test passed");
                test_success();
            endaction
        endseq
    );

    rule timeout if (cc > 2000);
        $display("FAIL: timeout at cc=%0d, row0=%0d, row1=%0d", cc, c_out_row0, c_out_row1);
        test_failure();
    endrule

endmodule
