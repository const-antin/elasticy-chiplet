import Parameters::*;
import Vector::*;

// Orthogonal controls, not a union of operator implementations. The streaming
// engine never sees a legacy node tag. All fields and state are narrow.
typedef enum { MetaTransfer, MetaCount, MetaRepeat, MetaReference,
    MetaChunk, MetaGridChunk, MetaGather, MetaMerge, MetaContexts,
    MetaMarkers } MetaFlow deriving(Bits, Eq, FShow);
typedef enum { MetaSingle, MetaMulticast, MetaAlternateOutput,
    MetaAlternateInput, MetaGridScatter, MetaRoundRobinInput,
    MetaStepScatter, MetaStepInput, MetaPair, MetaPartition }
    MetaRoute deriving(Bits, Eq, FShow);
typedef enum { MetaCopy, MetaPromote, MetaFlatten, MetaClamp }
    MetaStopOp deriving(Bits, Eq, FShow);
typedef enum { MetaKeep, MetaLogicalLast, MetaIndexFilter }
    MetaPredicate deriving(Bits, Eq, FShow);

typedef struct {
    MetaFlow flow;
    MetaRoute route;
    MetaStopOp stop_op;
    MetaPredicate predicate;
    StopToken rank;
    Bool triggered;
    Bool dynamic_count;
    Bool inclusive;
    Bool pad_enabled;
    Bool reference_skip;
    Scalar fill;
    StopToken initial_st;
    TileSt initial_tst;
    Vector#(8, UInt#(32)) parameters;
    Vector#(NUM_PORTS, Maybe#(LocalPortID)) inputs;
    Vector#(NUM_PORTS, Maybe#(LocalPortID)) outputs;
} MetaInstruction deriving(Bits, Eq, FShow);

function MetaInstruction defaultMetaInstruction();
    return MetaInstruction { flow: MetaTransfer, route: MetaSingle,
        stop_op: MetaCopy, predicate: MetaKeep, rank: 0,
        triggered: False, dynamic_count: False, inclusive: False,
        pad_enabled: False, reference_skip: False, fill: 0,
        initial_st: 0, initial_tst: 0, parameters: replicate(0),
        inputs: replicate(tagged Invalid), outputs: replicate(tagged Invalid) };
endfunction

function Bit#(NUM_PORTS) metaEnabled(Vector#(NUM_PORTS, Maybe#(LocalPortID)) ports);
    Bit#(NUM_PORTS) result = 0;
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
        result[i] = pack(isValid(ports[i]));
    return result;
endfunction

// Logical rotating/gathering lanes are a prefix; physical port numbers may
// be any permutation. Avoid a shift by NUM_PORTS when all lanes are active.
function Bit#(NUM_PORTS) metaPrefixMask(UInt#(32) count);
    Bit#(NUM_PORTS) mask = 0;
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
        if (fromInteger(i) < count) mask[i] = 1;
    return mask;
endfunction

// Reject unsupported compositions instead of silently ignoring controls.
// Sequencers share scalar generation, multicast and final stop-token editing;
// index-pair predicates and rotating routes are transport recurrences.
function Bool validMetaInstruction(MetaInstruction c);
    Bool ok = True;
    if (c.flow != MetaTransfer) begin
        ok = c.predicate == MetaKeep && (c.route == MetaSingle || c.route == MetaMulticast);
        if (c.flow == MetaMerge || c.flow == MetaContexts) ok = ok && c.route == MetaSingle;
    end else if (c.predicate != MetaKeep)
        ok = c.route == MetaSingle || c.route == MetaMulticast;
    Bit#(NUM_PORTS) ins = metaEnabled(c.inputs);
    Bit#(NUM_PORTS) outs = metaEnabled(c.outputs);
    UInt#(32) lanes = c.parameters[0];
    Bool lane_count_ok = lanes > 0 && lanes <= fromInteger(valueOf(NUM_PORTS));
    if (c.flow == MetaTransfer) begin
        case (c.route)
            MetaSingle, MetaMulticast: begin
                ok = ok && ins == (c.predicate == MetaIndexFilter ? 3 : 1);
                // A zero-output single transfer is the Printer/sink.
                if (c.route == MetaSingle) ok = ok && (outs & ~1) == 0;
            end
            MetaAlternateOutput: ok = ok && ins == 1 && outs == 3;
            MetaAlternateInput: ok = ok && ins == 3 && outs == 1;
            MetaPair: ok = ok && ins == 3 && outs == 3;
            // Partition output holes name unselected buckets, so are legal.
            MetaPartition: ok = ok && ins == 3;
            MetaGridScatter, MetaStepScatter:
                ok = ok && ins == 1 && lane_count_ok && outs == metaPrefixMask(lanes);
            MetaRoundRobinInput, MetaStepInput:
                ok = ok && lane_count_ok && ins == metaPrefixMask(lanes) && outs == 1;
        endcase
    end else begin
        case (c.flow)
            MetaCount: ok = ok && ins == (c.triggered ? 1 : 0);
            MetaRepeat, MetaChunk, MetaGridChunk, MetaMarkers: ok = ok && ins == 1;
            MetaReference: ok = ok && ins == 3;
            MetaGather: begin
                UInt#(32) buckets = c.parameters[2];
                ok = ok && buckets > 0 && buckets < fromInteger(valueOf(NUM_PORTS)) &&
                    ins == metaPrefixMask(buckets + 1);
            end
            MetaMerge: begin
                // Selector inputs 2/3 exist exactly when their control bits
                // request a selector for data inputs 0/1.
                Bit#(NUM_PORTS) selectors = truncate(pack(c.parameters[2]));
                ok = ok && c.parameters[2] <= 3 && ins == (3 | (selectors << 2));
            end
            MetaContexts: begin
                if (c.parameters[1] == 1) ok = ok && ins == 2 &&
                    lanes > 0 && lanes <= 256 && c.parameters[2] > 0 &&
                    c.parameters[2] % lanes == 0 && c.parameters[3] > 0 && c.parameters[3] <= 65535 &&
                    c.parameters[5] == 0;
                else begin
                    if (c.parameters[5] > 0)
                        ok = ok && c.parameters[1] == 0 && ins == 6 &&
                            c.parameters[4] == 1 && outs == 3 &&
                            lanes > 0 && lanes <= 256 && lanes % c.parameters[5] == 0;
                    else
                        ok = ok && c.parameters[1] == 0 && ins == 7;
                end
            end
            default: ok = False;
        endcase
        if (c.flow == MetaMerge || c.flow == MetaContexts)
            ok = ok && (outs == 1 || outs == 3);
        else if (c.route == MetaSingle)
            // These recurrences generate logical result 0, even when their
            // data output is remapped to a different physical port.
            ok = ok && outs == 1;
        // Multicast explicitly copies result 0 to any enabled output mask.
    end
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
        for (Integer j = i + 1; j < valueOf(NUM_PORTS); j = j + 1)
            if (isValid(c.outputs[i]) && c.outputs[i] == c.outputs[j]) ok = False;
    return ok;
endfunction
