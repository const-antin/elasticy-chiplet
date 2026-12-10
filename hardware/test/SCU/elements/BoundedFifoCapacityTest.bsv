package BoundedFifoCapacityTest;
import Vector::*;
import FIFOF::*;
import StmtFSM::*;
import Parameters::*;
import Types::*;
import Configs::*;
import ReconfigurableMemoryUnit::*;

module mkBoundedCapacityCase#(Bool overflow)(Empty);
    Vector#(4, FIFOF#(ChannelMessageBits)) inputs <- replicateM(mkFIFOF);
    Vector#(4, FIFOF#(ChannelMessageBits)) outputs <- replicateM(mkFIFOF);
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Valid GlobalPortID {
        sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0});
    let pmu <- mkMemoryUnit(inputs, outputs, id, 0, 0, 0, replicate(False));
    BufferizeConfig b = unpack(0);
    b.rank = 1;
    b.data_input_idx = 0; b.data_output_idx = 1;
    b.passthrough = True;
    b.storage_limit = 32'h80000000 | (fromInteger(valueOf(MAX_ENTRIES)) + (overflow ? 1 : 0));
    b.repeat_cfg = RepeatConfig {count: 1, rank: 1, promotes: False};
    Reg#(UInt#(32)) cycles <- mkReg(0);
    rule watchdog;
        cycles <= cycles + 1;
        if (cycles > 20000) begin $display("FAIL: bounded FIFO configure stalled"); $finish(1); end
    endrule
    mkAutoFSM(seq
        pmu.set_new_config(tagged Valid tagged Tag_Bufferize b);
        repeat(5) noAction;
        await(!pmu.configuration_pending());
        if (overflow) $display("FAIL: oversized bounded FIFO accepted");
        else $display("PASS: bounded FIFO configured at physical capacity %0d", valueOf(MAX_ENTRIES));
        $finish(0);
    endseq);
endmodule

(* synthesize *)
module mkBoundedFifoCapacityTest(Empty);
    mkBoundedCapacityCase(False);
endmodule
(* synthesize *)
module mkBoundedFifoOverflowTest(Empty);
    mkBoundedCapacityCase(True);
endmodule
endpackage
