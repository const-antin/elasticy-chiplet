import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Types::*;
import Parameters::*;
import Configs::*;
import ReconfigurableMetaUnit::*;
import ReconfigurableScalarUnit::*;

// Isolate archived naive config52's feedback pipeline. Completion diagnostic;
// this fixture does not claim an independent TiledReshape arithmetic oracle.
module mkStepFeedbackDelayedTest(Empty);
    Vector#(5, Vector#(4, FIFOF#(ChannelMessageBits))) pipes <- replicateM(replicateM(mkPipelineFIFOF));
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID {
        sid: StreamID { id: 26, compute_type: ComputeType_PMU }, pid: 0 });
    let mu1 <- mkReconfigurableMetaUnit(pipes[0], pipes[1], my_id, 1);
    let mu2 <- mkReconfigurableMetaUnit(pipes[1], pipes[2], my_id, 2);
    let mu3 <- mkReconfigurableMetaUnit(pipes[2], pipes[3], my_id, 3);
    let cu <- mkReconfigurableComputeUnit(pipes[3], pipes[4], my_id, 4);
    FIFOF#(ChannelMessageBits) feedback_queue <- mkSizedFIFOF(1);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) feedback <- mkReg(0);
    Reg#(Bool) sent_end <- mkReg(False);
    rule configure (!configured);
        let sid = StreamID { id: 26, compute_type: ComputeType_PMU };
        Vector#(4, Maybe#(UInt#(2))) parouts = replicate(tagged Invalid);
        parouts[0] = tagged Valid 0; parouts[1] = tagged Valid 2;
        Vector#(4, Maybe#(UInt#(2))) deparins = replicate(tagged Invalid);
        deparins[0] = tagged Valid 1; deparins[1] = tagged Valid 0;
        mu1.set_new_config(tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig {
            input_idx: 0, output_idx: parouts, par_factor: 2, rank: 2, switch_cycles: replicate(1) }), sid);
        mu2.set_new_config(tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig {
            input_idx: deparins, output_idx: 0, par_factor: 2, rank: 2, switch_cycles: replicate(1) }), sid);
        mu3.set_new_config(tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig {
            chunk_size: 2, num_cols: 1, num_rows: 1, pad_value: tagged Valid 0, input_idx: 0, output_idx: 0 }), sid);
        cu.set_new_config(tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { input_idx: 2, output_idx: 1 }));
        configured <= True;
    endrule
    rule tick;
        cycles <= cycles + 1;
    endrule
    rule produce (configured && sent < 32);
        Tile tile = sent % 4 == 2 ? 1 : 0;
        TileSt tst = sent % 2 == 0 ? 2 : 4;
        pipes[0][0].enq(pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile tile, 2, tst),
            id: GlobalPortID { sid: StreamID { id: 26, compute_type: ComputeType_PMU }, pid: 0 } }));
        sent <= sent + 1;
    endrule
    rule produce_end (configured && sent == 32 && !sent_end);
        pipes[0][0].enq(pack(ChannelMessage { body: tagged Tag_EndToken,
            id: GlobalPortID { sid: StreamID { id: 26, compute_type: ComputeType_PMU }, pid: 0 } }));
        sent_end <= True;
    endrule
    rule loopback;
        ChannelMessage msg = unpack(pipes[4][1].first);
        msg.id = GlobalPortID { sid: StreamID { id: 26, compute_type: ComputeType_PMU }, pid: 1 };
        feedback_queue.enq(pack(msg));
        pipes[4][1].deq;
        feedback <= feedback + 1;
    endrule
    rule deliver_feedback (cycles % 17 == 0);
        pipes[0][1].enq(feedback_queue.first);
        feedback_queue.deq;
    endrule
    rule consume (cycles % 3 != 0);
        ChannelMessage msg = unpack(pipes[4][0].first);
        pipes[4][0].deq;
        if (msg.body matches tagged Tag_EndToken) begin
            $display("PASS: feedback pipeline completes sent=%0d output=%0d feedback=%0d", sent, received, feedback);
            $finish(0);
        end else received <= received + 1;
    endrule
    rule timeout_test (cycles == 2000);
        $display("FAIL: feedback pipeline stalled sent=%0d output=%0d feedback=%0d", sent, received, feedback);
        $finish(1);
    endrule
endmodule
