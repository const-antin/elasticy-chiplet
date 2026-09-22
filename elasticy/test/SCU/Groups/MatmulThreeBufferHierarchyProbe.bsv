package MatmulThreeBufferHierarchyProbe;

import Reconfigurable_MATMUL_2BUF_1BUF::*;
import Types::*;
import Parameters::*;

// Code-generation probe only. Functional/throughput validation lives in the
// MemoryUnit regressions and the compiled GEMM, not this idle instantiation.
(* synthesize *)
module mkMatmulThreeBufferHierarchyProbe(Empty);
    let group <- mkReconfigurableMATMUL_2BUF_1BUF(Location { x: 1, y: 1 });
    rule inspect;
        $display("Hierarchy probe: idle group finished=%0d", group.is_finished);
        $finish(0);
    endrule
endmodule

endpackage
