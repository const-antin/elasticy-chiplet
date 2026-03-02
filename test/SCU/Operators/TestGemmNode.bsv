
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

`include "src/SCU/Operators/GemmNode.bsv"

// Large multi-batch throughput test for GemmNode.
// Config: is_left=True, is_top=True, num_weight_loads=1, size=8
// Runs 6 batches (48 total outputs).
// All weights enqueued into B FIFO first, then all activations into A FIFO.
// Prefetch fires concurrently with compute via CReg, giving zero-gap
// batch transitions.

module mkGemmNodeTest(Test);

    function Tile id_prod(Tile a, Tile b); return a; endfunction
    function Tile id_acc(Tile a, Tile b); return a; endfunction
    let gn <- mkGemmNode(id_prod, id_acc, 0);

    Reg#(UInt#(32)) cc <- mkReg(0);
    rule count_cycles;
        cc <= cc + 1;
    endrule

    Integer batch_size = 8;
    Integer num_batches = 6;
    Integer total_outputs = 48;

    FIFOF#(ChannelMessage) a_fifo <- mkSizedFIFOF(64);
    FIFOF#(ChannelMessage) b_fifo <- mkSizedFIFOF(16);

    function ChannelMessage make_msg(Tile t, StopToken st);
        return ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile t, st, 0, 0),
            id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 },
            ctr: 0
        };
    endfunction

    // Continuous input driving from FIFOs
    rule drive_a;
        gn.recv_a.datain(a_fifo.first);
    endrule
    rule consume_a if (gn.recv_a.accept);
        a_fifo.deq;
    endrule

    rule drive_b;
        gn.recv_b.datain(b_fifo.first);
    endrule
    rule consume_b if (gn.recv_b.accept);
        b_fifo.deq;
    endrule

    // Auto-ack all outputs immediately
    rule ack_a if (gn.send_a.dataout() matches tagged Valid ._);
        gn.send_a.ack();
    endrule
    rule ack_b if (gn.send_b.dataout() matches tagged Valid ._);
        gn.send_b.ack();
    endrule

    // Capture C outputs
    Reg#(UInt#(32)) c_out_count <- mkReg(0);
    Reg#(UInt#(32)) cc_first_output <- mkReg(0);
    Reg#(UInt#(32)) cc_last_output <- mkReg(0);

    Vector#(6, Reg#(UInt#(32))) batch_first_cc <- replicateM(mkReg(0));
    Vector#(6, Reg#(UInt#(32))) batch_last_cc <- replicateM(mkReg(0));

    rule ack_c if (gn.send_c.dataout() matches tagged Valid .msg);
        gn.send_c.ack();

        if (c_out_count == 0)
            cc_first_output <= cc;
        cc_last_output <= cc;

        UInt#(32) batch_idx = c_out_count / 8;
        UInt#(32) within_batch = c_out_count % 8;
        if (batch_idx < 6) begin
            if (within_batch == 0)
                batch_first_cc[batch_idx] <= cc;
            batch_last_cc[batch_idx] <= cc;
        end

        c_out_count <= c_out_count + 1;
        $display("[cc=%0d] C output #%0d (batch %0d, elem %0d)", cc, c_out_count, batch_idx, within_batch);
    endrule

    rule timeout if (cc > 500);
        $display("FAIL: timeout after 500 cycles");
        test_failure();
    endrule

    // Enqueue counter for FSM loops
    Reg#(UInt#(32)) enq_idx <- mkReg(0);

    mkAutoFSM(
        seq
            // Configure: is_left=True, is_top=True, 1 weight load, size=8
            action
                let _st <- gn.set_new_config_raw(tagged Valid GemmNodeConfig {
                    a_input_idx: 0, b_input_idx: 0, c_input_idx: 0,
                    a_output_idx: 0, b_output_idx: 0, c_output_idx: 0,
                    num_weight_loads: 1, size: 8, is_left: True, is_top: True
                });
            endaction
            gn.set_default_config();

            // Step 1: Enqueue all 6 weights into B FIFO (1 for initial load + 5 for prefetch)
            action b_fifo.enq(make_msg(scalar_to_tile(100), 0)); $display("[cc=%0d] Enqueued weight 0", cc); endaction
            action b_fifo.enq(make_msg(scalar_to_tile(200), 0)); $display("[cc=%0d] Enqueued weight 1", cc); endaction
            action b_fifo.enq(make_msg(scalar_to_tile(300), 0)); $display("[cc=%0d] Enqueued weight 2", cc); endaction
            action b_fifo.enq(make_msg(scalar_to_tile(400), 0)); $display("[cc=%0d] Enqueued weight 3", cc); endaction
            action b_fifo.enq(make_msg(scalar_to_tile(500), 0)); $display("[cc=%0d] Enqueued weight 4", cc); endaction
            action b_fifo.enq(make_msg(scalar_to_tile(600), 0)); $display("[cc=%0d] Enqueued weight 5", cc); endaction

            // Step 2: Enqueue all 48 activations into A FIFO
            action enq_idx <= 0; endaction
            while (enq_idx < 48)
                action
                    a_fifo.enq(make_msg(scalar_to_tile(1), 0));
                    enq_idx <= enq_idx + 1;
                endaction

            action $display("[cc=%0d] All inputs enqueued", cc); endaction

            // Wait for all 48 outputs
            await(c_out_count >= 48);

            action
                $display("");
                $display("=== PERFORMANCE SUMMARY ===");
                $display("Total outputs: %0d", c_out_count);
                $display("First output at cc=%0d, last output at cc=%0d", cc_first_output, cc_last_output);
                UInt#(32) span = cc_last_output - cc_first_output;
                $display("Span: %0d cycles for %0d outputs", span, c_out_count);
                $display("");
                for (Integer b = 0; b < 6; b = b + 1) begin
                    UInt#(32) b_span = batch_last_cc[b] - batch_first_cc[b];
                    $display("Batch %0d: first=%0d last=%0d span=%0d cycles", b, batch_first_cc[b], batch_last_cc[b], b_span);
                end
                $display("");
                for (Integer b = 1; b < 6; b = b + 1) begin
                    UInt#(32) gap = batch_first_cc[b] - batch_last_cc[b - 1];
                    $display("Gap batch %0d -> %0d: %0d cycles", b - 1, b, gap);
                end
                $display("");
                $display("Ideal: %0d cycles for %0d outputs (1 tile/cycle)", c_out_count - 1, c_out_count);
                $display("Actual: %0d cycles", span);
                if (span <= c_out_count - 1)
                    $display("PERFECT: sustained 1 tile/cycle throughput!");
                else
                    $display("Overhead: %0d extra cycles", span - (c_out_count - 1));
                $display("===========================");
                $display("");
                $display("SUCCESS: GemmNode multi-batch throughput test passed");
                test_success();
            endaction
        endseq
    );

endmodule
