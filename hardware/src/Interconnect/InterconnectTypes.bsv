import Types::*;
import Parameters::*;

typedef 14 INTERCONNECT_CREDIT_SLOTS;   // [T1] DEFAULT RESTORED. This is the buffer the layernorm
// fast path actually relies on (no PMU on that edge, group FIFOs depth 2,
// FIFO_CAP 2), and 14 slots absorb ~25 tiles. A layernorm row is hidden_dim/16
// tiles: 16 at hidden 256 (drains), 32 at hidden 512, 128 in the full layer.
// Raising this to 48 measurably unfroze the pipeline (rank-2 feeders went from
// served=24 stuck to served=512/264/200) and moved the wedge 5,994 -> 9,862.
// NOT landed as a default: it is a 3.4x area cost on every link and really a
// workaround for missing PMU buffering on reconvergent paths. See CHECKLIST T1.

typedef UInt#(4) CreditCount;   // [T1] must be widened along with
// INTERCONNECT_CREDIT_SLOTS: 4 bits tops out at 15, so any value above that
// silently wraps. 48 needs UInt#(7); 192 needs UInt#(9).

typedef struct {
    XLoc x;
    YLoc y;
    Bool route_yx;
    ChannelMessageBits data;
} DataWithTarget deriving (Bits, FShow);

typedef struct {
    XLoc src_x;
    YLoc src_y;
    XLoc x;
    YLoc y;
    Bool route_yx;
    data_t data;
} Flit#(type data_t) deriving (Bits, FShow);

typedef void Credit;

typedef Flit#(ChannelMessageBits) DataFlit;
typedef Flit#(Credit) CreditFlit;

// Virtual channel types
typedef Bit#(TLog#(NUM_PORTS)) VCID;

typedef struct {
    VCID vc;         // router buffer lane; not an endpoint identity
    PortID source_port; // originating unit output, independent of allocated VC
    PortID eject_port; // destination input port at the destination node
    XLoc src_x;
    YLoc src_y;
    XLoc x;
    YLoc y;
    Bool route_yx;
    data_t data;
} VCFlit#(type data_t) deriving (Bits, FShow);

typedef VCFlit#(ChannelMessageBits) VCDataFlit;
typedef VCFlit#(Credit) VCCreditFlit;
