package ChipletSystemTest;
import ChipletSystem::*;
import StmtFSM::*;

// Empty-program smoke test exercises independently instantiated chiplets and
// startup/termination without any generated workload dependency.
(* synthesize *)
module mkChipletSystemEmptyTest(Empty);
    ChipletSystem sys <- mkChipletSystem;
    Reg#(UInt#(32)) cycles <- mkReg(0);
    rule tick;
        cycles <= cycles + 1;
        if (cycles > 500) begin
            $display("FAIL: empty chiplet system did not terminate");
            $finish(1);
        end
    endrule
    mkAutoFSM(seq
        sys.start();
        await(sys.is_finished);
        $display("PASS: empty chiplet system terminated");
        $finish(0);
    endseq);
endmodule
endpackage
