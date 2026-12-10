package SynthInstructionDecoder;

import Types::*;
import Configs::*;
import Reconfigurable_Any::*;
import SerDesInstruction::*;
import ModernHeteroSystemImports::*;

(* synthesize *)
module mkInstructionDecoder_AnyGroupConfig_NUM_INSTRUCTIONS(InstructionDecoder#(AnyGroupConfig, NUM_INSTRUCTIONS));
    let d <- mkInstructionDecoder;
    return d;
endmodule

endpackage
