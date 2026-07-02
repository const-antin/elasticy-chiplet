package MultiChipSystem;

// Multi-chip top: arranges a CHIPS_X x CHIPS_Y grid of mkModernHeteroSystem tiles
// into one large absolute coordinate grid. Each tile is offset by (cx*HETERO_IC_WIDTH,
// cy*HETERO_IC_HEIGHT). Adjacent tiles are coupled through cross-chip FIFOs that bridge
// ONLY the data router edges, so XY routing extends across chip boundaries while flow
// control stays credit-less across the boundary (no credit edges are bridged; the
// interconnect exempts off-chip-targeted traffic from credits). Per-chip decoder/scheduler
// interfaces are exposed as vectors so a testbench can load a program onto each tile.

import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import InterconnectTypes::*;
import CommitIfc::*;
import VCInterconnect::*;
import Scheduler::*;
import SerDesInstruction::*;
import Reconfigurable_Any::*;
import Reconfigurable_IO_3META::*;
import Reconfigurable_COMPUTE_DIRECT::*;
import Reconfigurable_MATMUL_0PRE_0POST::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import ModernHeteroSystem::*;
import ModernHeteroSystemImports::*;

interface MultiChipSystem;
    interface Vector#(NUM_CHIPS, InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS)) decoders;
    interface Vector#(NUM_CHIPS, Scheduler#(NUM_IO, MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config)) sched_io;
    interface Vector#(NUM_CHIPS, Scheduler#(NUM_CU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMPUTE_DIRECT_Config)) sched_compute;
    interface Vector#(NUM_CHIPS, Scheduler#(NUM_MMU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMATMUL_0PRE_0POST_Config)) sched_matmul;
    interface Vector#(NUM_CHIPS, Scheduler#(NUM_PMU, MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config)) sched_pmu;
    method Bool is_initialized;
    method Action print_all_pmu_stats();
endinterface

// Bidirectional cross-chip link between two router edges (one per chip), buffered by
// FIFOs. Mirrors the intra-chip connect rules: lane 0 -> neighbor sublane a, lane 1 -> b.
module mkVCEdgeFifoLink#(VCRouterEdge#(data_t) ea, VCRouterEdge#(data_t) eb) (Empty)
    provisos (Bits#(data_t, sz));

    FIFOF#(VCFlit#(data_t)) ab0 <- mkPipelineFIFOF;
    FIFOF#(VCFlit#(data_t)) ab1 <- mkPipelineFIFOF;
    FIFOF#(VCFlit#(data_t)) ba0 <- mkPipelineFIFOF;
    FIFOF#(VCFlit#(data_t)) ba1 <- mkPipelineFIFOF;

    // ea -> eb
    rule push_ab0; ab0.enq(ea.out_0.dataout()); ea.out_0.ack(); endrule
    rule pop_ab0;  eb.put_a(ab0.first); ab0.deq; endrule
    rule push_ab1; ab1.enq(ea.out_1.dataout()); ea.out_1.ack(); endrule
    rule pop_ab1;  eb.put_b(ab1.first); ab1.deq; endrule

    // eb -> ea
    rule push_ba0; ba0.enq(eb.out_0.dataout()); eb.out_0.ack(); endrule
    rule pop_ba0;  ea.put_a(ba0.first); ba0.deq; endrule
    rule push_ba1; ba1.enq(eb.out_1.dataout()); eb.out_1.ack(); endrule
    rule pop_ba1;  ea.put_b(ba1.first); ba1.deq; endrule
endmodule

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
                mkVCEdgeFifoLink(chips[a].data_edge_right[y],   chips[b].data_edge_left[y]);
            end
        end

    // Vertical links: tile (cx,cy) bottom edge <-> tile (cx,cy+1) top edge.
    for (Integer cy = 0; cy + 1 < cy_n; cy = cy + 1)
        for (Integer cx = 0; cx < cx_n; cx = cx + 1) begin
            Integer a = cy * cx_n + cx;
            Integer b = (cy + 1) * cx_n + cx;
            for (Integer x = 0; x < w; x = x + 1) begin
                mkVCEdgeFifoLink(chips[a].data_edge_bottom[x],   chips[b].data_edge_top[x]);
            end
        end

    function InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS) f_dec(ModernHeteroSystem s) = s.decoder;
    function Scheduler#(NUM_IO, MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config) f_sio(ModernHeteroSystem s) = s.sched_io;
    function Scheduler#(NUM_CU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMPUTE_DIRECT_Config) f_scu(ModernHeteroSystem s) = s.sched_compute;
    function Scheduler#(NUM_MMU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMATMUL_0PRE_0POST_Config) f_smmu(ModernHeteroSystem s) = s.sched_matmul;
    function Scheduler#(NUM_PMU, MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config) f_spmu(ModernHeteroSystem s) = s.sched_pmu;

    interface decoders      = map(f_dec, chips);
    interface sched_io      = map(f_sio, chips);
    interface sched_compute = map(f_scu, chips);
    interface sched_matmul  = map(f_smmu, chips);
    interface sched_pmu     = map(f_spmu, chips);

    method Bool is_initialized = True;

    method Action print_all_pmu_stats();
        for (Integer i = 0; i < valueOf(NUM_CHIPS); i = i + 1)
            chips[i].print_all_pmu_stats();
    endmethod

endmodule

// ============================================================================
// System runner (step 2 of the two-step flow). Mirrors mkModernHeteroSystemTest:
// reads the program from instructions.hex (via one chip's decoder) and writes each
// config into the scheduler of the chip that OWNS the config's placement, derived
// from the absolute placement coordinates. Then starts all chips and runs.
//   Step 1:  make lightning TOPFILE=test/Programs/OverlapMultiChip.bsv TOPMODULE=mkOverlapMultiChipSmoke
//   Step 2:  make b_sim    TOPFILE=src/System/MultiChipSystem.bsv      TOPMODULE=mkMultiChipSystemTest
// ============================================================================

// [timeout_minutes=5]
module mkMultiChipSystemTest (Empty);

    MultiChipSystem sys <- mkMultiChipSystem;

    // Owning chip index for an absolute placement (column-major chip grid).
    function UInt#(32) chip_of(Maybe#(Location) mloc);
        Location l = fromMaybe(Location { x: 0, y: 0 }, mloc);
        UInt#(32) cx = extend(l.x) / fromInteger(valueOf(HETERO_IC_WIDTH));
        UInt#(32) cy = extend(l.y) / fromInteger(valueOf(HETERO_IC_HEIGHT));
        return cy * fromInteger(valueOf(CHIPS_X)) + cx;
    endfunction

    function Bool all_finished();
        Bool b = True;
        for (Integer c = 0; c < valueOf(NUM_CHIPS); c = c + 1)
            b = b && sys.sched_io[c].is_finished
                  && sys.sched_compute[c].is_finished
                  && sys.sched_matmul[c].is_finished
                  && sys.sched_pmu[c].is_finished;
        return b;
    endfunction

    mkAutoFSM(seq
        while (sys.decoders[0].hasMore) action
            let cfg <- sys.decoders[0].readInstruction();
            case (cfg) matches
                tagged Tag_IO_3META .c:
                    for (Integer ci = 0; ci < valueOf(NUM_CHIPS); ci = ci + 1)
                        if (chip_of(c.placement) == fromInteger(ci))
                            sys.sched_io[ci].write_config(c, c.ready);
                tagged Tag_COMPUTE_DIRECT .c:
                    for (Integer ci = 0; ci < valueOf(NUM_CHIPS); ci = ci + 1)
                        if (chip_of(c.placement) == fromInteger(ci))
                            sys.sched_compute[ci].write_config(c, c.ready);
                tagged Tag_META_CHAIN_3 .c:
                    noAction;
                tagged Tag_MATMUL_0PRE_0POST .c:
                    for (Integer ci = 0; ci < valueOf(NUM_CHIPS); ci = ci + 1)
                        if (chip_of(c.placement) == fromInteger(ci))
                            sys.sched_matmul[ci].write_config(c, c.ready);
                tagged Tag_PMU_3META_COMPUTE .c:
                    for (Integer ci = 0; ci < valueOf(NUM_CHIPS); ci = ci + 1)
                        if (chip_of(c.placement) == fromInteger(ci))
                            sys.sched_pmu[ci].write_config(c, c.ready);
            endcase
        endaction

        action
            for (Integer c = 0; c < valueOf(NUM_CHIPS); c = c + 1) begin
                sys.sched_io[c].start();
                sys.sched_compute[c].start();
                sys.sched_matmul[c].start();
                sys.sched_pmu[c].start();
            end
        endaction

        await(all_finished());

        repeat (1000) noAction;

`ifndef SYNTHESIS
        action sys.print_all_pmu_stats(); endaction
`endif

        $display("MultiChip test complete");
        $finish(0);
    endseq);

endmodule

endpackage
