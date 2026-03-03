import FShow::*;
import Routing::*;
import Parameters::*;
import Types::*;
import InterconnectTypes::*;

// Types for the Address Request Channel
typedef GlobalPortID RequestID;

// Types for the Address Response Channel
typedef UInt#(8) RequestCtrType;
typedef struct { 
    RequestID request_id;
    Location location;
    RequestCtrType ctr;
} RequestType deriving (Bits, Eq, FShow);

typedef union tagged {
    RequestType Tag_Request;      // Request the location of the target.
    RequestType Tag_Terminate;       // Cancel the connection.
} RequestChannel deriving (Bits, Eq, FShow);

typedef struct {
    RequestType request;      // ID of the request that is being responded to.
    Location location;            // Physcial location of the data that is being responded to.
} Response deriving (Bits, Eq, FShow);

typedef union tagged {
    Response Tag_Response;     // Response for a request. This comes from the target node.
    RequestID Tag_Reject;  // Invalidates an open channel. This comes from the scheduler.
} ResponseChannel deriving (Bits, Eq, FShow);

typedef ChannelMessageBody Data;
typedef ChannelMessageBits DataWithVTarget;
typedef DataWithTarget DataWithPTarget;


