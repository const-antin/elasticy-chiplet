package PipelinedReduction;
import Vector::*;
import FIFOF::*;
import RWire::*;
import Assert::*;
import Types::*;
import Parameters::*;
import BF16Arithmetic::*;
import PipelinedBF16::*;

// Sixteen independent row/column sums; one ordered addition per lane/stage.
// Consumed operand planes are shifted away, allowing their registers to prune.
(* noinline *)
function BF16Vector bf16SumStep(BF16Vector sums, BF16Vector values);
    BF16Vector result = 0;
    for (Integer i=0; i<valueOf(TILE_SIZE); i=i+1)
        result[i*16+15:i*16] = bf16Add(sums[i*16+15:i*16], values[i*16+15:i*16]);
    return result;
endfunction

typedef struct {
    BF16Vector sums;
    Bool columns;
    MatmulToken token;
} ReductionResult deriving (Bits);
typedef struct {
    Tile remaining;
    ReductionResult result;
    Bit#(1) owner;
} ReductionState deriving (Bits);
typedef UInt#(TLog#(TAdd#(TILE_SIZE,3))) ReductionCredits;

function ChannelMessageBits reductionMessage(ReductionResult result);
    Tile tile = 0;
    Integer n = valueOf(TILE_SIZE);
    for (Integer row=0; row<n; row=row+1)
        for (Integer col=0; col<n; col=col+1) begin
            Bit#(16) value = result.columns
                ? result.sums[col*16+15:col*16] : result.sums[row*16+15:row*16];
            tile[(row*n+col)*16+15:(row*n+col)*16] = value;
        end
    return pack(ChannelMessage {id:result.token.id,
        body:result.token.end_token ? tagged Tag_EndToken :
            tagged Tag_Data tuple3(tagged Tag_Tile tile, result.token.st, result.token.t_st)});
endfunction

interface BF16ReductionPort;
    method Action request(Bool active);
    method Action enq(Tile tile, Bool columns, MatmulToken token);
    method Maybe#(ChannelMessageBits) result;
    method Action deq;
    method Action clear;
endinterface

// Reserve an output slot BEFORE admission. Per-client compact result queues
// prevent a blocked earlier CU stage from trapping later-stage results behind
// its own output. Credits cover both in-flight work and queued results.
// Two slots beyond arithmetic depth cover the output register and registered
// credit return, preserving aggregate II=1 without a readiness ripple.
module mkBF16SumServer(Vector#(clients, BF16ReductionPort));
    staticAssert(valueOf(clients)>=1 && valueOf(clients)<=2, "one or two reduction clients required");
    Integer depth = valueOf(TILE_SIZE);
    Integer capacity = depth+2;
    Vector#(TILE_SIZE, Reg#(Bool)) valid <- replicateM(mkReg(False));
    Vector#(TILE_SIZE, Reg#(ReductionState)) stages <- replicateM(mkRegU);
    Vector#(clients, FIFOF#(ReductionResult)) results <- replicateM(mkSizedFIFOF(capacity));
    Vector#(clients, Reg#(ReductionCredits)) used <- replicateM(mkReg(0));
    Vector#(clients, Wire#(Bool)) requests <- replicateM(mkDWire(False));
    Vector#(clients, PulseWire) clearing <- replicateM(mkPulseWire);
    Vector#(clients, PulseWire) accepted <- replicateM(mkPulseWire);
    Vector#(clients, PulseWire) consumed <- replicateM(mkPulseWire);
    RWire#(ReductionState) incoming <- mkRWire;
    PulseWire retired <- mkPulseWire;
    Reg#(Bit#(1)) preferred <- mkReg(0);

    function Bool keep(ReductionState value);
        Bool live = True;
        for (Integer i=0; i<valueOf(clients); i=i+1)
            live = live && !(value.owner==fromInteger(i) && clearing[i]);
        return live;
    endfunction
    function ReductionState advance(ReductionState value);
        value.result.sums = bf16SumStep(value.result.sums, truncate(value.remaining));
        value.remaining = value.remaining >> (valueOf(TILE_SIZE)*16);
        return value;
    endfunction
    Bool moving = !valid[depth-1] || !keep(stages[depth-1]) || retired;
    rule shift;
        if (moving) begin
            Bool firstValid = False;
            if (incoming.wget matches tagged Valid .v) begin
                firstValid = keep(v);
                stages[0] <= advance(v);
            end
            valid[0] <= firstValid;
            for (Integer i=1; i<depth; i=i+1) begin
                valid[i] <= valid[i-1] && keep(stages[i-1]);
                if (valid[i-1]) stages[i] <= advance(stages[i-1]);
            end
        end else begin
            for (Integer i=0; i<depth; i=i+1)
                if (!keep(stages[i])) valid[i] <= False;
        end
    endrule

    Vector#(clients, Bool) eligible = newVector;
    for (Integer i=0; i<valueOf(clients); i=i+1)
        eligible[i] = requests[i] && !clearing[i] && used[i]<fromInteger(capacity);
    Vector#(clients, BF16ReductionPort) ports = newVector;
    for (Integer i=0; i<valueOf(clients); i=i+1) begin
        Bool granted = eligible[i];
        if (valueOf(clients)==2)
            granted = granted && (!eligible[1-i] || preferred==fromInteger(i));
        rule deliver(valid[depth-1] && stages[depth-1].owner==fromInteger(i) && !clearing[i]);
            results[i].enq(stages[depth-1].result);
            retired.send;
        endrule
        rule count;
            if (clearing[i]) used[i] <= 0;
            else begin
                if (accepted[i] && !consumed[i]) used[i] <= used[i]+1;
                if (!accepted[i] && consumed[i]) used[i] <= used[i]-1;
            end
        endrule
        ports[i] = interface BF16ReductionPort;
            method Action request(Bool active); requests[i] <= active; endmethod
            method Action enq(Tile tile, Bool columns, MatmulToken token) if (granted && moving);
                // A plane supplies element k from all sixteen reductions.
                Tile planes = 0;
                Integer n = valueOf(TILE_SIZE);
                for (Integer k=0; k<n; k=k+1)
                    for (Integer lane=0; lane<n; lane=lane+1) begin
                        Bit#(16) value = columns
                            ? tile[(k*n+lane)*16+15:(k*n+lane)*16]
                            : tile[(lane*n+k)*16+15:(lane*n+k)*16];
                        planes[(k*n+lane)*16+15:(k*n+lane)*16] = value;
                    end
                incoming.wset(ReductionState {remaining:planes, owner:fromInteger(i),
                    result:ReductionResult {sums:0, columns:columns, token:token}});
                accepted[i].send;
                preferred <= fromInteger(1-i);
            endmethod
            method Maybe#(ChannelMessageBits) result;
                // Expose pre-edge contents; the client suppresses its output
                // during configuration. Reading may precede same-cycle clear.
                return results[i].notEmpty
                    ? tagged Valid reductionMessage(results[i].first) : tagged Invalid;
            endmethod
            method Action deq if (!clearing[i]);
                results[i].deq;
                consumed[i].send;
            endmethod
            method Action clear;
                clearing[i].send;
                results[i].clear;
            endmethod
        endinterface;
    end
    return ports;
endmodule

(* synthesize *)
module mkBF16SumSingle(BF16ReductionPort);
    Vector#(1, BF16ReductionPort) ports <- mkBF16SumServer;
    return ports[0];
endmodule
interface BF16ReductionShared;
    interface Vector#(2, BF16ReductionPort) ports;
endinterface
(* synthesize *)
module mkBF16SumShared(BF16ReductionShared);
    let clients <- mkBF16SumServer;
    interface ports = clients;
endmodule
endpackage
