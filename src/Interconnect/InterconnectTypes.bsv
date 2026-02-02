import Types::*;
import Parameters::*;

typedef 14 INTERCONNECT_CREDIT_SLOTS;

typedef UInt#(4) CreditCount;

typedef struct {
    XLoc x;
    YLoc y;
    ChannelMessage data;
} DataWithTarget deriving (Bits, FShow);

typedef struct {
    XLoc src_x;
    YLoc src_y;
    XLoc x;
    YLoc y;
    data_t data;
} Flit#(type data_t) deriving (Bits, FShow);

typedef void Credit;

typedef Flit#(ChannelMessage) DataFlit;
typedef Flit#(Credit) CreditFlit;
