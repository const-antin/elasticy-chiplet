package MultiChipSystem;

// Multi-chip top: arranges a CHIPS_X x CHIPS_Y grid of mkModernHeteroSystem tiles
// into one large absolute coordinate grid. Each tile is offset by (cx*HETERO_IC_WIDTH,
// cy*HETERO_IC_HEIGHT). Adjacent tiles are coupled through cross-chip FIFOs that bridge
// ONLY the data router edges, so XY routing extends across chip boundaries while flow
// control stays credit-less across the boundary (no credit edges are bridged; the
// interconnect exempts off-chip-targeted traffic from credits). Per-chip decoder interfaces
// are exposed as a vector so a testbench can load a program from one chip's decoder;
// write_config/start/is_finished broadcast to every chip, each of whose own units embeds
// its own scheduler and self-filters by placement (no central scheduling here).

import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import InterconnectTypes::*;
import CommitIfc::*;
`ifndef HYBRID_VC
import VCInterconnect::*;
`endif
import SerDesInstruction::*;
import Reconfigurable_Any::*;
import Reconfigurable_IO_3META::*;
import Reconfigurable_COMPUTE_DIRECT::*;
import Reconfigurable_MATMUL_0PRE_0POST::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import ModernHeteroSystem::*;
import ModernHeteroSystemImports::*;
import AddressStream::*;
`ifdef HYBRID_VC
import HybridChipletLinks::*;
`endif

interface MultiChipSystem;
    // Indexed [cy * CHIPS_X + cx][io], preserving each chip's IO port order.
    // Use SYNTHESIS or ADDRESS_STREAM_EXTERNAL_MEMORY for external attachment.
    interface Vector#(NUM_CHIPS, Vector#(NUM_IO, Get#(AddressRequest))) memory_requests;
    interface Vector#(NUM_CHIPS, Vector#(NUM_IO, Put#(Tile))) memory_responses;
    interface Vector#(NUM_CHIPS, InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS)) decoders;
    method Action write_config(AnyGroupConfig cfg);
    method Action start();
    method Bool is_finished();
    method Bool is_initialized;
    method Action print_all_pmu_stats();
endinterface

// Bidirectional cross-chip link between two router edges (one per chip), buffered by
// FIFOs. Each direction has one physical lane (out_0 -> put_a).
`ifndef HYBRID_VC
module mkVCEdgeFifoLink#(VCRouterEdge#(data_t) ea, VCRouterEdge#(data_t) eb) (Empty)
    provisos (Bits#(data_t, sz));

    FIFOF#(VCFlit#(data_t)) ab0 <- mkPipelineFIFOF;
    FIFOF#(VCFlit#(data_t)) ba0 <- mkPipelineFIFOF;

    // ea -> eb
    rule push_ab0; ab0.enq(ea.out_0.dataout()); ea.out_0.ack(); endrule
    rule pop_ab0;
        let accepted <- eb.try_put_a(ab0.first);
        if (accepted) ab0.deq;
    endrule

    // eb -> ea
    rule push_ba0; ba0.enq(eb.out_0.dataout()); eb.out_0.ack(); endrule
    rule pop_ba0;
        let accepted <- ea.try_put_a(ba0.first);
        if (accepted) ba0.deq;
    endrule
endmodule
`endif

module mkMultiChipSystem (MultiChipSystem);

    Integer cx_n = valueOf(CHIPS_X);
    Integer cy_n = valueOf(CHIPS_Y);
    Integer w    = valueOf(HETERO_IC_WIDTH);
    Integer h    = valueOf(HETERO_IC_HEIGHT);

    // Instantiate the tiles, each offset into the absolute coordinate grid.
    Vector#(NUM_CHIPS, ModernHeteroSystem) chips = newVector;
    for (Integer cy = 0; cy < cy_n; cy = cy + 1)
        for (Integer cx = 0; cx < cx_n; cx = cx + 1) begin
            Integer idx = cy * cx_n + cx;
            chips[idx] <- mkModernHeteroSystem(fromInteger(cx * w), fromInteger(cy * h));
            rule initialize_location (!chips[idx].is_initialized);
                chips[idx].set_location(fromInteger(cx * w), fromInteger(cy * h));
            endrule
        end

    // Credit-less cross-chip links: only the DATA edges are bridged. The credit edges are
    // deliberately left unbridged so no credit flit ever crosses a chip boundary ("no credits
    // physically move between chips"). This is safe because the interconnect exempts any flit
    // whose target/source is off-chip from credit flow control (see mkVCInputUnit /
    // mkVCOutputUnit in VCInterconnect.bsv), so the injecting source never waits on a
    // cross-chip credit and the receiving side emits none. Cross-chip data still gets ordinary
    // hop-by-hop FIFO backpressure through the data edge; unbounded absorption is provided by
    // the ingress passthrough bufferize on the receiving chip.

    // Horizontal links: tile (cx,cy) right edge <-> tile (cx+1,cy) left edge.
    for (Integer cy = 0; cy < cy_n; cy = cy + 1)
        for (Integer cx = 0; cx + 1 < cx_n; cx = cx + 1) begin
            Integer a = cy * cx_n + cx;
            Integer b = cy * cx_n + (cx + 1);
            for (Integer y = 0; y < h; y = y + 1) begin
`ifdef HYBRID_VC
                mkHybridUnlimitedLane(chips[a].hybrid_edge_right[y], chips[b].hybrid_edge_left[y]);
                mkHybridUnlimitedLane(chips[b].hybrid_edge_left[y], chips[a].hybrid_edge_right[y]);
`else
                mkVCEdgeFifoLink(chips[a].data_edge_right[y],   chips[b].data_edge_left[y]);
`endif
            end
        end

    // Vertical links: tile (cx,cy) bottom edge <-> tile (cx,cy+1) top edge.
    for (Integer cy = 0; cy + 1 < cy_n; cy = cy + 1)
        for (Integer cx = 0; cx < cx_n; cx = cx + 1) begin
            Integer a = cy * cx_n + cx;
            Integer b = (cy + 1) * cx_n + cx;
            for (Integer x = 0; x < w; x = x + 1) begin
`ifdef HYBRID_VC
                mkHybridUnlimitedLane(chips[a].hybrid_edge_bottom[x], chips[b].hybrid_edge_top[x]);
                mkHybridUnlimitedLane(chips[b].hybrid_edge_top[x], chips[a].hybrid_edge_bottom[x]);
`else
                mkVCEdgeFifoLink(chips[a].data_edge_bottom[x],   chips[b].data_edge_top[x]);
`endif
            end
        end

    function InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS) f_dec(ModernHeteroSystem s) = s.decoder;
    function Vector#(NUM_IO, Get#(AddressRequest)) f_memory_requests(ModernHeteroSystem s) = s.memory_requests;
    function Vector#(NUM_IO, Put#(Tile)) f_memory_responses(ModernHeteroSystem s) = s.memory_responses;

    interface decoders = map(f_dec, chips);
    interface memory_requests = map(f_memory_requests, chips);
    interface memory_responses = map(f_memory_responses, chips);

    method Action write_config(AnyGroupConfig cfg);
        for (Integer c = 0; c < valueOf(NUM_CHIPS); c = c + 1)
            chips[c].write_config(cfg);
    endmethod

    method Action start();
        for (Integer c = 0; c < valueOf(NUM_CHIPS); c = c + 1)
            chips[c].start();
    endmethod

    method Bool is_finished();
        Bool b = True;
        for (Integer c = 0; c < valueOf(NUM_CHIPS); c = c + 1)
            b = b && chips[c].is_finished();
        return b;
    endmethod

    method Bool is_initialized = True;

    method Action print_all_pmu_stats();
        for (Integer i = 0; i < valueOf(NUM_CHIPS); i = i + 1)
            chips[i].print_all_pmu_stats();
    endmethod

endmodule

// ============================================================================
// System runner (step 2 of the two-step flow). Mirrors mkModernHeteroSystemTest:
// reads the program from instructions.hex (via one chip's decoder) and broadcasts each
// config to every chip via write_config; there is no owning-chip selection at this level
// -- each chip's own units embed their own scheduler and self-filter by the config's
// placement internally. Then starts all chips and runs.
//   Step 1:  make lightning TOPFILE=test/Programs/OverlapMultiChip.bsv TOPMODULE=mkOverlapMultiChipSmoke
//   Step 2:  make b_sim    TOPFILE=src/System/MultiChipSystem.bsv      TOPMODULE=mkMultiChipSystemTest
// ============================================================================

// [timeout_minutes=5]
module mkMultiChipSystemTest (Empty);

    MultiChipSystem sys <- mkMultiChipSystem;

    mkAutoFSM(seq
        while (sys.decoders[0].hasMore) action
            let cfg <- sys.decoders[0].readInstruction();
            sys.write_config(cfg);
        endaction

        sys.start();

        await(sys.is_finished);

        repeat (1000) noAction;

`ifndef SYNTHESIS
        action sys.print_all_pmu_stats(); endaction
`endif

        $display("MultiChip test complete");
        $finish(0);
    endseq);

endmodule

endpackage
