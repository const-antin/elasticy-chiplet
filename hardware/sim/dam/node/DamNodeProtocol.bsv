package DamNodeProtocol;
import Parameters::*;
import CacheGrantDecode::*;
import InterconnectTypes::*;
import HybridVCTypes::*;
import ModernHeteroSystemImports::*;
import PMUTypes::*;
`ifdef NODE_LAYOUT
import NodeLayout::*;
`endif

// BSC 2025.07 needs literal BDPI widths. Select the minimal word envelope
// from the same scalar-width macro used by Parameters.bsv. Undefined selectors
// reject unsupported widths at preprocessing rather than emitting stale ABI.
`ifndef SIM_SCALAR_BITS
`define SIM_SCALAR_BITS 4
`endif
`define DAM_LEGACY_WIRE_1 352
`define DAM_LEGACY_WIRE_4 1088
// Legacy spill lanes carry PMUNocBits, which chip-wide coordinates widen past
// a VC flit at scalar width 4.
`define DAM_SPILL_WIRE_1 352
`define DAM_SPILL_WIRE_4 1120
// Hierarchical endpoints have 12 ports, widening the global port identifiers.
`ifdef HYBRID_HIERARCHICAL
`define DAM_HYBRID_WIRE_1 640
`define DAM_HYBRID_WIRE_4 1408
`else
`define DAM_HYBRID_WIRE_1 608
`define DAM_HYBRID_WIRE_4 1376
`endif
`define DAM_SELECT_LEGACY(bits) `DAM_LEGACY_WIRE_``bits
`define DAM_SELECT_HYBRID(bits) `DAM_HYBRID_WIRE_``bits
`define DAM_SELECT_SPILL(bits) `DAM_SPILL_WIRE_``bits
// A design build may cut one chip into DAM nodes that share one PMU spill
// network, so each node exports its neighbor-grid edges as lanes after the
// transport's own. The hybrid envelope already holds PMUNocBits.
`ifdef NODE_LAYOUT
`define DAM_SPILL_LANES
`define DAM_SPILL_ENVELOPE
`endif
// The shared L2 node has no tile map, but every node of a run must carry the
// same envelope, so a one-chip design's L2 node selects the spill wire too.
`ifdef DAM_L2_SPILL_ENVELOPE
`define DAM_SPILL_ENVELOPE
`endif
`ifdef HYBRID_VC
typedef `DAM_SELECT_HYBRID(`SIM_SCALAR_BITS) WireBits;
typedef 5 DamPlanes;
`elsif DAM_SPILL_ENVELOPE
typedef `DAM_SELECT_SPILL(`SIM_SCALAR_BITS) WireBits;
typedef 2 DamPlanes;
`else
typedef `DAM_SELECT_LEGACY(`SIM_SCALAR_BITS) WireBits;
typedef 2 DamPlanes;
`endif
typedef TMul#(2,TAdd#(HETERO_IC_WIDTH,HETERO_IC_HEIGHT)) DamEdgeCount;
typedef TMul#(DamPlanes,DamEdgeCount) DamLaneCount;
// Seven spill planes: NoC, the five BFS control channels, then independent
// accumulation completions; each orders left, right, top, bottom ports.
`ifdef DAM_SPILL_LANES
// 0x0 for chiplet designs, whose chips keep node-local spill networks.
typedef LAYOUT_SPILL_WIDTH DamSpillWidth;
typedef LAYOUT_SPILL_HEIGHT DamSpillHeight;
`else
typedef 0 DamSpillWidth;
typedef 0 DamSpillHeight;
`endif
typedef TMul#(2,TAdd#(DamSpillWidth,DamSpillHeight)) DamSpillPlaneLanes;
typedef TMul#(7,DamSpillPlaneLanes) DamSpillLaneCount;
// Cache seam lanes after every plane, spill included. The cache backend adds a
// request/response pair to the shared L2; everything else has none. The node
// reports the total in its hello, which already carries a lane count, so the
// frame does not change. Must match Design.cache_lane_base in designs/design.py.
`ifdef DAM_SPLIT_LOWER
`define DAM_WIDE_CREDIT
typedef 0 DamCacheLanes;
typedef LAYOUT_EXTRA_LANES DamExtraLanes;
`else
`ifdef USE_CACHE_MEMORY
`ifndef CACHE_LOCAL_L2
typedef 2 DamCacheLanes;
`else
typedef 0 DamCacheLanes;
`endif
`else
typedef 0 DamCacheLanes;
`endif
`ifdef DAM_PARTITION_GATEWAY
typedef 5 DamGatewayLanes;
`else
typedef 0 DamGatewayLanes;
`endif
`ifdef DAM_WIDE_CREDIT
typedef 1 DamCreditLanes;
`else
typedef 0 DamCreditLanes;
`endif
typedef TAdd#(DamCacheLanes, TAdd#(DamGatewayLanes, DamCreditLanes)) DamExtraLanes;
`endif
typedef TAdd#(DamLaneCount, DamSpillLaneCount) DamCacheLaneBase;
typedef TAdd#(DamCacheLaneBase, DamCacheLanes) DamGatewayLaneBase;
`ifdef DAM_SPLIT_LOWER
typedef TAdd#(DamCacheLaneBase,LAYOUT_GATEWAY_LANES) DamMemoryLaneBase;
typedef TAdd#(DamMemoryLaneBase,TMul#(2,NUM_IO)) DamRemoteLaneBase;
`endif
`ifdef DAM_WIDE_CREDIT
typedef TSub#(TAdd#(DamCacheLaneBase,DamExtraLanes),1) DamCreditLane;
`endif
`ifndef DAM_CONFIG_BITS
`define DAM_CONFIG_BITS 8192
`endif
typedef `DAM_CONFIG_BITS ConfigBits;

import "BDPI" function ActionValue#(Bit#(64)) node_location();
import "BDPI" function ActionValue#(Bit#(64)) node_corner();
// v6 = the v5 transport descriptor plus the chip-wide off-chip grants word in
// the request header (GH #49). The two landed on "5" independently, so the
// merged frame layout takes its own number rather than overloading theirs.
// v7 adds the spill grid (0x0 without spill lanes) and node_spill_origin;
// v8 adds opcode 5, which prints the final statistics once after the run.
// v9 appends an independent narrow accumulation-completion spill plane.
import "BDPI" function ActionValue#(Bit#(2112)) node_begin_v9(
    Bit#(32) dataWords, Bit#(32) configWords, Bit#(32) width, Bit#(32) height,
    Bit#(32) mode, Bit#(32) dataBits, Bit#(32) controlBits,
    Bit#(32) dataVCs, Bit#(32) dataDepth, Bit#(32) controlDepth,
    Bit#(32) skidSlots, Bit#(32) gridX, Bit#(32) gridY,
    Bit#(32) spillWidth, Bit#(32) spillHeight, Bit#(32) extraLanes);
// Read with node_location: [15:0] spill x origin, [31:16] y origin,
// [35:32] adjacent nodes left/right/top/bottom.
import "BDPI" function ActionValue#(Bit#(64)) node_spill_origin();
import "BDPI" function ActionValue#(Bit#(WireBits)) node_input(Bit#(32) lane);
import "BDPI" function Action node_output(Bit#(32) lane, Bit#(WireBits) data);
import "BDPI" function ActionValue#(Bit#(ConfigBits)) node_config();
import "BDPI" function Action node_end(Bit#(64) cycle, Bit#(32) status,
    Bit#(1024) received, Bit#(1024) sent);

// Published v8 retains the v6 command ABI: opcode in word 0 and two
// eight-client masks in word 1. Decode fabric and L2 grants together; the
// historical experimental wide-mask v7 layout is incompatible with this ABI.
function Bit#(8) damOffchipReadGrants(Bit#(2112) command);
    return cacheReadGrants(command);
endfunction
function Bit#(8) damOffchipWriteGrants(Bit#(2112) command);
    return cacheWriteGrants(command);
endfunction

function ActionValue#(Bit#(2112)) damBegin()
`ifdef HYBRID_VC
    provisos (Add#(TMax#(SizeOf#(HybridDataFlit), SizeOf#(HybridControl)),
                   envelope_spare, WireBits));
`else
    provisos (Add#(TMax#(SizeOf#(VCDataFlit), SizeOf#(VCCreditFlit)),
                   envelope_spare, WireBits));
`endif
    return actionvalue
`ifdef HYBRID_VC
        let command <- node_begin_v9(fromInteger(valueOf(WireBits)/32),
            fromInteger((valueOf(ConfigBits)+31)/32),
            fromInteger(valueOf(HETERO_IC_WIDTH)),fromInteger(valueOf(HETERO_IC_HEIGHT)),
            1,fromInteger(valueOf(SizeOf#(HybridDataFlit))),fromInteger(valueOf(SizeOf#(HybridControl))),
            fromInteger(valueOf(HybridDataVCs)),fromInteger(valueOf(HybridVCDepth)),
            fromInteger(valueOf(HybridControlDepth)),fromInteger(valueOf(HybridBoundarySkidSlots)),
            fromInteger(valueOf(CHIPS_X)),fromInteger(valueOf(CHIPS_Y)),
            fromInteger(valueOf(DamSpillWidth)),fromInteger(valueOf(DamSpillHeight)),
            fromInteger(valueOf(DamExtraLanes)));
`else
        let command <- node_begin_v9(fromInteger(valueOf(WireBits)/32),
            fromInteger((valueOf(ConfigBits)+31)/32),
            fromInteger(valueOf(HETERO_IC_WIDTH)),fromInteger(valueOf(HETERO_IC_HEIGHT)),
            0,fromInteger(valueOf(SizeOf#(VCDataFlit))),fromInteger(valueOf(SizeOf#(VCCreditFlit))),
            0,0,0,0,fromInteger(valueOf(CHIPS_X)),fromInteger(valueOf(CHIPS_Y)),
            fromInteger(valueOf(DamSpillWidth)),fromInteger(valueOf(DamSpillHeight)),
            fromInteger(valueOf(DamExtraLanes)));
`endif
        return command;
    endactionvalue;
endfunction

// Explicit service-node geometry. All fields use the same protocol-v9
// envelope; the build manifest additionally pins composition ABI 1.
function ActionValue#(Bit#(2112)) damComposedBegin(Integer w,Integer h,Integer sw,Integer sh,Integer extra);
    return actionvalue
        let command <- node_begin_v9(fromInteger(valueOf(WireBits)/32),
            fromInteger((valueOf(ConfigBits)+31)/32),fromInteger(w),fromInteger(h),
            1,fromInteger(valueOf(SizeOf#(HybridDataFlit))),fromInteger(valueOf(SizeOf#(HybridControl))),
            fromInteger(valueOf(HybridDataVCs)),fromInteger(valueOf(HybridVCDepth)),
            fromInteger(valueOf(HybridControlDepth)),fromInteger(valueOf(HybridBoundarySkidSlots)),
            fromInteger(valueOf(CHIPS_X)),fromInteger(valueOf(CHIPS_Y)),
            fromInteger(sw),fromInteger(sh),fromInteger(extra));
        return command;
    endactionvalue;
endfunction

// Begin-cycle for the L2 node.
//
// Nominal 1x1 geometry with no spill slice: the bridge reserves DamPlanes *
// 2*(1+1) mesh lanes the L2 never uses, and the seams sit above them at
// `base`. The transport descriptor is IDENTICAL to a fabric node's, because
// the driver requires every node model of a run to agree on the ABI widths;
// node_input and node_output are typed on the shared WireBits anyway, so the
// envelope describes the wire and the L2 simply uses less of it.
function Integer damL2MeshLanes() = valueOf(DamPlanes) * 4;

function ActionValue#(Bit#(2112)) damL2Begin(Integer base, Integer channels);
    return actionvalue
`ifdef HYBRID_VC
        let command <- node_begin_v9(fromInteger(valueOf(WireBits)/32),
            fromInteger((valueOf(ConfigBits)+31)/32), 1, 1,
            1,fromInteger(valueOf(SizeOf#(HybridDataFlit))),fromInteger(valueOf(SizeOf#(HybridControl))),
            fromInteger(valueOf(HybridDataVCs)),fromInteger(valueOf(HybridVCDepth)),
            fromInteger(valueOf(HybridControlDepth)),fromInteger(valueOf(HybridBoundarySkidSlots)),
            fromInteger(valueOf(CHIPS_X)),fromInteger(valueOf(CHIPS_Y)),
            0, 0, fromInteger(base + 2 * channels - damL2MeshLanes()));
`else
        let command <- node_begin_v9(fromInteger(valueOf(WireBits)/32),
            fromInteger((valueOf(ConfigBits)+31)/32), 1, 1,
            0,fromInteger(valueOf(SizeOf#(VCDataFlit))),fromInteger(valueOf(SizeOf#(VCCreditFlit))),
            0,0,0,0,fromInteger(valueOf(CHIPS_X)),fromInteger(valueOf(CHIPS_Y)),
            0, 0, fromInteger(base + 2 * channels - damL2MeshLanes()));
`endif
        return command;
    endactionvalue;
endfunction

endpackage
