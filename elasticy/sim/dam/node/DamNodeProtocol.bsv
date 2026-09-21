package DamNodeProtocol;
import Parameters::*;
import InterconnectTypes::*;
import HybridVCTypes::*;
import ModernHeteroSystemImports::*;

// BSC 2025.07 needs literal BDPI widths. Select the minimal word envelope
// from the same scalar-width macro used by Parameters.bsv. Undefined selectors
// reject unsupported widths at preprocessing rather than emitting stale ABI.
`ifndef SIM_SCALAR_BITS
`define SIM_SCALAR_BITS 4
`endif
`define DAM_LEGACY_WIRE_1 352
`define DAM_LEGACY_WIRE_4 1088
`define DAM_HYBRID_WIRE_1 608
`define DAM_HYBRID_WIRE_4 1376
`define DAM_SELECT_LEGACY(bits) `DAM_LEGACY_WIRE_``bits
`define DAM_SELECT_HYBRID(bits) `DAM_HYBRID_WIRE_``bits
`ifdef HYBRID_VC
typedef `DAM_SELECT_HYBRID(`SIM_SCALAR_BITS) WireBits;
typedef 5 DamPlanes;
`else
typedef `DAM_SELECT_LEGACY(`SIM_SCALAR_BITS) WireBits;
typedef 2 DamPlanes;
`endif
typedef TMul#(2,TAdd#(HETERO_IC_WIDTH,HETERO_IC_HEIGHT)) DamEdgeCount;
typedef TMul#(DamPlanes,DamEdgeCount) DamLaneCount;
`ifndef DAM_CONFIG_BITS
`define DAM_CONFIG_BITS 8192
`endif
typedef `DAM_CONFIG_BITS ConfigBits;

import "BDPI" function ActionValue#(Bit#(64)) node_location();
import "BDPI" function ActionValue#(Bit#(64)) node_corner();
// v6 = the v5 transport descriptor plus the chip-wide off-chip grants word in
// the request header (GH #49). The two landed on "5" independently, so the
// merged frame layout takes its own number rather than overloading theirs.
import "BDPI" function ActionValue#(Bit#(2112)) node_begin_v6(
    Bit#(32) dataWords, Bit#(32) configWords, Bit#(32) width, Bit#(32) height,
    Bit#(32) mode, Bit#(32) dataBits, Bit#(32) controlBits,
    Bit#(32) dataVCs, Bit#(32) dataDepth, Bit#(32) controlDepth,
    Bit#(32) skidSlots, Bit#(32) gridX, Bit#(32) gridY);
import "BDPI" function ActionValue#(Bit#(WireBits)) node_input(Bit#(32) lane);
import "BDPI" function Action node_output(Bit#(32) lane, Bit#(WireBits) data);
import "BDPI" function ActionValue#(Bit#(ConfigBits)) node_config();
import "BDPI" function Action node_end(Bit#(64) cycle, Bit#(32) status,
    Bit#(1024) received, Bit#(1024) sent);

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
        let command <- node_begin_v6(fromInteger(valueOf(WireBits)/32),
            fromInteger((valueOf(ConfigBits)+31)/32),
            fromInteger(valueOf(HETERO_IC_WIDTH)),fromInteger(valueOf(HETERO_IC_HEIGHT)),
            1,fromInteger(valueOf(SizeOf#(HybridDataFlit))),fromInteger(valueOf(SizeOf#(HybridControl))),
            fromInteger(valueOf(HybridDataVCs)),fromInteger(valueOf(HybridVCDepth)),
            fromInteger(valueOf(HybridControlDepth)),fromInteger(valueOf(HybridDataVCs)),
            fromInteger(valueOf(CHIPS_X)),fromInteger(valueOf(CHIPS_Y)));
`else
        let command <- node_begin_v6(fromInteger(valueOf(WireBits)/32),
            fromInteger((valueOf(ConfigBits)+31)/32),
            fromInteger(valueOf(HETERO_IC_WIDTH)),fromInteger(valueOf(HETERO_IC_HEIGHT)),
            0,fromInteger(valueOf(SizeOf#(VCDataFlit))),fromInteger(valueOf(SizeOf#(VCCreditFlit))),
            0,0,0,0,fromInteger(valueOf(CHIPS_X)),fromInteger(valueOf(CHIPS_Y)));
`endif
        return command;
    endactionvalue;
endfunction
endpackage
