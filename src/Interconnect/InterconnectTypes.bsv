import Types::*;

typedef 20 IC_MAX_WIDTH;
typedef 5 IC_MAX_HEIGHT;
typedef UInt#(4) CreditCount;

typedef UInt#(TLog#(IC_MAX_WIDTH)) XLoc;
typedef UInt#(TLog#(IC_MAX_HEIGHT)) YLoc;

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
