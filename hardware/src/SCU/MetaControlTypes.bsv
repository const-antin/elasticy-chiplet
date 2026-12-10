import Parameters::*;
import Vector::*;
import MetaInstructions::*;

// This package intentionally cannot import Types: no Tile/Data/ChannelMessage
// value is available to any controller, even as a field of a larger record.
typedef struct {
    Bool valid;
    Bool data_token;
    Bool end_token;
    Bool tile_payload;
    StopToken st;
    TileSt tst;
    UInt#(32) low;
    Bit#(256) selector;
    GlobalPortID id;
} MetaHeader deriving(Bits, Eq, FShow);

typedef struct {
    Vector#(8, UInt#(32)) r;
    Bit#(256) mask;
    Bit#(256) contexts;
    Bit#(NUM_PORTS) ended;
    UInt#(3) phase;
    Bool locked;
    GlobalPortID saved_id;
    StopToken saved_st;
    TileSt saved_tst;
} MetaState deriving(Bits, Eq, FShow);

typedef enum { MetaForwardPayload, MetaFillPayload, MetaIntegerPayload,
    MetaSelectorPayload, MetaEndPayload } MetaPayloadSource deriving(Bits, Eq, FShow);
typedef enum { MetaPreserveReference, MetaClearReference, MetaFreeReference }
    MetaReferenceOp deriving(Bits, Eq, FShow);
typedef struct {
    MetaPayloadSource payload;
    LocalPortID input_port;
    Bit#(256) value;
    StopToken st;
    TileSt tst;
    GlobalPortID id;
    MetaReferenceOp reference_op;
} MetaResult deriving(Bits, Eq, FShow);

typedef struct {
    Bool valid;
    Bit#(NUM_PORTS) offers;
    Bit#(NUM_PORTS) consume;
    Vector#(NUM_PORTS, MetaResult) results;
    MetaState next_state;
    // Background narrow drains can progress independently of output commit.
    MetaState idle_state;
    Bit#(NUM_PORTS) idle_consume;
    Bool terminal;
} MetaDecision deriving(Bits, Eq, FShow);

function MetaState initialMetaState(GlobalPortID id);
    return MetaState {r: replicate(0), mask: 0, contexts: 0, ended: 0,
        phase: 0, locked: False, saved_id: id, saved_st: 0, saved_tst: 0};
endfunction
function MetaResult metaForward(MetaHeader h, LocalPortID port);
    return MetaResult {payload: h.end_token ? MetaEndPayload : MetaForwardPayload,
        input_port: port, value: 0, st: h.st, tst: h.tst, id: h.id,
        reference_op: MetaPreserveReference};
endfunction
function MetaDecision emptyMetaDecision(MetaState s);
    MetaResult out = MetaResult {payload: MetaForwardPayload, input_port: 0,
        value: 0, st: 0, tst: 0, id: s.saved_id, reference_op: MetaPreserveReference};
    return MetaDecision {valid: False, offers: 0, consume: 0,
        results: replicate(out), next_state: s, idle_state: s,
        idle_consume: 0, terminal: False};
endfunction
function MetaDecision metaEndDecision(MetaState s, Bit#(NUM_PORTS) outputs, GlobalPortID id);
    MetaDecision d = emptyMetaDecision(s);
    d.valid = True; d.terminal = True; d.offers = outputs;
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        d.results[i].payload = MetaEndPayload; d.results[i].id = id;
    end
    return d;
endfunction
function Bit#(NUM_PORTS) metaLane(LocalPortID port);
    return 1 << port;
endfunction
function UInt#(32) metaWrap(UInt#(32) value, UInt#(32) limit);
    return value + 1 >= limit ? 0 : value + 1;
endfunction
