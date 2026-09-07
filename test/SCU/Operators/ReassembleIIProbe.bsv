import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;
import TestBase::*;

`include "src/SCU/Operators/Reassemble.bsv"

// Throughput probe (not a correctness test): output side never blocks
// (drain_output acks unconditionally whenever dataout() is valid), and both
// input ports are preloaded with back-to-back data so the input side never
// stalls either. Purpose is to observe, cycle by cycle, whether mkReassemble
// can sustain II=1 under these ideal conditions or whether it has structural
// (backpressure-independent) bubble cycles.
module mkReassembleIIProbe (Test);
    let r <- mkReassemble(0);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};

    function ChannelMessageBits mkData(StopToken st);
        return pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile scalar_to_tile(0), st, 0), id: default_id});
    endfunction
    function ChannelMessageBits mkEnd();
        return pack(ChannelMessage {body: tagged Tag_EndToken, id: default_id});
    endfunction
    function ChannelMessageBits mkSel(Bit#(128) mask, StopToken st);
        return pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(mask), st, 0), id: default_id});
    endfunction

    FIFOF#(ChannelMessageBits) sel_fifo <- mkSizedFIFOF(4);
    Vector#(REASSEMBLE_MAX_NUM_INPUTS, FIFOF#(ChannelMessageBits)) input_fifo <- replicateM(mkSizedFIFOF(16));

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

    // Output is never blocking: ack the instant dataout() is valid.
    rule drain_output if (r.send.dataout() matches tagged Valid .msg);
        r.send.ack();
    endrule

    Reg#(UInt#(32)) cyc <- mkReg(0);
    rule tick;
        cyc <= cyc + 1;
        if (r.send.dataout() matches tagged Valid .mbits) begin
            ChannelMessage m = unpack(mbits);
            case (m.body) matches
                tagged Tag_Data {.d, .st, .tst}: $display("cyc=%0d OUT Tag_Data st=%0d", cyc, st);
                tagged Tag_EndToken: $display("cyc=%0d OUT Tag_EndToken", cyc);
            endcase
        end else begin
            $display("cyc=%0d ----", cyc);
        end
    endrule

    Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION))) partition_indices = replicate(0);
    partition_indices[0] = 2;
    // hold_rank=10 is never reached by st=0..3 below (StopToken is UInt#(4)) --
    // so port 0's lock can ONLY release via its own Tag_EndToken arriving
    // before any boundary flit. This reproduces a permanent deadlock in the
    // current mkReassemble: rg_locked is only ever cleared inside
    // send.ack()'s action, but this branch never drives output_message (there
    // is no data to forward), so dataout() stays Invalid and no well-behaved
    // consumer ever calls ack() -- rg_locked (and the whole unit) hangs
    // forever, port 1 is never even looked at, and
    // all_outputs_end_token_dequeued() never fires. Set hold_rank=2 instead
    // to see the (working) normal case: a clean single 1-cycle bubble at the
    // port switch, driven by the boundary branch which DOES forward real
    // data and so DOES get ack()'d.
    StopToken hold_rank = 10;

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
        action
            Bit#(128) mask = (128'b1 << 0) | (128'b1 << 2);
            sel_fifo.enq(mkSel(mask, 5));
        endaction
        // Preload port 0 fully, back to back, before the sim starts draining.
        action input_fifo[0].enq(mkData(0)); endaction
        action input_fifo[0].enq(mkData(1)); endaction
        action input_fifo[0].enq(mkData(2)); endaction
        action input_fifo[0].enq(mkData(3)); endaction
        action input_fifo[0].enq(mkEnd()); endaction
        // Preload port 1 fully too, so it's ready the instant the lock switches.
        action input_fifo[1].enq(mkData(0)); endaction
        action input_fifo[1].enq(mkData(1)); endaction
        action input_fifo[1].enq(mkData(2)); endaction
        action input_fifo[1].enq(mkData(3)); endaction
        action input_fifo[1].enq(mkEnd()); endaction

        delay(300);

        action
            $display("all_outputs_end_token_dequeued=", fshow(r.all_outputs_end_token_dequeued()));
            test_success();
        endaction
    endseq);
endmodule
