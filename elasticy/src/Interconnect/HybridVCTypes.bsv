`ifdef HYBRID_STREAMING_SETUP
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

// Boundary-only buffering for a pipelined forward/return credit loop.
// Connection bookkeeping and interior router banks remain independent.
`ifndef HYBRID_BOUNDARY_EXTRA_SLOTS
`define HYBRID_BOUNDARY_EXTRA_SLOTS 1
`endif
typedef `HYBRID_BOUNDARY_EXTRA_SLOTS HybridBoundaryExtraSlots;
typedef TAdd#(HybridVCDepth, HybridBoundaryExtraSlots) HybridBoundaryDataWindow;
// The pipelined implementation uses one FIFO per VC, each large enough for
// the full credit window. Bank slots are separately allocated but share that
// window; this avoids relying on a same-cycle pop from a full FIFO.
typedef TMul#(HybridDataVCs, TAdd#(HybridBoundaryExtraSlots,
    TMul#(TMin#(1,TSub#(HybridBoundaryExtraSlots,1)),HybridVCDepth))) HybridBoundarySkidSlots;
typedef TMul#(HybridBoundaryExtraSlots, TMin#(1,TSub#(HybridBoundaryExtraSlots,1))) HybridBoundaryControlExtra;
typedef TAdd#(HybridControlDepth, HybridBoundaryControlExtra) HybridBoundaryControlWindow;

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
// The optional fifth routed port joins the upper router to its local mesh.
// Endpoint ports remain four stream ports; they are not physical mesh ports.
`ifdef HYBRID_HIERARCHICAL
 typedef 5 HybridMeshPorts;
 typedef enum { HNorth, HSouth, HWest, HEast, HGateway, HLocal }
`else
 typedef 4 HybridMeshPorts;
 typedef enum { HNorth, HSouth, HWest, HEast, HLocal }
`endif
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
    UInt#(8) request_ctr;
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
    HEndpointRequest, HEndpointResponse, HArm, HInitialMode, HEndpointTerminate, HStreamResponse, HStreamGrant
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
    Bool target_upper;
    Bool waiter_upper;
} HybridControl deriving (Bits, Eq, FShow);

function HybridDirection hybridFlatRoute(Location here, Location target, Bool reverse_path);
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

// Each chiplet's upper router / COMM collective sits at its top-left corner
// (chip_x * HYBRID_LOCAL_WIDTH, chip_y * HYBRID_LOCAL_HEIGHT), directly above
// the local gateway router at (0,0) with no extra address column. Local vs
// upper control-plane identity is carried explicitly by target_upper/waiter_upper.
`ifdef HYBRID_HIERARCHICAL
`ifndef HYBRID_LOCAL_WIDTH
`define HYBRID_LOCAL_WIDTH 9
`endif
`ifndef HYBRID_LOCAL_HEIGHT
`define HYBRID_LOCAL_HEIGHT 10
`endif
function Bool hybridUpper(Location loc);
    return loc.x % fromInteger(`HYBRID_LOCAL_WIDTH) == 0
        && loc.y % fromInteger(`HYBRID_LOCAL_HEIGHT) == 0;
endfunction
function Location hybridOrigin(Location loc);
    return Location {x:(loc.x / fromInteger(`HYBRID_LOCAL_WIDTH)) * fromInteger(`HYBRID_LOCAL_WIDTH),
                     y:(loc.y / fromInteger(`HYBRID_LOCAL_HEIGHT)) * fromInteger(`HYBRID_LOCAL_HEIGHT)};
endfunction
`else
function Bool hybridUpper(Location loc) = False;
`endif

function HybridDirection hybridRoute(Location here, Location target, Bool reverse_path);
`ifdef HYBRID_HIERARCHICAL
    let origin=hybridOrigin(here);
    let remote=hybridOrigin(target);
    HybridDirection route=HLocal;
    if (origin != remote || hybridUpper(target)) begin
        route=here==origin ? HGateway : hybridFlatRoute(here,origin,reverse_path);
    end else if (here != target) begin
        route=hybridFlatRoute(here,target,reverse_path);
    end
    return route;
`else
    return hybridFlatRoute(here,target,reverse_path);
`endif
endfunction

function HybridDirection hybridUpperRoute(Location here, Location target, Bool reverse_path);
`ifdef HYBRID_HIERARCHICAL
    let origin=hybridOrigin(here);
    let remote=hybridOrigin(target);
    HybridDirection route=HLocal;
    if (here != target) begin
        route=origin==remote ? HGateway : hybridFlatRoute(origin,remote,reverse_path);
    end
    return route;
`else
    return hybridFlatRoute(here,target,reverse_path);
`endif
endfunction

function HybridDirection hybridControlRoute(Location here, Location target, Bool target_upper, Bool reverse_path);
`ifdef HYBRID_HIERARCHICAL
    let origin=hybridOrigin(here);
    let remote=hybridOrigin(target);
    HybridDirection route=HLocal;
    if (origin != remote || target_upper) begin
        route=here==origin ? HGateway : hybridFlatRoute(here,origin,reverse_path);
    end else if (here != target) begin
        route=hybridFlatRoute(here,target,reverse_path);
    end
    return route;
`else
    return hybridFlatRoute(here,target,reverse_path);
`endif
endfunction

function HybridDirection hybridUpperControlRoute(Location here, Location target, Bool target_upper, Bool reverse_path);
`ifdef HYBRID_HIERARCHICAL
    let origin=hybridOrigin(here);
    let remote=hybridOrigin(target);
    HybridDirection route=HLocal;
    if (origin != remote) begin
        route=hybridFlatRoute(origin,remote,reverse_path);
    end else if (!target_upper || here != target) begin
        route=HGateway;
    end
    return route;
`else
    return hybridFlatRoute(here,target,reverse_path);
`endif
endfunction

function Location hybridNextHop(Location here, Location target, Bool reverse_path);
    Location next=here;
    let route=hybridRoute(here,target,reverse_path);
    case (route)
        HNorth: next.y=here.y-1;
        HSouth: next.y=here.y+1;
        HWest: next.x=here.x-1;
        HEast: next.x=here.x+1;
`ifdef HYBRID_HIERARCHICAL
        HGateway: next=hybridOrigin(here);
`endif
        default: next=here;
    endcase
    return next;
endfunction

function Location hybridUpperNextHop(Location here, Location target, Bool reverse_path);
    Location next=here;
    let route=hybridUpperRoute(here,target,reverse_path);
`ifdef HYBRID_HIERARCHICAL
    XLoc dx=fromInteger(`HYBRID_LOCAL_WIDTH);
    YLoc dy=fromInteger(`HYBRID_LOCAL_HEIGHT);
`else
    XLoc dx=1;
    YLoc dy=1;
`endif
    case (route)
        HNorth: next.y=here.y-dy;
        HSouth: next.y=here.y+dy;
        HWest: next.x=here.x-dx;
        HEast: next.x=here.x+dx;
`ifdef HYBRID_HIERARCHICAL
        HGateway: next=hybridOrigin(here);
`endif
        default: next=here;
    endcase
    return next;
endfunction

endpackage

`else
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

// Boundary-only buffering for a pipelined forward/return credit loop.
// Connection bookkeeping and interior router banks remain independent.
`ifndef HYBRID_BOUNDARY_EXTRA_SLOTS
`define HYBRID_BOUNDARY_EXTRA_SLOTS 1
`endif
typedef `HYBRID_BOUNDARY_EXTRA_SLOTS HybridBoundaryExtraSlots;
typedef TAdd#(HybridVCDepth, HybridBoundaryExtraSlots) HybridBoundaryDataWindow;
// The pipelined implementation uses one FIFO per VC, each large enough for
// the full credit window. Bank slots are separately allocated but share that
// window; this avoids relying on a same-cycle pop from a full FIFO.
typedef TMul#(HybridDataVCs, TAdd#(HybridBoundaryExtraSlots,
    TMul#(TMin#(1,TSub#(HybridBoundaryExtraSlots,1)),HybridVCDepth))) HybridBoundarySkidSlots;
typedef TMul#(HybridBoundaryExtraSlots, TMin#(1,TSub#(HybridBoundaryExtraSlots,1))) HybridBoundaryControlExtra;
typedef TAdd#(HybridControlDepth, HybridBoundaryControlExtra) HybridBoundaryControlWindow;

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
// The optional fifth routed port joins the upper router to its local mesh.
// Endpoint ports remain four stream ports; they are not physical mesh ports.
`ifdef HYBRID_HIERARCHICAL
 typedef 5 HybridMeshPorts;
 typedef enum { HNorth, HSouth, HWest, HEast, HGateway, HLocal }
`else
 typedef 4 HybridMeshPorts;
 typedef enum { HNorth, HSouth, HWest, HEast, HLocal }
`endif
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
    Bool target_upper;
    Bool waiter_upper;
} HybridControl deriving (Bits, Eq, FShow);

function HybridDirection hybridFlatRoute(Location here, Location target, Bool reverse_path);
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

// Each chiplet's upper router / COMM collective sits at its top-left corner
// (chip_x * HYBRID_LOCAL_WIDTH, chip_y * HYBRID_LOCAL_HEIGHT), directly above
// the local gateway router at (0,0) with no extra address column. Local vs
// upper control-plane identity is carried explicitly by target_upper/waiter_upper.
`ifdef HYBRID_HIERARCHICAL
`ifndef HYBRID_LOCAL_WIDTH
`define HYBRID_LOCAL_WIDTH 9
`endif
`ifndef HYBRID_LOCAL_HEIGHT
`define HYBRID_LOCAL_HEIGHT 10
`endif
function Bool hybridUpper(Location loc);
    return loc.x % fromInteger(`HYBRID_LOCAL_WIDTH) == 0
        && loc.y % fromInteger(`HYBRID_LOCAL_HEIGHT) == 0;
endfunction
function Location hybridOrigin(Location loc);
    return Location {x:(loc.x / fromInteger(`HYBRID_LOCAL_WIDTH)) * fromInteger(`HYBRID_LOCAL_WIDTH),
                     y:(loc.y / fromInteger(`HYBRID_LOCAL_HEIGHT)) * fromInteger(`HYBRID_LOCAL_HEIGHT)};
endfunction
`else
function Bool hybridUpper(Location loc) = False;
`endif

function HybridDirection hybridRoute(Location here, Location target, Bool reverse_path);
`ifdef HYBRID_HIERARCHICAL
    let origin=hybridOrigin(here);
    let remote=hybridOrigin(target);
    HybridDirection route=HLocal;
    if (origin != remote || hybridUpper(target)) begin
        route=here==origin ? HGateway : hybridFlatRoute(here,origin,reverse_path);
    end else if (here != target) begin
        route=hybridFlatRoute(here,target,reverse_path);
    end
    return route;
`else
    return hybridFlatRoute(here,target,reverse_path);
`endif
endfunction

function HybridDirection hybridUpperRoute(Location here, Location target, Bool reverse_path);
`ifdef HYBRID_HIERARCHICAL
    let origin=hybridOrigin(here);
    let remote=hybridOrigin(target);
    HybridDirection route=HLocal;
    if (here != target) begin
        route=origin==remote ? HGateway : hybridFlatRoute(origin,remote,reverse_path);
    end
    return route;
`else
    return hybridFlatRoute(here,target,reverse_path);
`endif
endfunction

function HybridDirection hybridControlRoute(Location here, Location target, Bool target_upper, Bool reverse_path);
`ifdef HYBRID_HIERARCHICAL
    let origin=hybridOrigin(here);
    let remote=hybridOrigin(target);
    HybridDirection route=HLocal;
    if (origin != remote || target_upper) begin
        route=here==origin ? HGateway : hybridFlatRoute(here,origin,reverse_path);
    end else if (here != target) begin
        route=hybridFlatRoute(here,target,reverse_path);
    end
    return route;
`else
    return hybridFlatRoute(here,target,reverse_path);
`endif
endfunction

function HybridDirection hybridUpperControlRoute(Location here, Location target, Bool target_upper, Bool reverse_path);
`ifdef HYBRID_HIERARCHICAL
    let origin=hybridOrigin(here);
    let remote=hybridOrigin(target);
    HybridDirection route=HLocal;
    if (origin != remote) begin
        route=hybridFlatRoute(origin,remote,reverse_path);
    end else if (!target_upper || here != target) begin
        route=HGateway;
    end
    return route;
`else
    return hybridFlatRoute(here,target,reverse_path);
`endif
endfunction

function Location hybridNextHop(Location here, Location target, Bool reverse_path);
    Location next=here;
    let route=hybridRoute(here,target,reverse_path);
    case (route)
        HNorth: next.y=here.y-1;
        HSouth: next.y=here.y+1;
        HWest: next.x=here.x-1;
        HEast: next.x=here.x+1;
`ifdef HYBRID_HIERARCHICAL
        HGateway: next=hybridOrigin(here);
`endif
        default: next=here;
    endcase
    return next;
endfunction

function Location hybridUpperNextHop(Location here, Location target, Bool reverse_path);
    Location next=here;
    let route=hybridUpperRoute(here,target,reverse_path);
`ifdef HYBRID_HIERARCHICAL
    XLoc dx=fromInteger(`HYBRID_LOCAL_WIDTH);
    YLoc dy=fromInteger(`HYBRID_LOCAL_HEIGHT);
`else
    XLoc dx=1;
    YLoc dy=1;
`endif
    case (route)
        HNorth: next.y=here.y-dy;
        HSouth: next.y=here.y+dy;
        HWest: next.x=here.x-dx;
        HEast: next.x=here.x+dx;
`ifdef HYBRID_HIERARCHICAL
        HGateway: next=hybridOrigin(here);
`endif
        default: next=here;
    endcase
    return next;
endfunction

endpackage

`endif
