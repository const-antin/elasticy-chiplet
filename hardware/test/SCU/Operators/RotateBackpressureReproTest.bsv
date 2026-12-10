import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;
import TestBase::*;
import SpecialFIFOs::*;
import Connectable::*;
import Rotate::*;

// Verifies the fix in Rotate.bsv: send_1/send_2's ack() must NOT fire the
// per-port `dequeued_N` pulse when acking the terminal Tag_EndToken (only
// `end_dequeued[N]` should latch). Before the fix, acking EndToken on
// EITHER port unconditionally fired `dequeued_N`, which alone satisfies
// `recv.accept()`'s `dequeued_1 || dequeued_2 || ...` guard -- causing the
// shared input's EndToken to be dequeued as soon as the FIRST output
// consumed it, even if the SECOND output was backpressured and hadn't
// consumed its own copy yet. That second output would then never see the
// EndToken at all.
//
// This test holds back ack() on send_2 for several cycles after the
// EndToken is first offered (modeling backpressure), while send_1 acks
// immediately, then checks that send_2 still eventually receives its own
// EndToken.
module mkRotateBackpressureReproTest (Test);
    let r <- mkRotate(0);

    // Drive recv.datain/accept manually (peek-then-commit), matching how
    // ReconfigurableMetaUnit.bsv's attach_inputs/dequeue_inputs rules wire
    // operators up -- avoids relying on a generic FIFOF<->RecvCommit
    // Connectable instance for this ad hoc test.
    FIFOF#(ChannelMessageBits) fifo_in <- mkPipelineFIFOF;

    rule feed_input;
        if (fifo_in.notEmpty) r.recv.datain(fifo_in.first);
    endrule

    rule pop_input if (fifo_in.notEmpty && r.recv.accept);
        fifo_in.deq;
    endrule

    GlobalPortID msg_id = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 };

    Reg#(UInt#(64)) hold_counter <- mkReg(0);
    Reg#(Bool) got_end_1 <- mkReg(False);
    Reg#(Bool) got_end_2 <- mkReg(False);

    rule drain_1;
        if (r.send_1.dataout() matches tagged Valid .cmsg_bits) begin
            ChannelMessage cmsg = unpack(cmsg_bits);
            r.send_1.ack();
            if (cmsg.body matches tagged Tag_EndToken) begin
                $display("[REPRO] t=%0d output_1 got EndToken", $time);
                got_end_1 <= True;
            end
        end
    endrule

    // Withhold ack() on the EndToken for output 2 for a handful of cycles
    // to model a backpressured downstream consumer.
    rule drain_2;
        if (r.send_2.dataout() matches tagged Valid .cmsg_bits) begin
            ChannelMessage cmsg = unpack(cmsg_bits);
            if (cmsg.body matches tagged Tag_EndToken &&& hold_counter < 5) begin
                hold_counter <= hold_counter + 1;
                $display("[REPRO] t=%0d output_2 withholding ack on EndToken (hold=%0d)", $time, hold_counter);
            end else begin
                r.send_2.ack();
                if (cmsg.body matches tagged Tag_EndToken) begin
                    $display("[REPRO] t=%0d output_2 got EndToken", $time);
                    got_end_2 <= True;
                end
            end
        end
    endrule

    mkAutoFSM(
        seq
            action
                Vector#(2, UInt#(TLog#(NUM_PORTS))) output_idx = replicate(0);
                output_idx[0] = 0;
                output_idx[1] = 1;
                r.set_new_config(tagged Valid tagged Tag_Rotate RotateConfig {
                    input_idx: 0,
                    output_idx: output_idx
                });
                $display("[REPRO] configured rotate");
            endaction
            repeat (2) noAction;
            action
                fifo_in.enq(pack(ChannelMessage { body: tagged Tag_Data tuple3(tagged Tag_Tile 0, 0, 0), id: msg_id }));
            endaction
            action
                fifo_in.enq(pack(ChannelMessage { body: tagged Tag_Data tuple3(tagged Tag_Tile 1, 0, 0), id: msg_id }));
            endaction
            action
                fifo_in.enq(pack(ChannelMessage { body: tagged Tag_EndToken, id: msg_id }));
                $display("[REPRO] enqueued EndToken");
            endaction
            repeat (30)
                action
                    if (got_end_1 && got_end_2) begin
                        $display("[REPRO] SUCCESS: both outputs saw Tag_EndToken, all_outputs_end_token_dequeued=",
                            fshow(r.all_outputs_end_token_dequeued()));
                        test_success();
                    end
                endaction
            action
                $display("[REPRO] FAILURE: never saw Tag_EndToken on both outputs within the wait window "
                    , "(got_end_1=", fshow(got_end_1), " got_end_2=", fshow(got_end_2), ")");
                test_failure();
            endaction
        endseq
    );
endmodule
