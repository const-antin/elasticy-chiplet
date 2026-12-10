// Compatibility entry point: capacity is now tested through ordinary PMU ports.
import PMUFifoContextsTest::*;
(* synthesize *)
module mkPMUSharedCapacityTest(Empty);
    let test <- mkPMUFifoContextsTest;
endmodule
