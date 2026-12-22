`ifdef HYBRID_STREAMING_SETUP
package HybridVCTypes;
import Parameters::*;
import Types::*;
import HybridVCProtocol::*;

`ifndef HYBRID_DATA_VCS
`ifdef HYBRID_HIERARCHICAL
`define HYBRID_DATA_VCS 6
`else
`define HYBRID_DATA_VCS 5
`endif
`endif
`ifndef HYBRID_E2E_VCS
`ifdef HYBRID_HIERARCHICAL
`define HYBRID_E2E_VCS 2
`else
`define HYBRID_E2E_VCS 1
`endif
`endif
`ifndef HYBRID_DIRECTION_SLOTS
`ifdef HYBRID_HIERARCHICAL
`define HYBRID_DIRECTION_SLOTS 12
`else
`define HYBRID_DIRECTION_SLOTS 10
`endif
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
`define HYBRID_BOUNDARY_EXTRA_SLOTS 2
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
typedef 32 HybridContextCount;
typedef UInt#(5) HybridContextID;
typedef UInt#(6) HybridContextRemaining;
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
    Bool route_yx;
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
typedef HybridControl HybridControlWord;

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
`ifdef HYBRID_HIERARCHICAL
`define HYBRID_DATA_VCS 6
`else
`define HYBRID_DATA_VCS 5
`endif
`endif
`ifndef HYBRID_E2E_VCS
`ifdef HYBRID_HIERARCHICAL
`define HYBRID_E2E_VCS 2
`else
`define HYBRID_E2E_VCS 1
`endif
`endif
`ifndef HYBRID_DIRECTION_SLOTS
`ifdef HYBRID_HIERARCHICAL
`define HYBRID_DIRECTION_SLOTS 6
`else
`define HYBRID_DIRECTION_SLOTS 5
`endif
`endif
`ifndef HYBRID_DESTINATION_SLOTS
`define HYBRID_DESTINATION_SLOTS 2
`endif
`ifndef HYBRID_CONTROL_DEPTH
`define HYBRID_CONTROL_DEPTH 2
`endif
`ifndef HYBRID_DESTINATION_CONNECTIONS
`define HYBRID_DESTINATION_CONNECTIONS 20
`endif
`ifndef HYBRID_PENDING_CONNECTIONS
`define HYBRID_PENDING_CONNECTIONS 20
`endif

// Boundary-only buffering for a pipelined forward/return credit loop.
// Connection bookkeeping and interior router banks remain independent.
`ifndef HYBRID_BOUNDARY_EXTRA_SLOTS
`define HYBRID_BOUNDARY_EXTRA_SLOTS 3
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
typedef `HYBRID_PENDING_CONNECTIONS HybridPendingConnections;
typedef 32 HybridContextCount;
typedef UInt#(5) HybridContextID;
typedef UInt#(6) HybridContextRemaining;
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

typedef struct { Location location; PortID port; }
    HybridSourceID deriving (Bits, Eq, FShow);
typedef struct { HybridSourceID source; HybridGeneration generation; Bool route_yx; }
    HybridConnectionID deriving (Bits, Eq, FShow);
typedef struct { HybridConnectionID connection; HybridAttempt attempt; }
    HybridTransaction deriving (Bits, Eq, FShow);

// Full route/application descriptor. Tables store only the fields they need.
typedef struct {
    Location source;
    PortID source_port;
    Location target;
    GlobalPortID target_port;
    HybridGeneration generation;
    Bool route_yx;
} HybridConnectionKey deriving (Bits, Eq, FShow);
function HybridConnectionID hybridConnectionID(HybridConnectionKey k);
    return HybridConnectionID {source:HybridSourceID {location:k.source,port:k.source_port},
        generation:k.generation,route_yx:k.route_yx};
endfunction
function HybridConnectionKey hybridKeyFromID(HybridConnectionID id);
    return HybridConnectionKey {source:id.source.location,source_port:id.source.port,
        generation:id.generation,target:unpack(0),target_port:unpack(0),route_yx:id.route_yx};
endfunction
function HybridTransaction hybridTransaction(HybridConnectionKey k, HybridAttempt attempt);
    return HybridTransaction {connection:hybridConnectionID(k),attempt:attempt};
endfunction

typedef enum { HData, HFenceMarker, HCloseMarker }
    HybridDataKind deriving (Bits, Eq, FShow);
typedef struct {
    HybridConnectionKey key;
    HybridMode mode_epoch;
    HybridCounter sequence_number;
    HybridAttempt setup_id;
    HybridVCID vc;
    Bool private_mode;
    HybridDataKind kind;
    ChannelMessageBits payload;
} HybridDataFlit deriving (Bits, Eq, FShow);

typedef struct {
    HybridTransaction owner;
    HybridVCID next_vc;
} HybridBinding deriving (Bits, Eq, FShow);
typedef union tagged {
    HybridBinding Install;
    HybridTransaction Remove;
} HybridBindingChange deriving (Bits, Eq, FShow);
typedef struct {
    HybridDirection incoming;
    HybridVCID vc;
    HybridBindingChange change;
} HybridBindingUpdate deriving (Bits, Eq, FShow);

// Compact waiter requests have no replay packet or age. Source retains details.
// context_id orders private-VC promotion across contexts (flat within a context).
typedef struct {
    HybridSourceID source;
    HybridAttempt setup_id;
    HybridDirection incoming;
    HybridContextID context_id;
    Bool armed;
} HybridPending deriving (Bits, Eq, FShow);

typedef enum {
    HSetup, HCommit, HFallback, HRetry, HCancel, HCancelAck,
    HGrant, HFenceResponse, HCloseResponse,
    HEndpointRequest, HEndpointResponse, HArm, HInitialMode, HEndpointTerminate,
    HDeferred, HWaiterCancel, HWaiterCancelAck
} HybridControlTag deriving (Bits, Eq, FShow);

// Logical decoded view for routing/controller code. Its Bits instance below
// stores a tagged union, not a concatenation of these fields. Omitted fields
// decode to zero and must not be used by that message's handler.
typedef struct {
    HybridControlTag tag;
    HybridConnectionKey key;
    HybridAttempt setup_id;
    HybridMode mode_epoch;
    HybridCredit count;
    HybridVCID vc;
    Location target;
    Location waiter;
    UInt#(8) request_ctr;
    HybridContextID context_id;
    Bool private_possible;
    Bool upgrade;
    Bool reverse_path;
    Bool target_upper;
    Bool waiter_upper;
} HybridControl deriving (Eq, FShow);
function HybridControl emptyHybridControl;
    return HybridControl {tag:HSetup,key:unpack(0),setup_id:0,mode_epoch:0,
        count:0,vc:0,target:unpack(0),waiter:unpack(0),request_ctr:0,context_id:0,
        private_possible:False,upgrade:False,reverse_path:False,
        target_upper:False,waiter_upper:False};
endfunction
typedef struct { HybridTransaction id; Location destination; PortID port; HybridContextID context_id; Bool upgrade; }
    HybridSetupFields deriving (Bits, Eq, FShow);
typedef struct { HybridTransaction id; HybridVCID vc; Bool upgrade; }
    HybridCommitFields deriving (Bits, Eq, FShow);
typedef struct { HybridTransaction id; Location waiter; Bool waiter_upper; Bool upgrade; }
    HybridFallbackFields deriving (Bits, Eq, FShow);
typedef struct { HybridSourceID source; HybridAttempt attempt; }
    HybridRetryFields deriving (Bits, Eq, FShow);
typedef struct { HybridTransaction id; Location destination; PortID port; HybridContextID context_id; }
    HybridCancelFields deriving (Bits, Eq, FShow);
typedef struct { HybridTransaction id; }
    HybridCancelAckFields deriving (Bits, Eq, FShow);
typedef struct { HybridConnectionID id; HybridMode mode; HybridCredit count; }
    HybridGrantFields deriving (Bits, Eq, FShow);
typedef struct { HybridConnectionID id; HybridMode mode; }
    HybridFenceResponseFields deriving (Bits, Eq, FShow);
typedef struct { HybridConnectionID id; HybridMode mode; }
    HybridCloseResponseFields deriving (Bits, Eq, FShow);
typedef struct { HybridConnectionID id; GlobalPortID port; UInt#(8) counter; }
    HybridEndpointRequestFields deriving (Bits, Eq, FShow);
typedef struct { HybridConnectionID id; }
    HybridEndpointResponseFields deriving (Bits, Eq, FShow);
typedef struct { HybridTransaction id; }
    HybridArmFields deriving (Bits, Eq, FShow);
typedef struct { HybridConnectionID id; GlobalPortID port; Bool private_mode; }
    HybridInitialModeFields deriving (Bits, Eq, FShow);
typedef struct { HybridSourceID source; GlobalPortID port; UInt#(8) counter; }
    HybridEndpointTerminateFields deriving (Bits, Eq, FShow);
typedef struct { HybridTransaction id; Bool upgrade; }
    HybridDeferredFields deriving (Bits, Eq, FShow);
typedef struct { HybridTransaction id; }
    HybridWaiterCancelFields deriving (Bits, Eq, FShow);
typedef struct { HybridTransaction id; }
    HybridWaiterCancelAckFields deriving (Bits, Eq, FShow);
typedef union tagged {
    HybridSetupFields Setup;
    HybridCommitFields Commit;
    HybridFallbackFields Fallback;
    HybridRetryFields Retry;
    HybridCancelFields Cancel;
    HybridCancelAckFields CancelAck;
    HybridGrantFields Grant;
    HybridFenceResponseFields FenceResponse;
    HybridCloseResponseFields CloseResponse;
    HybridEndpointRequestFields EndpointRequest;
    HybridEndpointResponseFields EndpointResponse;
    HybridArmFields Arm;
    HybridInitialModeFields InitialMode;
    HybridEndpointTerminateFields EndpointTerminate;
    HybridDeferredFields Deferred;
    HybridWaiterCancelFields WaiterCancel;
    HybridWaiterCancelAckFields WaiterCancelAck;
} HybridControlBody deriving (Bits, Eq, FShow);
typedef struct { Location target; Bool target_upper; Bool reverse_path; Bool route_yx; HybridControlBody body; }
    HybridControlEncoding deriving (Bits, Eq, FShow);

// Mesh links carry a padded encoded word without per-hop tag repacking.
// Queues store only the meaningful payload; reserved upper bits are zero on output.
// Controller-local interfaces retain the convenient decoded HybridControl view.
typedef Bit#(128) HybridControlWord;
typedef Bit#(SizeOf#(HybridControlEncoding)) HybridControlPayload;

instance Bits#(HybridControl,128);
    function Bit#(128) pack(HybridControl c);
        HybridControlBody body = ?;
        case (c.tag)
            HSetup: body = tagged Setup HybridSetupFields {id:hybridTransaction(c.key,c.setup_id), destination:c.key.target, port:c.key.target_port.pid, context_id:c.context_id, upgrade:c.upgrade};
            HCommit: body = tagged Commit HybridCommitFields {id:hybridTransaction(c.key,c.setup_id), vc:c.vc, upgrade:c.upgrade};
            HFallback: body = tagged Fallback HybridFallbackFields {id:hybridTransaction(c.key,c.setup_id), waiter:c.waiter, waiter_upper:c.waiter_upper, upgrade:c.upgrade};
            HRetry: body = tagged Retry HybridRetryFields {source:hybridConnectionID(c.key).source, attempt:c.setup_id};
            HCancel: body = tagged Cancel HybridCancelFields {id:hybridTransaction(c.key,c.setup_id), destination:c.key.target, port:c.key.target_port.pid, context_id:c.context_id};
            HCancelAck: body = tagged CancelAck HybridCancelAckFields {id:hybridTransaction(c.key,c.setup_id)};
            HGrant: body = tagged Grant HybridGrantFields {id:hybridConnectionID(c.key), mode:c.mode_epoch, count:c.count};
            HFenceResponse: body = tagged FenceResponse HybridFenceResponseFields {id:hybridConnectionID(c.key), mode:c.mode_epoch};
            HCloseResponse: body = tagged CloseResponse HybridCloseResponseFields {id:hybridConnectionID(c.key), mode:c.mode_epoch};
            HEndpointRequest: body = tagged EndpointRequest HybridEndpointRequestFields {id:hybridConnectionID(c.key), port:c.key.target_port, counter:c.request_ctr};
            HEndpointResponse: body = tagged EndpointResponse HybridEndpointResponseFields {id:hybridConnectionID(c.key)};
            HArm: body = tagged Arm HybridArmFields {id:hybridTransaction(c.key,c.setup_id)};
            HInitialMode: body = tagged InitialMode HybridInitialModeFields {id:hybridConnectionID(c.key), port:c.key.target_port, private_mode:c.private_possible};
            HEndpointTerminate: body = tagged EndpointTerminate HybridEndpointTerminateFields {source:hybridConnectionID(c.key).source, port:c.key.target_port, counter:c.request_ctr};
            HDeferred: body = tagged Deferred HybridDeferredFields {id:hybridTransaction(c.key,c.setup_id), upgrade:c.upgrade};
            HWaiterCancel: body = tagged WaiterCancel HybridWaiterCancelFields {id:hybridTransaction(c.key,c.setup_id)};
            HWaiterCancelAck: body = tagged WaiterCancelAck HybridWaiterCancelAckFields {id:hybridTransaction(c.key,c.setup_id)};
        endcase
        return zeroExtend(pack(HybridControlEncoding {target:c.target,target_upper:c.target_upper,reverse_path:c.reverse_path,route_yx:c.key.route_yx,body:body}));
    endfunction
    function HybridControl unpack(Bit#(128) bits);
        HybridControlEncoding w = unpack(truncate(bits));
        HybridControl c = emptyHybridControl;
        c.target=w.target; c.target_upper=w.target_upper; c.reverse_path=w.reverse_path; c.key.route_yx=w.route_yx;
        case (w.body) matches
            tagged Setup .b: begin c.tag=HSetup; c.key = hybridKeyFromID(b.id.connection); c.setup_id=b.id.attempt; c.key.target=b.destination; c.key.target_port.pid=b.port; c.context_id=b.context_id; c.upgrade=b.upgrade; end
            tagged Commit .b: begin c.tag=HCommit; c.key=hybridKeyFromID(b.id.connection); c.setup_id=b.id.attempt; c.vc=b.vc; c.upgrade=b.upgrade; end
            tagged Fallback .b: begin c.tag=HFallback; c.key=hybridKeyFromID(b.id.connection); c.setup_id=b.id.attempt; c.waiter=b.waiter; c.waiter_upper=b.waiter_upper; c.upgrade=b.upgrade; end
            tagged Retry .b: begin c.tag=HRetry; c.key.source=b.source.location; c.key.source_port=b.source.port; c.key.route_yx=w.route_yx; c.setup_id=b.attempt; end
            tagged Cancel .b: begin c.tag=HCancel; c.key=hybridKeyFromID(b.id.connection); c.setup_id=b.id.attempt; c.key.target=b.destination; c.key.target_port.pid=b.port; c.context_id=b.context_id; end
            tagged CancelAck .b: begin c.tag=HCancelAck; c.key=hybridKeyFromID(b.id.connection); c.setup_id=b.id.attempt; end
            tagged Grant .b: begin c.tag=HGrant; c.key=hybridKeyFromID(b.id); c.mode_epoch=b.mode; c.count=b.count; end
            tagged FenceResponse .b: begin c.tag=HFenceResponse; c.key=hybridKeyFromID(b.id); c.mode_epoch=b.mode; end
            tagged CloseResponse .b: begin c.tag=HCloseResponse; c.key=hybridKeyFromID(b.id); c.mode_epoch=b.mode; end
            tagged EndpointRequest .b: begin c.tag=HEndpointRequest; c.key=hybridKeyFromID(b.id); c.key.target=w.target; c.key.target_port=b.port; c.request_ctr=b.counter; end
            tagged EndpointResponse .b: begin c.tag=HEndpointResponse; c.key=hybridKeyFromID(b.id); end
            tagged Arm .b: begin c.tag=HArm; c.key=hybridKeyFromID(b.id.connection); c.setup_id=b.id.attempt; c.waiter=w.target; c.waiter_upper=w.target_upper; end
            tagged InitialMode .b: begin c.tag=HInitialMode; c.key=hybridKeyFromID(b.id); c.key.target=w.target; c.key.target_port=b.port; c.private_possible=b.private_mode; end
            tagged EndpointTerminate .b: begin c.tag=HEndpointTerminate; c.key.source=b.source.location; c.key.source_port=b.source.port; c.key.target=w.target; c.key.target_port=b.port; c.key.route_yx=w.route_yx; c.request_ctr=b.counter; end
            tagged Deferred .b: begin c.tag=HDeferred; c.key=hybridKeyFromID(b.id.connection); c.setup_id=b.id.attempt; c.upgrade=b.upgrade; end
            tagged WaiterCancel .b: begin c.tag=HWaiterCancel; c.key=hybridKeyFromID(b.id.connection); c.setup_id=b.id.attempt; c.waiter=w.target; c.waiter_upper=w.target_upper; end
            tagged WaiterCancelAck .b: begin c.tag=HWaiterCancelAck; c.key=hybridKeyFromID(b.id.connection); c.setup_id=b.id.attempt; end
        endcase
        return c;
    endfunction
endinstance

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
