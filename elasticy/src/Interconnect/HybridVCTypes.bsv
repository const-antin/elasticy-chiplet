package HybridVCTypes;
import Parameters::*;
import Types::*;
import HybridVCProtocol::*;

`ifndef HYBRID_DATA_VCS
`define HYBRID_DATA_VCS 5
`endif
`ifndef HYBRID_E2E_VCS
`define HYBRID_E2E_VCS 1
`endif
`ifndef HYBRID_DIRECTION_SLOTS
`define HYBRID_DIRECTION_SLOTS 10
`endif
`ifndef HYBRID_DESTINATION_SLOTS
`define HYBRID_DESTINATION_SLOTS 24
`endif
`ifndef HYBRID_CONTROL_DEPTH
`define HYBRID_CONTROL_DEPTH 2
`endif
// Temporary checked workload bound, independent of mesh size. Counts tracked
// physical source connections per destination input, including private mode
// and completed-generation tombstones; it is not a payload-buffer depth.
`ifndef HYBRID_DESTINATION_CONNECTIONS
`define HYBRID_DESTINATION_CONNECTIONS 20
`endif

typedef `HYBRID_DATA_VCS HybridDataVCs;
typedef `HYBRID_E2E_VCS HybridE2EVCs;
typedef TSub#(HybridDataVCs, HybridE2EVCs) HybridPrivateVCs;
typedef `HYBRID_DIRECTION_SLOTS HybridDirectionSlots;
typedef TDiv#(HybridDirectionSlots, HybridDataVCs) HybridVCDepth;
typedef `HYBRID_DESTINATION_SLOTS HybridDestinationSlots;
typedef `HYBRID_CONTROL_DEPTH HybridControlDepth;
typedef `HYBRID_DESTINATION_CONNECTIONS HybridDestinationConnections;
typedef Bit#(TMax#(1, TLog#(HybridDataVCs))) HybridVCID;

// Router directions are local resource indices, never endpoint port numbers.
typedef enum { HNorth, HSouth, HWest, HEast, HLocal }
    HybridDirection deriving (Bits, Eq, FShow);

typedef struct {
    Location source;
    PortID source_port;
    Location target;
    GlobalPortID target_port;
    HybridCounter generation;
} HybridConnectionKey deriving (Bits, Eq, FShow);

typedef struct {
    HybridConnectionKey key;
    HybridCounter mode_epoch;
    HybridCounter sequence_number;
    HybridCounter allocation_epoch;
    HybridVCID vc;
    Bool private_mode;
    ChannelMessageBits payload;
} HybridDataFlit deriving (Bits, Eq, FShow);

typedef struct {
    HybridConnectionKey owner;
    HybridCounter allocation_epoch;
    HybridVCID next_vc;
    HybridCounter next_allocation_epoch;
} HybridBinding deriving (Bits, Eq, FShow);

typedef struct {
    HybridDirection incoming;
    HybridVCID vc;
    Maybe#(HybridBinding) binding;
} HybridBindingUpdate deriving (Bits, Eq, FShow);

typedef enum {
    HSetup, HCommit, HFallback, HRetry, HCancel, HCancelAck,
    HGrant, HFenceRequest, HFenceResponse, HCloseRequest, HCloseResponse,
    HEndpointRequest, HEndpointResponse, HArm, HInitialMode, HEndpointTerminate
} HybridControlTag deriving (Bits, Eq, FShow);

typedef struct {
    HybridControlTag tag;
    HybridConnectionKey key;
    HybridCounter setup_id;
    HybridCounter mode_epoch;
    HybridCounter count;
    HybridCounter age;
    HybridCounter allocation_epoch;
    HybridVCID vc;
    Location target;
    Location waiter;
    UInt#(8) request_ctr;
    Bool private_possible;
    Bool upgrade;
    Bool reverse_path;
} HybridControl deriving (Bits, Eq, FShow);

function HybridDirection hybridRoute(Location here, Location target, Bool reverse_path);
    HybridDirection result = HLocal;
    if (reverse_path) begin
        if (target.y < here.y) result = HNorth;
        else if (target.y > here.y) result = HSouth;
        else if (target.x < here.x) result = HWest;
        else if (target.x > here.x) result = HEast;
    end else begin
        if (target.x < here.x) result = HWest;
        else if (target.x > here.x) result = HEast;
        else if (target.y < here.y) result = HNorth;
        else if (target.y > here.y) result = HSouth;
    end
    return result;
endfunction

endpackage
