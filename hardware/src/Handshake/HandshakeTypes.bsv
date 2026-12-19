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
    PortID requester_port; // output port of the requesting unit (for direct response dispatch)
    Location target_location; // physical location of the target (from the requester's config target)
    Bool route_yx; // 0 = XY (X-first), 1 = YX (Y-first); return credits use !route_yx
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

// Shared public handshake views exposed by every reconfigurable group module.
// Moved here (from each group) so a single fabric bridge can wire them uniformly.
interface GetPortResponse;
    method ActionValue#(ResponseChannel) get_port_response();
    method Bool has_port_response();
endinterface

interface PublicOutputHandshake;
    method Action put_response(ResponseChannel response);
    method ActionValue#(RequestChannel) get_next_request_to_scheduler();
    method Bool has_next_request_to_scheduler();
endinterface

