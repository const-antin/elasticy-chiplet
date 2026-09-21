package ShuffleMaskConversionTest;

import ALU::*;
import Configs::*;
import Parameters::*;

(* synthesize *)
module mkShuffleMaskConversionTest(Empty);
    let decode <- mkALU;
    let encode <- mkALU;
    Reg#(UInt#(8)) bucket <- mkReg(0);
    rule test;
        Tile mask = 1 << bucket;
        Tile index = zeroExtend(pack(bucket));
        if (decode.compute_unary(mask, MULTIHOT_TO_U64) != index)
            $fatal(1, "bucket mask to index failed at %0d", bucket);
        if (encode.compute_unary(index, U64_TO_MULTIHOT) != mask)
            $fatal(1, "bucket index to mask failed at %0d", bucket);
        if (bucket == 127) begin
            $display("SHUFFLE_MASK_CONVERSIONS_PASS 128 buckets");
            $finish(0);
        end
        bucket <= bucket + 1;
    endrule
endmodule
endpackage
