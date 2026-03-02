import ReconfigurableMatmulUnit::*;
import Parameters::*;
import Types::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Vector::*;
import StmtFSM::*;
import Configs::*;
import TestBase::*;

// End-to-end test of the ReconfigurableMatmulUnit configured as a GemmNode.
// Uses trivial compute functions to avoid BF16 elaboration cost.
// Tests the full FIFO-based routing, input demux, output mux, dequeue logic,
// and GemmNode lifecycle through the matmul unit wrapper.
//
// Port mapping (physical = logical for simplicity):
//   Port 0 = A (activations)
//   Port 1 = B (weights)
//   Port 2 = C (output)

function Tile id_prod(Tile a, Tile b);
    return a;
endfunction

function Tile id_acc(Tile partial, Tile incoming);
    return incoming;
endfunction

module mkReconfigurableMatmulUnitTest(Test);

    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) inputs  <- replicateM(mkSizedFIFOF(64));
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outputs <- replicateM(mkPipelineFIFOF);

    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(
        tagged Valid GlobalPortID {
            sid: StreamID { id: 0, compute_type: ComputeType_CU },
            pid: 0
        }
    );

    let mu <- mkReconfigurableMatmulUnit(id_prod, id_acc, inputs, outputs, my_id, 0);

    Reg#(UInt#(32)) cc <- mkReg(0);
    rule count_cycles; cc <= cc + 1; endrule

    Integer batch_size = 8;
    Integer num_batches = 4;
    Integer total_outputs = batch_size * num_batches;

    function ChannelMessage make_msg(Tile t);
        return ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile t, 0, 0, 0),
            id: GlobalPortID {
                sid: StreamID { id: 0, compute_type: ComputeType_CU },
                pid: 0
            },
            ctr: 0
        };
    endfunction

    Reg#(UInt#(32)) c_out_count <- mkReg(0);
    Reg#(UInt#(32)) cc_first <- mkReg(0);
    Reg#(UInt#(32)) cc_last <- mkReg(0);

    rule drain_c if (outputs[2].notEmpty);
        outputs[2].deq;
        if (c_out_count == 0) cc_first <= cc;
        cc_last <= cc;
        c_out_count <= c_out_count + 1;
        $display("[cc=%0d] C output #%0d", cc, c_out_count);
    endrule

    Reg#(UInt#(32)) enq_idx <- mkReg(0);

    mkAutoFSM(
        seq
            action
                let _st <- mu.set_new_config(tagged Valid tagged Tag_GemmNode GemmNodeConfig {
                    a_input_idx: 0, b_input_idx: 1, c_input_idx: 2,
                    a_output_idx: 0, b_output_idx: 1, c_output_idx: 2,
                    num_weight_loads: 1, size: fromInteger(batch_size),
                    is_left: True, is_top: True
                });
            endaction
            mu.set_default_config();

            // Enqueue weights: 1 per batch (num_weight_loads=1)
            action enq_idx <= 0; endaction
            while (enq_idx < fromInteger(num_batches))
                action
                    inputs[1].enq(make_msg(scalar_to_tile(1)));
                    enq_idx <= enq_idx + 1;
                endaction

            // Enqueue activations: batch_size per batch
            action enq_idx <= 0; endaction
            while (enq_idx < fromInteger(total_outputs))
                action
                    inputs[0].enq(make_msg(scalar_to_tile(2)));
                    enq_idx <= enq_idx + 1;
                endaction

            action $display("[cc=%0d] All inputs enqueued", cc); endaction

            await(c_out_count >= fromInteger(total_outputs));

            action
                UInt#(32) span = cc_last - cc_first;
                UInt#(32) ideal = fromInteger(total_outputs) - 1;
                $display("");
                $display("=== MATMUL UNIT PERFORMANCE ===");
                $display("Config: GemmNode, batch_size=%0d, batches=%0d", batch_size, num_batches);
                $display("Total outputs: %0d", c_out_count);
                $display("First output cc=%0d, last cc=%0d, span=%0d", cc_first, cc_last, span);
                $display("Ideal: %0d cycles (1 tile/cycle)", ideal);
                if (span <= ideal)
                    $display("PERFECT: 1 tile/cycle throughput!");
                else
                    $display("Overhead: %0d extra cycles", span - ideal);
                $display("===============================");
                $display("");
                $display("SUCCESS: ReconfigurableMatmulUnit GemmNode test passed");
                test_success();
            endaction
        endseq
    );

    rule timeout if (cc > 2000);
        $display("FAIL: timeout at cc=%0d, outputs=%0d", cc, c_out_count);
        test_failure();
    endrule

endmodule
