package ChipletSystem;

import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import RegFile::*;
import StmtFSM::*;
import Parameters::*;
import Types::*;
import InterconnectTypes::*;
import CommitIfc::*;
`ifndef HYBRID_VC
import VCInterconnect::*;
`endif
import MultiChipSystem::*;
import ModernHeteroSystem::*;
import ModernHeteroSystemImports::*;
import SerDesInstruction::*;
import Reconfigurable_Any::*;
import ChipletBandwidth::*;
import SynthChipletBandwidth::*;
import GetPut::*;
import AddressStream::*;
`ifdef HYBRID_VC
import HybridChipletLinks::*;
`endif

typedef CHIPLET_BW_PORTS CHIPLET_SIDE_PORTS;

interface ChipletSystem;
    // External memory ports indexed [cy * CHIPS_X + cx][io].
    // Use SYNTHESIS or ADDRESS_STREAM_EXTERNAL_MEMORY for external attachment.
    interface Vector#(NUM_CHIPS, Vector#(NUM_IO, Get#(AddressRequest))) memory_requests;
    interface Vector#(NUM_CHIPS, Vector#(NUM_IO, Put#(Tile))) memory_responses;
    interface InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS) decoder;
    method Action write_config(AnyGroupConfig cfg);
    method Action start();
    method Bool is_finished();
    method Action print_all_pmu_stats();
endinterface

// The staging FIFO is on the source side. Only its dequeue/neighbor enqueue
// constitutes a boundary transfer and spends bandwidth permission. Normal
// fabric flow-control credits remain distinct and travel on ungated links.
`ifndef HYBRID_VC
module mkChipletDataLane#(
    SendCommit#(VCFlit#(ChannelMessageBits)) source,
    function ActionValue#(Bool) put(VCFlit#(ChannelMessageBits) flit),
    ChipletBandwidthPort egress,
    ChipletBandwidthPort ingress)(Empty);
    FIFOF#(VCFlit#(ChannelMessageBits)) pending <- mkPipelineFIFOF;
    rule stage;
        pending.enq(source.dataout());
        source.ack();
    endrule
    rule request (pending.notEmpty);
        egress.request();
        ingress.request();
    endrule
    rule transfer (egress.available && ingress.available);
        let accepted <- put(pending.first);
        if (accepted) begin
            pending.deq();
            egress.take();
            ingress.take();
        end
    endrule
endmodule
`endif

module mkChipletSystem(ChipletSystem);
    Integer nx = valueOf(CHIPS_X);
    Integer ny = valueOf(CHIPS_Y);
    Integer w = valueOf(HETERO_IC_WIDTH);
    Integer h = valueOf(HETERO_IC_HEIGHT);
    if (nx * w > valueOf(IC_MAX_WIDTH) || ny * h > valueOf(IC_MAX_HEIGHT))
        error("Chiplet grid exceeds global coordinate capacity");

    // Hex layout: chip row-major, side N/E/S/W, ingress then egress.
    // Each budget has three UInt32 words: credits, period, bypass (0 or 1).
    RegFile#(Bit#(16), Bit#(32)) settings <- mkRegFileLoad(
        "chiplet_bandwidth.hex", 0, fromInteger(nx * ny * 8 * 3 - 1));
    // Read three words per cycle during startup: a RegFile has a bounded
    // number of physical read ports, not one for each unrolled chiplet budget.
    Vector#(TMul#(NUM_CHIPS, 8), Reg#(UInt#(32))) rates <- replicateM(mkReg(0));
    Vector#(TMul#(NUM_CHIPS, 8), Reg#(UInt#(32))) periods <- replicateM(mkReg(1));
    Vector#(TMul#(NUM_CHIPS, 8), Reg#(Bool)) bypasses <- replicateM(mkReg(False));
    Reg#(UInt#(16)) settings_index <- mkReg(0);
    Reg#(Bool) settings_ready <- mkReg(False);
    rule load_settings (!settings_ready);
        Bit#(16) base = pack(settings_index * 3);
        UInt#(32) rate = unpack(settings.sub(base));
        UInt#(32) period = unpack(settings.sub(base + 1));
        Bit#(32) bypass = settings.sub(base + 2);
        if (period == 0 || bypass > 1) begin
            $display("FAIL: invalid chiplet bandwidth budget %0d period=%0d bypass=%0d",
                settings_index, period, bypass);
            $finish(1);
        end
        rates[settings_index] <= rate;
        periods[settings_index] <= period;
        bypasses[settings_index] <= (bypass == 1);
        if (settings_index + 1 == fromInteger(nx * ny * 8)) settings_ready <= True;
        else settings_index <= settings_index + 1;
    endrule
    Vector#(NUM_CHIPS, Vector#(8, ChipletBandwidth#(CHIPLET_SIDE_PORTS))) budgets = newVector;
    Vector#(NUM_CHIPS, ModernHeteroSystem) chips = newVector;
    for (Integer cy = 0; cy < ny; cy = cy + 1)
        for (Integer cx = 0; cx < nx; cx = cx + 1) begin
            Integer c = cy * nx + cx;
            chips[c] <- mkModernHeteroSystem(fromInteger(cx*w), fromInteger(cy*h));
            rule initialize_location (!chips[c].is_initialized);
                chips[c].set_location(fromInteger(cx*w), fromInteger(cy*h));
            endrule
            budgets[c] = newVector;
            for (Integer d = 0; d < 8; d = d + 1) begin
                Integer idx = c * 8 + d;
                ChipletSideBandwidth side <- mkChipletSideBandwidth;
                budgets[c][d] = side.budget;
                rule drive_budget_settings;
                    side.drive_settings(settings_ready ? rates[idx] : 0,
                        settings_ready ? periods[idx] : 1,
                        settings_ready && bypasses[idx]);
                endrule
            end
        end

    // East egress=3 -> west ingress=6; west egress=7 -> east ingress=2.
    for (Integer cy = 0; cy < ny; cy = cy + 1)
        for (Integer cx = 0; cx + 1 < nx; cx = cx + 1) begin
            Integer a = cy*nx + cx;
            Integer b = a + 1;
            for (Integer y = 0; y < h; y = y + 1) begin
`ifdef HYBRID_VC
                mkHybridBudgetedLane(chips[a].hybrid_edge_right[y], chips[b].hybrid_edge_left[y],
                    budgets[a][3].ports[y], budgets[b][6].ports[y]);
                mkHybridBudgetedLane(chips[b].hybrid_edge_left[y], chips[a].hybrid_edge_right[y],
                    budgets[b][7].ports[y], budgets[a][2].ports[y]);
`else
                mkChipletDataLane(chips[a].data_edge_right[y].out_0, chips[b].data_edge_left[y].try_put_a,
                    budgets[a][3].ports[y], budgets[b][6].ports[y]);
                mkChipletDataLane(chips[b].data_edge_left[y].out_0, chips[a].data_edge_right[y].try_put_a,
                    budgets[b][7].ports[y], budgets[a][2].ports[y]);
                mkVCEdgeFifoLink(chips[a].credit_edge_right[y], chips[b].credit_edge_left[y]);
`endif
            end
        end

    // South egress=5 -> north ingress=0; north egress=1 -> south ingress=4.
    for (Integer cy = 0; cy + 1 < ny; cy = cy + 1)
        for (Integer cx = 0; cx < nx; cx = cx + 1) begin
            Integer a = cy*nx + cx;
            Integer b = a + nx;
            for (Integer x = 0; x < w; x = x + 1) begin
`ifdef HYBRID_VC
                mkHybridBudgetedLane(chips[a].hybrid_edge_bottom[x], chips[b].hybrid_edge_top[x],
                    budgets[a][5].ports[x], budgets[b][0].ports[x]);
                mkHybridBudgetedLane(chips[b].hybrid_edge_top[x], chips[a].hybrid_edge_bottom[x],
                    budgets[b][1].ports[x], budgets[a][4].ports[x]);
`else
                mkChipletDataLane(chips[a].data_edge_bottom[x].out_0, chips[b].data_edge_top[x].try_put_a,
                    budgets[a][5].ports[x], budgets[b][0].ports[x]);
                mkChipletDataLane(chips[b].data_edge_top[x].out_0, chips[a].data_edge_bottom[x].try_put_a,
                    budgets[b][1].ports[x], budgets[a][4].ports[x]);
                mkVCEdgeFifoLink(chips[a].credit_edge_bottom[x], chips[b].credit_edge_top[x]);
`endif
            end
        end

    function Vector#(NUM_IO, Get#(AddressRequest)) f_memory_requests(ModernHeteroSystem s) = s.memory_requests;
    function Vector#(NUM_IO, Put#(Tile)) f_memory_responses(ModernHeteroSystem s) = s.memory_responses;

    interface memory_requests = map(f_memory_requests, chips);
    interface memory_responses = map(f_memory_responses, chips);
    interface decoder = chips[0].decoder;
    method Action write_config(AnyGroupConfig cfg);
        // Each physical scheduler accepts only its absolute placement.
        for (Integer c = 0; c < valueOf(NUM_CHIPS); c = c + 1)
            chips[c].write_config(cfg);
    endmethod
    method Action start() if (settings_ready);
        for (Integer c = 0; c < valueOf(NUM_CHIPS); c = c + 1) chips[c].start();
    endmethod
    method Bool is_finished();
        Bool done = True;
        for (Integer c = 0; c < valueOf(NUM_CHIPS); c = c + 1) done = done && chips[c].is_finished;
        return done;
    endmethod
    method Action print_all_pmu_stats();
        for (Integer c = 0; c < valueOf(NUM_CHIPS); c = c + 1) chips[c].print_all_pmu_stats();
    endmethod
endmodule

module mkChipletSystemTest(Empty);
    ChipletSystem sys <- mkChipletSystem;
    Reg#(UInt#(64)) execution_cycles <- mkReg(0);
    Reg#(Bool) running <- mkReg(False);
    rule count (running); execution_cycles <= execution_cycles + 1; endrule
    mkAutoFSM(seq
        while (sys.decoder.hasMore) action
            let cfg <- sys.decoder.readInstruction();
            sys.write_config(cfg);
        endaction
        action sys.start(); running <= True; endaction
        await(sys.is_finished);
        running <= False;
        action
            $display("CHIPLET_EXECUTION_CYCLES=%0d", execution_cycles);
        endaction
        repeat (1000) noAction;
        sys.print_all_pmu_stats();
        $display("Chiplet test complete");
        $finish(0);
    endseq);
endmodule
endpackage
