package InstructionCapacityTest;
import SerDesInstruction::*;
import StmtFSM::*;

(* synthesize *)
module mkInstructionCapacityTest(Empty);
    InstructionDecoder#(Bit#(32), 1024) decoder <- mkInstructionDecoder;
    Reg#(UInt#(32)) expected <- mkReg(1);
    mkAutoFSM(seq
        // Allow the file decoder to initialize before checking hasMore.
        delay(2);
        while (decoder.hasMore) action
            let value <- decoder.readInstruction;
            if (value != pack(expected)) begin
                $display("FAIL: instruction %0d decoded as %0d", expected, value);
                $finish(1);
            end
            expected <= expected + 1;
        endaction
        action
            if (expected != 1024) begin
                $display("FAIL: decoded %0d instructions", expected - 1);
                $finish(1);
            end
            $display("PASS: decoded all 1023 instructions without address wrap");
        endaction
    endseq);
endmodule
endpackage
