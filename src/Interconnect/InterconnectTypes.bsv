import Types::*;
import Parameters::*;

typedef 14 INTERCONNECT_CREDIT_SLOTS;

typedef UInt#(4) CreditCount;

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
