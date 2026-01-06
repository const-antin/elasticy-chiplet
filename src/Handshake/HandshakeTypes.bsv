import FShow::*;
import Routing::*;
import InterconnectTypes::*;
import Parameters::*;
import Types::*;

// Types for the Address Request Channel
typedef GlobalPortID RequestID;

// Types for the Address Response Channel
typedef struct {
    XLoc x;
    YLoc y;
} Location deriving (Bits, Eq, FShow);

typedef union tagged {
    RequestID Tag_Request;      // Request the location of the target.
    RequestID Tag_Cancel;       // Cancel the connection.
} RequestChannel deriving (Bits, Eq, FShow);

typedef struct {
    GlobalPortID request_id;      // ID of the request that is being responded to.
    Location location;            // Physcial location of the data that is being responded to.
} Response deriving (Bits, Eq, FShow);

typedef union tagged {
    Response Tag_Response;     // Response for a request. This comes from the target node.
    RequestID Tag_Invalidate;  // Invalidates an open channel. This comes from the scheduler.
} ResponseChannel deriving (Bits, Eq, FShow);

typedef ChannelMessageBody Data;
typedef ChannelMessage DataWithVTarget;
typedef DataWithTarget DataWithPTarget;


