package ALU;

import Types::*;
import Vector::*;
import Parameters::*;
import Configs::*;

// These integer metadata operations use the scalar payload in the low 64 bits.
// Keep the numerical tensor ALU stubs independent of routing arithmetic.
function Tile compute_u64_unary(Tile x, Opcode opc, Bit#(16) constant);
    Bit#(64) value = truncate(x);
    Bit#(64) immediate = zeroExtend(constant);
    if (opc == MUL_CONST_U64)
        return zeroExtend(value * immediate);
    else if (opc == TO_CONST_U64)
        return zeroExtend(immediate);
    else
        return x;
endfunction

// One maximum tree over a held dense 256-entry BF16 tile. No score registers
// or floating-point arithmetic units are required.
typedef Vector#(256, Bit#(16)) TopKScores;
function Bool topk_bf16_nan(Bit#(16) x);
    return (x & 16'h7fff) > 16'h7f80;
endfunction
function Bool topk_bf16_greater(Bit#(16) a, Bit#(16) b);
    if ((a & 16'h7fff) == 0 && (b & 16'h7fff) == 0) return False;
    else if (a[15] != b[15]) return a[15] == 0;
    else return a[15] == 0 ? a > b : a < b;
endfunction

// Balanced maximum tree: eight comparison levels per selection pass.
// Lowest index wins ties, including signed zero and repeated infinities.
typedef struct {
    Bool valid;
    Bit#(16) score;
    UInt#(8) index;
} TopKCandidate deriving (Bits, Eq);
function TopKCandidate topk_choose(TopKCandidate left, TopKCandidate right);
    return right.valid && (!left.valid || topk_bf16_greater(right.score,left.score)) ? right : left;
endfunction

// Synthesis boundaries keep elaboration bounded without adding registers or
// cycles: four copies form the 256-leaf tree, followed by two comparison levels.
interface TopKTree64;
    method TopKCandidate maximum(Vector#(64,TopKCandidate) candidates);
endinterface
(* synthesize *)
module mkTopKTree64(TopKTree64);
    method TopKCandidate maximum(Vector#(64,TopKCandidate) candidates);
        for(Integer stride=1;stride<64;stride=stride*2)
            for(Integer i=0;i<64;i=i+2*stride)
                candidates[i]=topk_choose(candidates[i],candidates[i+stride]);
        return candidates[0];
    endmethod
endmodule

interface ALU;
    method Tile compute_unary(Tile x, Opcode opc);
    method Tile compute_binary(Tile x, Tile y, Opcode opc);
endinterface

(* synthesize *)
module mkALU(ALU);
    method Tile compute_unary(Tile x, Opcode opc);
        // Routing metadata must be computed even when tensor arithmetic is mocked.
        Tile result = x;
        if (opc == MULTIHOT_TO_U64) begin
            Bit#(256) mask=truncate(x);
            UInt#(8) pos=0;
            Bit#(128) w128=mask[127:0]!=0 ? mask[127:0] : mask[255:128];
            if(mask[127:0]==0) pos=128;
            Bit#(64) w64=w128[63:0]!=0 ? w128[63:0] : w128[127:64];
            if(w128[63:0]==0) pos=pos+64;
            Bit#(32) w32=w64[31:0]!=0 ? w64[31:0] : w64[63:32];
            if(w64[31:0]==0) pos=pos+32;
            Bit#(16) w16=w32[15:0]!=0 ? w32[15:0] : w32[31:16];
            if(w32[15:0]==0) pos=pos+16;
            Bit#(8) w8=w16[7:0]!=0 ? w16[7:0] : w16[15:8];
            if(w16[7:0]==0) pos=pos+8;
            Bit#(4) w4=w8[3:0]!=0 ? w8[3:0] : w8[7:4];
            if(w8[3:0]==0) pos=pos+4;
            Bit#(2) w2=w4[1:0]!=0 ? w4[1:0] : w4[3:2];
            if(w4[1:0]==0) pos=pos+2;
            if(w2[0]==0) pos=pos+1;
            result=mask==0 ? 0 : zeroExtend(pack(pos));
        end
        else if (opc == U64_TO_MULTIHOT) begin
            UInt#(8) index = unpack(truncate(x));
            Bit#(256) mask=256'b1 << index;
            result = x < 256 ? zeroExtend(mask) : 0;
        end
        return result;
    endmethod

    method Tile compute_binary(Tile x, Tile y, Opcode opc);
        if (opc == ADD_U64) begin
            Bit#(64) left = truncate(x);
            Bit#(64) right = truncate(y);
            return zeroExtend(left + right);
        end else if (opc == SUB_U64) begin
            Bit#(64) left = truncate(x);
            Bit#(64) right = truncate(y);
            return zeroExtend(left - right);
        end else if (opc == ISEQUAL_U64) begin
            // STeP IsEqual returns a two-lane selection mask: equal selects
            // lane 0, unequal lane 1. Scalar metadata occupies the low 64 bits.
            Bit#(64) left = truncate(x);
            Bit#(64) right = truncate(y);
            return left == right ? 1 : 2;
        end else
            return x + y;
    endmethod
endmodule

endpackage 
