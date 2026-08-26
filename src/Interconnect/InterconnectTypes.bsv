import Types::*;
import Parameters::*;

typedef 48 INTERCONNECT_CREDIT_SLOTS;   // [T1] was 14: the layernorm fast path is buffered ONLY by interconnect credits (no PMU on that edge, group FIFOs are depth 2), so it must absorb a full row of x -- num_heads tiles -- while the Accum computes the statistic. 14 slots absorbed ~25 tiles: enough at num_heads=16, not at 32. That is the measured 256-works/512-deadlocks boundary.

typedef UInt#(7) CreditCount;   // [T1] widened with INTERCONNECT_CREDIT_SLOTS: UInt#(4) tops out at 15, so 48 slots would silently wrap.

typedef struct {
    XLoc x;
    YLoc y;
    ChannelMessageBits data;
} DataWithTarget deriving (Bits, FShow);

typedef struct {
    XLoc src_x;
    YLoc src_y;
    XLoc x;
    YLoc y;
    data_t data;
} Flit#(type data_t) deriving (Bits, FShow);

typedef void Credit;

typedef Flit#(ChannelMessageBits) DataFlit;
typedef Flit#(Credit) CreditFlit;

// Virtual channel types
typedef Bit#(TLog#(NUM_PORTS)) VCID;

typedef struct {
    VCID vc;         // source output port i: owns source-side credit counter + mesh buffer lane
    VCID eject_port; // destination input port j: which ext-port to eject on at the destination node
    XLoc src_x;
    YLoc src_y;
    XLoc x;
    YLoc y;
    data_t data;
} VCFlit#(type data_t) deriving (Bits, FShow);

typedef VCFlit#(ChannelMessageBits) VCDataFlit;
typedef VCFlit#(Credit) VCCreditFlit;

// Wide flit: carries up to 2 flits per cycle on a single physical link.
typedef struct {
    VCFlit#(data_t) flit0;
    Maybe#(VCFlit#(data_t)) flit1;
} WideVCFlit#(type data_t) deriving (Bits, FShow);

typedef WideVCFlit#(ChannelMessageBits) WideVCDataFlit;
typedef WideVCFlit#(Credit) WideVCCreditFlit;
