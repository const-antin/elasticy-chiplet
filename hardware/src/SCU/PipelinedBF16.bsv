package PipelinedBF16;
import Vector::*;
import FIFOF::*;
import RWire::*;
import Parameters::*;
import Types::*;
import BF16Arithmetic::*;

// Exactly TILE_SIZE registered arithmetic stages. The output can stall; in
// that case all stages hold, so operands, partial sums and token metadata stay
// aligned. With an accepting output this admits one request every cycle.
// Readiness is a single tail-valid/ack decision, not a ripple through stages.
module mkFoldPipeline#(function state_t advance(Integer stage, state_t value))
    (FIFOF#(state_t)) provisos (Bits#(state_t, state_bits));
    Vector#(TILE_SIZE, Reg#(Bool)) valid <- replicateM(mkReg(False));
    Vector#(TILE_SIZE, Reg#(state_t)) stages <- replicateM(mkRegU);
    RWire#(state_t) incoming <- mkRWire;
    PulseWire retired <- mkPulseWire;
    PulseWire clearing <- mkPulseWire;
    Integer last = valueOf(TILE_SIZE) - 1;
    Bool moving = !valid[last] || retired;
    rule flush(clearing);
        for (Integer i = 0; i < valueOf(TILE_SIZE); i = i + 1) valid[i] <= False;
    endrule
    rule shift(!clearing && moving);
        valid[0] <= isValid(incoming.wget);
        if (incoming.wget matches tagged Valid .v) stages[0] <= advance(0, v);
        for (Integer i = 1; i < valueOf(TILE_SIZE); i = i + 1) begin
            valid[i] <= valid[i-1];
            if (valid[i-1]) stages[i] <= advance(i, stages[i-1]);
        end
    endrule
    method Action enq(state_t value) if (!clearing && moving); incoming.wset(value); endmethod
    method Action deq if (!clearing && valid[last]); retired.send; endmethod
    method state_t first if (!clearing && valid[last]); return stages[last]; endmethod
    method Bool notEmpty = !clearing && valid[last];
    method Bool notFull = !clearing && moving;
    method Action clear; clearing.send; endmethod
endmodule

// Keep multiply and add separately rounded, in increasing k order. Replacing
// this with a balanced reduction tree or fused MAC changes BF16 results.
(* noinline *)
function Bit#(16) bf16MacStep(Bit#(16) sum, Bit#(16) a, Bit#(16) b);
    return bf16Add(sum, bf16Mul(a, b));
endfunction

typedef Bit#(TMul#(TILE_SIZE, 16)) BF16Vector;
typedef struct { BF16Vector a; BF16Vector b; Bit#(16) sum; } DotState deriving (Bits);
interface BF16DotPipeline;
    method Action enq(BF16Vector a, BF16Vector b);
    method Bit#(16) first;
    method Action deq;
    method Bool notEmpty;
    method Bool notFull;
    method Action clear;
endinterface
(* synthesize *)
module mkBF16DotPipeline(BF16DotPipeline);
    function DotState step(Integer stage, DotState v);
        return DotState {a: v.a >> 16, b: v.b >> 16,
            sum: bf16MacStep(v.sum, truncate(v.a), truncate(v.b))};
    endfunction
    FIFOF#(DotState) pipe <- mkFoldPipeline(step);
    method Action enq(BF16Vector a, BF16Vector b); pipe.enq(DotState {a:a, b:b, sum:0}); endmethod
    method Bit#(16) first = pipe.first.sum;
    method Action deq = pipe.deq;
    method Bool notEmpty = pipe.notEmpty;
    method Bool notFull = pipe.notFull;
    method Action clear = pipe.clear;
endmodule

typedef struct {
    GlobalPortID id;
    StopToken st;
    StopToken t_st;
    Bool end_token;
} MatmulToken deriving (Bits, Eq, FShow);
typedef struct { Tile a; Tile b; Tile sum; MatmulToken token; } MatmulState deriving (Bits);

// One k plane: all TILE_SIZE^2 output lanes operate in parallel, with one
// multiply followed by one add on each lane's register-to-register path.
(* noinline *)
function Tile matmulMacStep(Tile sum, BF16Vector a, BF16Vector b);
    Tile result = 0;
    Integer n = valueOf(TILE_SIZE);
    for (Integer row = 0; row < n; row = row + 1)
        for (Integer col = 0; col < n; col = col + 1) begin
            Integer at = (row*n+col)*16;
            result[at+15:at] = bf16MacStep(sum[at+15:at], a[row*16+15:row*16], b[col*16+15:col*16]);
        end
    return result;
endfunction
interface BF16MatmulPipeline;
    method Action enq(Tile a, Tile b, Bool transposeB, MatmulToken token);
    method ChannelMessageBits first;
    method Action deq;
    method Bool notEmpty;
    method Bool notFull;
    method Action clear;
endinterface
(* synthesize *)
module mkBF16MatmulPipeline(BF16MatmulPipeline);
    function MatmulState step(Integer stage, MatmulState v);
        Integer rowBits = valueOf(TILE_SIZE)*16;
        return MatmulState {a:v.a >> rowBits, b:v.b >> rowBits,
            sum:matmulMacStep(v.sum, truncate(v.a), truncate(v.b)), token:v.token};
    endfunction
    FIFOF#(MatmulState) pipe <- mkFoldPipeline(step);
    method Action enq(Tile a, Tile b, Bool transposeB, MatmulToken token);
        // Carry each operand once per matrix, not once per output dot. Shift
        // consumed k planes away: BSC can prune the unused high register bits.
        Tile columnsA = 0;
        Tile rowsB = 0;
        Integer n = valueOf(TILE_SIZE);
        for (Integer k = 0; k < n; k = k + 1)
            for (Integer lane = 0; lane < n; lane = lane + 1) begin
                Integer to = (k*n+lane)*16;
                Integer from = (lane*n+k)*16;
                Bit#(16) av = a[from+15:from];
                Bit#(16) bv = b[to+15:to];
                Bit#(16) bt = b[from+15:from];
                columnsA[to+15:to] = av;
                rowsB[to+15:to] = transposeB ? bt : bv;
            end
        pipe.enq(MatmulState {a:columnsA, b:rowsB, sum:0, token:token});
    endmethod
    method ChannelMessageBits first;
        let result = pipe.first;
        return pack(ChannelMessage {id: result.token.id,
            body: result.token.end_token ? tagged Tag_EndToken :
                tagged Tag_Data tuple3(tagged Tag_Tile result.sum, result.token.st, result.token.t_st)});
    endmethod
    method Action deq = pipe.deq;
    method Bool notEmpty = pipe.notEmpty;
    method Bool notFull = pipe.notFull;
    method Action clear = pipe.clear;
endmodule
endpackage
