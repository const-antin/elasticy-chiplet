
import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;
import TestBase::*;

`include "src/SCU/Operators/Reassemble.bsv"

module mkReassembleSmokeTest (Test);
    let r <- mkReassemble(0);

    rule fin;
        `DEBUG_REASSEMBLE_DISPLAY(("SUCCESS"));
        test_success();
    endrule
endmodule

// Exercises the multi-hot sequential lock-and-drain rewrite: a single
// selector tile with TWO set bits (global bits 0 and 2, which resolve via
// idx_lo/idx_hi/partition_indices to local ports 0 and 1 respectively) must
// be processed in ascending bit order -- port 0 drained fully to its own
// hold_rank boundary before port 1 is even looked at -- with each port's
// boundary flit promoted by st_add = sel_st - hold_rank + 1, matching
// dfsim's hwsim-df/operators/reassemble.rs per-port lock-and-drain
// semantics. It also checks that all_outputs_end_token_dequeued() does NOT
// fire just because the first drained port delivered its own End -- it must
// wait until every configured port has ended.
module mkReassembleTest (Test);
    let r <- mkReassemble(0);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};

    function ChannelMessageBits mkMsg(Data d, StopToken st, EndToken et);
        return pack(ChannelMessage {body: tagged Tag_Inner tuple4(d, st, et, 0), id: default_id});
    endfunction

    FIFOF#(ChannelMessageBits) sel_fifo <- mkSizedFIFOF(4);
    Vector#(REASSEMBLE_MAX_NUM_INPUTS, FIFOF#(ChannelMessageBits)) input_fifo <- replicateM(mkSizedFIFOF(8));
    FIFOF#(ChannelMessageBits) output_fifo <- mkSizedFIFOF(16);

    rule send_sel if (sel_fifo.notEmpty);
        r.recv_selector.datain(sel_fifo.first);
    endrule
    rule ack_sel if (r.recv_selector.accept());
        sel_fifo.deq();
    endrule

    for (Integer i = 0; i < valueOf(REASSEMBLE_MAX_NUM_INPUTS); i = i + 1) begin
        rule send_input if (input_fifo[i].notEmpty);
            r.recv_inputs[i].datain(input_fifo[i].first);
        endrule
        rule ack_input if (r.recv_inputs[i].accept());
            input_fifo[i].deq();
        endrule
    end

    rule drain_output if (r.send.dataout() matches tagged Valid .msg);
        output_fifo.enq(msg);
        r.send.ack();
    endrule

    function Tuple3#(Data, StopToken, EndToken) extractDSE(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.d, .st, .et, .*}: return tuple3(d, st, et);
            default: return tuple3(?, ?, ?);
        endcase
    endfunction

    // idx_lo=0, idx_hi=3, num_inputs=2, partition_indices[0]=2 -> bucket 0
    // (global bits [0,1]) maps to local port 0, bucket 1 (global bits [2,3])
    // maps to local port 1.
    Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION))) partition_indices = replicate(0);
    partition_indices[0] = 2;

    // hold_rank=1: a flit with st=0 is mid-tile (not yet a boundary); a flit
    // with st=1 is the per-port boundary. sel_st=5 -> st_add = 5 - 1 + 1 = 5,
    // so the promoted boundary st should read 1 + 5 = 6.
    StopToken hold_rank = 1;
    StopToken sel_st = 5;
    StopToken expected_boundary_st = 1 + 5;

    mkAutoFSM(seq
        action
            r.set_new_config(tagged Valid tagged Tag_Reassemble ReassembleConfig {
                input_idx: replicate(tagged Invalid),
                output_idx: 0,
                num_inputs: 2,
                sel_fifo_idx: 0,
                idx_lo: 0,
                idx_hi: 3,
                partition_indices: partition_indices,
                hold_rank: hold_rank
            });
        endaction

        // One multi-hot selector tile selecting global bits {0, 2}.
        action
            Bit#(128) mask = (128'b1 << 0) | (128'b1 << 2);
            sel_fifo.enq(mkMsg(tagged Tag_Tile zeroExtend(mask), sel_st, 0));
        endaction

        // Port 0's two flits ONLY, for now: mid-tile, then its own
        // boundary+End. Port 1's flits are deliberately withheld until
        // after the intermediate all_outputs_end_token_dequeued() check
        // below -- if they were enqueued up front, the whole selector mask
        // (both bits) would drain within the same delay() window and the
        // "port 1 still pending" hardware state this test wants to observe
        // would never actually exist at the point it's checked.
        action
            input_fifo[0].enq(mkMsg(tagged Tag_Tile scalar_to_tile(10), 0, 0));
        endaction
        action
            input_fifo[0].enq(mkMsg(tagged Tag_Tile scalar_to_tile(11), 1, 1));
        endaction

        delay(20);

        // Ascending-bit-order requirement: port 0's two flits come out FIRST.
        action
            let {d, st, et} = extractDSE(output_fifo.first);
            $display("Reassemble out 1 (port0 mid-tile): st=%d et=%d", st, et);
            if (d != tagged Tag_Tile scalar_to_tile(10)) begin
                $display("ERROR: expected port0's first tile (10)"); test_failure();
            end
            if (st != 0 || et != 0) begin
                $display("ERROR: expected unpromoted st=0/et=0 for non-boundary flit, got st=%d et=%d", st, et);
                test_failure();
            end
            output_fifo.deq();
        endaction
        action
            let {d, st, et} = extractDSE(output_fifo.first);
            $display("Reassemble out 2 (port0 boundary): st=%d et=%d", st, et);
            if (d != tagged Tag_Tile scalar_to_tile(11)) begin
                $display("ERROR: expected port0's second tile (11)"); test_failure();
            end
            if (st != expected_boundary_st || et != 1) begin
                $display("ERROR: expected promoted st=%d/et=1 for port0 boundary, got st=%d et=%d", expected_boundary_st, st, et);
                test_failure();
            end
            output_fifo.deq();
        endaction

        action
            if (output_fifo.notEmpty) begin
                $display("ERROR: unexpected extra output before port1 has even been fed any data");
                test_failure();
            end
        endaction

        // Port 0 alone has ended -- the unit must NOT yet report done, since
        // port 1's own End hasn't arrived (in fact port 1 hasn't been fed
        // any data at all yet). Regression check for the "first et=1
        // forwarded == whole unit done" bug that the naive single-flag
        // design would have had for multi-hot masks.
        action
            if (r.all_outputs_end_token_dequeued()) begin
                $display("ERROR: all_outputs_end_token_dequeued() fired after only port 0 ended (port 1 still pending)");
                test_failure();
            end
        endaction

        // Now feed port 1's two flits: mid-tile, then its own boundary+End.
        action
            input_fifo[1].enq(mkMsg(tagged Tag_Tile scalar_to_tile(20), 0, 0));
        endaction
        action
            input_fifo[1].enq(mkMsg(tagged Tag_Tile scalar_to_tile(21), 1, 1));
        endaction

        delay(20);

        // Ascending-bit-order requirement continued: port 1's two flits next.
        action
            let {d, st, et} = extractDSE(output_fifo.first);
            $display("Reassemble out 3 (port1 mid-tile): st=%d et=%d", st, et);
            if (d != tagged Tag_Tile scalar_to_tile(20)) begin
                $display("ERROR: expected port1's first tile (20)"); test_failure();
            end
            if (st != 0 || et != 0) begin
                $display("ERROR: expected unpromoted st=0/et=0 for non-boundary flit, got st=%d et=%d", st, et);
                test_failure();
            end
            output_fifo.deq();
        endaction
        action
            let {d, st, et} = extractDSE(output_fifo.first);
            $display("Reassemble out 4 (port1 boundary): st=%d et=%d", st, et);
            if (d != tagged Tag_Tile scalar_to_tile(21)) begin
                $display("ERROR: expected port1's second tile (21)"); test_failure();
            end
            if (st != expected_boundary_st || et != 1) begin
                $display("ERROR: expected promoted st=%d/et=1 for port1 boundary, got st=%d et=%d", expected_boundary_st, st, et);
                test_failure();
            end
            output_fifo.deq();
        endaction

        action
            if (output_fifo.notEmpty) begin
                $display("ERROR: unexpected extra output after both ports drained");
                test_failure();
            end
        endaction

        // Now that BOTH ports have delivered their own End, the unit must
        // report done.
        action
            if (!r.all_outputs_end_token_dequeued()) begin
                $display("ERROR: all_outputs_end_token_dequeued() did not fire after both ports ended");
                test_failure();
            end
        endaction

        action
            `DEBUG_REASSEMBLE_DISPLAY(("=== SUCCESS: Reassemble multi-hot test passed all checks ==="));
            test_success();
        endaction
    endseq);
endmodule
