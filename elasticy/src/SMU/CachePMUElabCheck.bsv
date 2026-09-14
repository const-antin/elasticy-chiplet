package CachePMUElabCheck;

// Scratch elaboration harness. mkCachePMU is not itself a synthesis boundary
// (neither is mkBSV_PMU), so it must be elaborated inlined inside a synthesized
// parent to get real rule-conflict and scheduling checks.

import Vector::*;
import GetPut::*;
import ClientServer::*;

import Types::*;
import Parameters::*;
import PMUTypes::*;
import CacheTypes::*;
import CacheImports::*;
import BSV_PMU::*;
import CachePMU::*;

(* synthesize *)
module mkCachePMUElabCheck(Empty);
    Vector#(NUM_DIRS, Bool) nbrs = replicate(True);
    CachePMU_IFC dut <- mkCachePMU(0, 0, nbrs, 0);

    rule drive_l2_req;
        let r <- dut.toL2.request.get();
    endrule

    rule tie_credits;
        dut.pmu.offchip_read_credit_grant(False);
        dut.pmu.offchip_write_credit_grant(False);
    endrule
endmodule

endpackage
