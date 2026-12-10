package BF16Arithmetic;
import FloatingPoint::*;
typedef FloatingPoint#(8,7) BF16;
// Round to nearest, ties to even. IEEE special values and subnormals follow
// the BSC FloatingPoint library. Exception flags are intentionally not trapped.
(* noinline *)
function Bit#(16) bf16Add(Bit#(16) a, Bit#(16) b);
 BF16 x = unpack(a); BF16 y = unpack(b);
 return pack(tpl_1(addFP(x,y,Rnd_Nearest_Even)));
endfunction
(* noinline *)
function Bit#(16) bf16Mul(Bit#(16) a, Bit#(16) b);
 BF16 x = unpack(a); BF16 y = unpack(b);
 return pack(tpl_1(multFP(x,y,Rnd_Nearest_Even)));
endfunction
(* noinline *)
function Bit#(16) bf16Div(Bit#(16) a, Bit#(16) b);
 BF16 x = unpack(a); BF16 y = unpack(b);
 return pack(tpl_1(divFP(x,y,Rnd_Nearest_Even)));
endfunction
function Bit#(16) bf16Sub(Bit#(16) a, Bit#(16) b);
 return bf16Add(a,b ^ 16'h8000);
endfunction
// Independently generated dot-product boundary bounds elaboration of GEMM.
(* noinline *)
function Bit#(16) bf16Dot(Bit#(256) a, Bit#(256) b);
 Bit#(16) sum = 0;
 for (Integer k=0;k<16;k=k+1)
  sum = bf16Add(sum,bf16Mul(a[k*16+15:k*16],b[k*16+15:k*16]));
 return sum;
endfunction
// Reusable row boundaries keep tile elaboration linear in the number of rows.
(* noinline *)
function Bit#(256) bf16VectorBinary(Bit#(256) a, Bit#(256) b, Bit#(2) op);
 Bit#(256) result = 0;
 for (Integer i=0;i<16;i=i+1) begin
  Bit#(16) x = a[i*16+15:i*16]; Bit#(16) y = b[i*16+15:i*16];
  Bit#(16) lane = 0;
  case (op)
   0: lane = bf16Add(x,y);
   1: lane = bf16Sub(x,y);
   2: lane = bf16Mul(x,y);
   3: lane = bf16Div(x,y);
  endcase
  result[i*16+15:i*16] = lane;
 end
 return result;
endfunction
(* noinline *)
function Bit#(16) bf16Sum(Bit#(256) a);
 Bit#(16) sum = 0;
 for (Integer i=0;i<16;i=i+1) sum=bf16Add(sum,a[i*16+15:i*16]);
 return sum;
endfunction
endpackage
