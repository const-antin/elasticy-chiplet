package BF16Exp;

import Real::*;
import Vector::*;

// Natural exponential. Split x*log2(e) into a signed exponent and an
// unsigned fraction. The table and its slopes are elaboration constants.
// Each segment interpolates 2^f in Q1.22 using the remaining 14 bits.
function Bit#(23) exp2Fraction(Bit#(22) fraction);
    Vector#(256, Tuple2#(Bit#(23), Bit#(15))) segments = newVector;
    for (Integer i = 0; i < 256; i = i+1) begin
        Integer lo = round(4194304.0 * (2.0 ** (fromInteger(i) / 256.0)));
        Integer hi = round(4194304.0 * (2.0 ** (fromInteger(i+1) / 256.0)));
        segments[i] = tuple2(fromInteger(lo), fromInteger(hi-lo));
    end
    match {.base, .slope} = segments[fraction[21:14]];
    Bit#(29) product = zeroExtend(slope) * zeroExtend(fraction[13:0]);
    return base + zeroExtend(product[28:14]);
endfunction

(* noinline *)
function Bit#(16) bf16Exp(Bit#(16) x);
    Bit#(8) biased = x[14:7];
    Bool negative = x[15] == 1;
    Bit#(16) result = 16'h3f80;
    if (biased == 255 && x[6:0] != 0)
        result = 16'h7fc0;
    else if (biased >= 134)
        result = negative ? 0 : 16'h7f80;
    // For |x| < 2^-9 both signs round to 1, including signed zeros.
    else if (biased >= 118) begin
        // round(log2(e) * 2^28) times the 8-bit significand.
        Bit#(37) scaled = zeroExtend({1'b1, x[6:0]}) * 387270501;
        Bit#(5) shift = truncate(140 - biased);
        Int#(31) magnitude = unpack(truncate(scaled >> shift));
        Int#(31) fixedPoint = negative ? -magnitude : magnitude;
        Int#(9) power = truncate(fixedPoint >> 22);
        Bit#(23) significand = exp2Fraction(truncate(pack(fixedPoint)));

        if (power > 127)
            result = 16'h7f80;
        else if (power < -134)
            result = 0;
        else begin
            // Round once, allowing carry into the next exponent. Subnormals
            // share the minimum normal exponent but have no implicit bit.
            Int#(9) e = max(power, -126);
            Bit#(5) drop = truncate(pack(15 + e - power));
            Bit#(24) wide = zeroExtend(significand);
            Bit#(24) last = (wide >> drop) & 1;
            Bit#(24) bias = (1 << (drop - 1)) - 1 + last;
            Bit#(16) rounded = truncate((wide + bias) >> drop);
            result = (zeroExtend(pack(e + 126)) << 7) + rounded;
        end
    end
    return result;
endfunction

(* noinline *)
function Bit#(256) bf16VectorExp(Bit#(256) row);
    Vector#(16, Bit#(16)) lanes = unpack(row);
    return pack(map(bf16Exp, lanes));
endfunction

endpackage
