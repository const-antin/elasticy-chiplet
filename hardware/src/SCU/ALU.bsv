package ALU;

import Types::*;
import Vector::*;
import Parameters::*;
import Configs::*;
import BF16Exp::*;

// Compact timing payloads have no BF16 lanes. A full tile has 16 rows.
function Tile expTile(Tile x);
    Tile result = x;
    if (valueOf(SizeOf#(Scalar)) == 16)
        for (Integer i = 0; i < valueOf(SizeOf#(Tile))/256; i = i+1)
            result[i*256+255:i*256] = bf16VectorExp(x[i*256+255:i*256]);
    return result;
endfunction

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

// Keep the shift and mux at mask width, then pad to Tile. Use an upper-bit
// zero test instead of a tile-wide numerical range comparison (DC VER-37).
function Tile u64ToMultihot(Tile x);
    Bit#(TSub#(SizeOf#(Tile), 8)) upper = truncateLSB(x);
    Bool inRange = reduceOr(upper) == 0;
    Bit#(256) mask = inRange ? (256'b1 << x[7:0]) : 0;
    return zeroExtend(mask);
endfunction

`ifdef RTL_FREEZE
import BF16Arithmetic::*;
// When PIPELINE_ALUS is enabled, row/column reductions use PipelinedReduction
// and never enter this combinational datapath.
(* noinline *)
function Tile computeTile(Tile x, Tile y, Opcode op);
 Tile result = 0;
 case (op)
  ADD_BF16, SUB_BF16, MUL_BF16, DIV_BF16: begin
   Bit#(2) kind = op == ADD_BF16 ? 0 : op == SUB_BF16 ? 1 : op == MUL_BF16 ? 2 : 3;
   for (Integer i=0;i<16;i=i+1)
    result[i*256+255:i*256] = bf16VectorBinary(x[i*256+255:i*256],y[i*256+255:i*256],kind);
  end
  EXP_BF16: result = expTile(x);
  ID: result = x;
  ADD_U64: begin
   Bit#(64) a = truncate(x); Bit#(64) b = truncate(y);
   result = zeroExtend(a+b);
  end
  SUB_U64: begin
   Bit#(64) a = truncate(x); Bit#(64) b = truncate(y);
   result = zeroExtend(a-b);
  end
  ISEQUAL_U64: begin
   Bit#(64) a = truncate(x); Bit#(64) b = truncate(y);
   result = a == b ? 1 : 2;
  end
  MULTIHOT_TO_U64: begin
   Bool found = False;
   for (Integer i=0;i<128;i=i+1)
    if (!found && x[i] == 1) begin result=fromInteger(i); found=True; end
  end
  U64_TO_MULTIHOT: result = u64ToMultihot(x);
`ifndef PIPELINE_ALUS
  ROWWISE_SUM_BF16, COLWISE_SUM_BF16: begin
   for (Integer i=0;i<16;i=i+1) begin
    Bit#(256) column = 0;
    for (Integer j=0;j<16;j=j+1) begin
     Bit#(16) lane = x[(j*16+i)*16+15:(j*16+i)*16];
     column[j*16+15:j*16] = lane;
    end
    Bit#(256) row = x[i*256+255:i*256];
    Bit#(16) sum = bf16Sum(op == ROWWISE_SUM_BF16 ? row : column);
    for (Integer j=0;j<16;j=j+1)
     if (op == ROWWISE_SUM_BF16) result[(i*16+j)*16+15:(i*16+j)*16] = sum;
     else result[(j*16+i)*16+15:(j*16+i)*16] = sum;
   end
  end
`endif
 endcase
 return result;
endfunction
interface SharedALU;
 method Action request(Bool active);
 method ActionValue#(Tile) compute(Tile x, Tile y, Opcode op);
endinterface
(* synthesize *)
module mkSharedALU(SharedALU);
 // A write makes calls mutually conflicting: at most one CU operator fires.
 Reg#(Bool) occupied <- mkReg(False);
 method Action request(Bool active); noAction; endmethod
 method ActionValue#(Tile) compute(Tile x, Tile y, Opcode op);
  occupied <= !occupied;
  return computeTile(x,y,op);
 endmethod
endmodule
// Request-aware, work-conserving round robin. Operand demand is advertised
// independently of guarded compute calls, so a lost grant consumes no input.
module mkCUALUPorts#(SharedALU alu)(Vector#(2,SharedALU));
 Vector#(2,Wire#(Bool)) requests <- replicateM(mkDWire(False));
 Reg#(Bool) preferSecond <- mkReg(False);
 Vector#(2,SharedALU) ports = newVector;
 for (Integer i=0;i<2;i=i+1) begin
  ports[i] = interface SharedALU;
   method Action request(Bool active); requests[i] <= active; endmethod
   method ActionValue#(Tile) compute(Tile x, Tile y, Opcode op)
       if (requests[i] && (!requests[1-i] || preferSecond == (i == 1)));
    let result <- alu.compute(x,y,op);
    preferSecond <= (i == 0);
    return result;
   endmethod
  endinterface;
 end
 return ports;
endmodule
`endif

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

`ifndef RTL_FREEZE
(* synthesize *)
`endif
module mkALU(ALU);
    method Tile compute_unary(Tile x, Opcode opc);
        // Routing metadata must be computed even when tensor arithmetic is mocked.
        Tile result = x;
        if (valueOf(SizeOf#(Scalar)) == 16 && opc == EXP_BF16) result = expTile(x);
        else if (opc == MULTIHOT_TO_U64) begin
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
            result = u64ToMultihot(x);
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
