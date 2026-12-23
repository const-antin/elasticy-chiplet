import SynthBSV_PMU::*;
import NeighborInterconnect::*;
import Connectable::*;
import CommitIfc::*;
import MemoryBackendIfc::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import Vector::*;
import GetPut::*;
import FIFOF::*;

// Multi-hop (3x2 grid, BFS_DEPTH=2) IO-PMU remote readback benchmark & regression test:
//   - dut at (0,0) + 5 donor PMUs at (1,0),(2,0),(0,1),(1,1),(2,1) (up to 2 hops)
//   - Loads 3 OOO contexts (2048 + 2560 + 517 = 5125 tiles = 641 pages > 512-entry Link-TLB!)
//   - Measures exact drain cycles, II (cycles/tile), and max inter-arrival gap per context,
//     while verifying bit-exact payload, stop tokens, EndTokens, and zero leaked pages.
(* synthesize *)
module mkPMUDonorChainedReadPerfTest(Empty);
    // 3x2 grid: x in 0..2, y in 0..1.
    // PMUDir: 0=DIR_N (+y), 1=DIR_S (-y), 2=DIR_W (-x), 3=DIR_E (+x).
    function Bit#(4) nbrFlags(Integer x, Integer y);
        Bit#(4) f = 0;
        if (y + 1 < 2) f[0] = 1'b1; // DIR_N (+y)
        if (y > 0)     f[1] = 1'b1; // DIR_S (-y)
        if (x > 0)     f[2] = 1'b1; // DIR_W (-x)
        if (x + 1 < 3) f[3] = 1'b1; // DIR_E (+x)
        return f;
    endfunction

    Vector#(2, Vector#(3, SynthBSV_PMU_IFC)) pmus = newVector;
    for (Integer y = 0; y < 2; y = y + 1) begin
        Vector#(3, SynthBSV_PMU_IFC) row = newVector;
        for (Integer x = 0; x < 3; x = x + 1)
            row[x] <- mkSynthBSV_PMU(fromInteger(x), fromInteger(y), nbrFlags(x, y), 4);
        pmus[y] = row;
    end

    NeighborMeshIfc#(3, 2) noc <- mkNeighborMesh;
    for (Integer y = 0; y < 2; y = y + 1) begin
        for (Integer x = 0; x < 3; x = x + 1) begin
            mkConnection(pmus[y][x].noc_out, noc.inject[y][x]);
            mkConnection(noc.eject[y][x], pmus[y][x].noc_in);
            if (x + 1 < 3) begin
                mkConnection(pmus[y][x].out_req_space[3], pmus[y][x+1].in_req_space[2]);
                mkConnection(pmus[y][x+1].out_req_space[2], pmus[y][x].in_req_space[3]);
                mkConnection(pmus[y][x].out_rsp_space[3], pmus[y][x+1].in_rsp_space[2]);
                mkConnection(pmus[y][x+1].out_rsp_space[2], pmus[y][x].in_rsp_space[3]);
                mkConnection(pmus[y][x].out_dealloc[3], pmus[y][x+1].in_dealloc[2]);
                mkConnection(pmus[y][x+1].out_dealloc[2], pmus[y][x].in_dealloc[3]);
                mkConnection(pmus[y][x].out_upd[3], pmus[y][x+1].in_upd[2]);
                mkConnection(pmus[y][x+1].out_upd[2], pmus[y][x].in_upd[3]);
                mkConnection(pmus[y][x].out_accum_ack[3], pmus[y][x+1].in_accum_ack[2]);
                mkConnection(pmus[y][x+1].out_accum_ack[2], pmus[y][x].in_accum_ack[3]);
                mkConnection(pmus[y][x].out_req_data[3], pmus[y][x+1].in_req_data[2]);
                mkConnection(pmus[y][x+1].out_req_data[2], pmus[y][x].in_req_data[3]);
            end
            if (y + 1 < 2) begin
                mkConnection(pmus[y][x].out_req_space[0], pmus[y+1][x].in_req_space[1]);
                mkConnection(pmus[y+1][x].out_req_space[1], pmus[y][x].in_req_space[0]);
                mkConnection(pmus[y][x].out_rsp_space[0], pmus[y+1][x].in_rsp_space[1]);
                mkConnection(pmus[y+1][x].out_rsp_space[1], pmus[y][x].in_rsp_space[0]);
                mkConnection(pmus[y][x].out_dealloc[0], pmus[y+1][x].in_dealloc[1]);
                mkConnection(pmus[y+1][x].out_dealloc[1], pmus[y][x].in_dealloc[0]);
                mkConnection(pmus[y][x].out_upd[0], pmus[y+1][x].in_upd[1]);
                mkConnection(pmus[y+1][x].out_upd[1], pmus[y][x].in_upd[0]);
                mkConnection(pmus[y][x].out_accum_ack[0], pmus[y+1][x].in_accum_ack[1]);
                mkConnection(pmus[y+1][x].out_accum_ack[1], pmus[y][x].in_accum_ack[0]);
                mkConnection(pmus[y][x].out_req_data[0], pmus[y+1][x].in_req_data[1]);
                mkConnection(pmus[y+1][x].out_req_data[1], pmus[y][x].in_req_data[0]);
            end
        end
    end

    let dut = pmus[0][0];

    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) initialized <- mkReg(False);
    Reg#(UInt#(2)) producer <- mkReg(0);
    Reg#(UInt#(2)) consumer <- mkReg(0);
    Reg#(UInt#(32)) reserved <- mkReg(0);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(Bool) inputConfigured <- mkReg(False);
    Reg#(Bool) outputConfigured <- mkReg(False);
    Reg#(UInt#(32)) drainStartCycle <- mkReg(0);
    Reg#(UInt#(32)) lastOutCycle <- mkReg(0);
    Reg#(UInt#(32)) maxGap <- mkReg(0);
    Reg#(UInt#(32)) totalDrainCycles <- mkReg(0);
    FIFOF#(UInt#(32)) arrivals <- mkSizedFIFOF(64);

    // 2048 + 2560 + 517 = 5125 tiles = 641 pages (> 512-entry Link-TLB!)
    function UInt#(32) ctxLen(UInt#(2) k);
        return (k == 0) ? 2048 : ((k == 1) ? 2560 : 517);
    endfunction

    function GlobalPortID owner(UInt#(2) k);
        return GlobalPortID { sid: StreamID { id: zeroExtend(k), compute_type: ComputeType_IO }, pid: 0 };
    endfunction

    function Tile pattern(UInt#(2) k, UInt#(32) i);
        Vector#(TDiv#(SizeOf#(Tile), 64), Bit#(64)) words = newVector;
        for (Integer j = 0; j < valueOf(TDiv#(SizeOf#(Tile), 64)); j = j + 1)
            words[j] = (zeroExtend(pack(k)) << 56) ^ (zeroExtend(pack(i)) << 16) ^ fromInteger(j * 977 + 31);
        return pack(words);
    endfunction

    rule tick;
        cycle <= cycle + 1;
    endrule
    rule dbg_timeout (cycle == 40000);
        $fatal(1, "PMUDonorChainedReadPerfTest timeout prod=%0d cons=%0d recv=%0d occ=%0d",
            producer, consumer, received, dut.fifo_context.occupied_and_reserved);
    endrule

    rule init (!initialized);
        dut.fifo_context.enable_reservations;
        initialized <= True;
    endrule

    rule drive_credits;
        for (Integer y = 0; y < 2; y = y + 1)
            for (Integer x = 0; x < 3; x = x + 1) begin
                pmus[y][x].offchip_read_credit_grant(False);
                pmus[y][x].offchip_write_credit_grant(False);
            end
        dut.fifo_context.reservation_demand(producer < 3);
        dut.fifo_context.in_order_demand(producer < 3);
    endrule

    // Load all 3 contexts BEFORE starting drain (simulates Burst 1 OOO preload -> TLB overflow!)
    rule input_config (initialized && producer < 3 && !inputConfigured);
        dut.fifo_context.configure_input(owner(producer));
        inputConfigured <= True;
    endrule

    rule issue_res (inputConfigured && reserved < ctxLen(producer));
        dut.fifo_context.reserve;
        arrivals.enq(cycle + 4);
        reserved <= reserved + 1;
    endrule

    rule offer_data (inputConfigured && (dut.fifo_context.input_owner == tagged Valid owner(producer).sid)
                     && sent < ctxLen(producer) && arrivals.first <= cycle);
        dut.data_in.datain(pack(ChannelMessage {
            id: owner(producer),
            body: tagged Tag_Data tuple3(tagged Tag_Tile pattern(producer, sent), truncate(sent), 0)
        }));
    endrule

    rule accept_data (inputConfigured && sent < ctxLen(producer) && arrivals.first <= cycle && dut.data_in.accept);
        arrivals.deq;
        sent <= sent + 1;
    endrule

    rule offer_end (inputConfigured && (dut.fifo_context.input_owner == tagged Valid owner(producer).sid)
                    && sent == ctxLen(producer));
        dut.data_in.datain(pack(ChannelMessage { id: owner(producer), body: tagged Tag_EndToken }));
    endrule

    rule accept_end (inputConfigured && sent == ctxLen(producer) && dut.data_in.accept);
        $display("PRELOAD_DONE ctx=%0d tiles=%0d cycle=%0d occ=%0d",
                 producer, ctxLen(producer), cycle, dut.fifo_context.occupied_and_reserved);
        producer <= producer + 1;
        sent <= 0;
        reserved <= 0;
        inputConfigured <= False;
    endrule

    // Start draining only after ALL 3 contexts are loaded (5125 tiles = 641 pages in local + remote!)
    rule output_config (producer == 3 && consumer < 3 && !outputConfigured);
        dut.fifo_context.configure_output(owner(consumer), False);
        outputConfigured <= True;
        drainStartCycle <= cycle;
        lastOutCycle <= cycle;
        maxGap <= 0;
    endrule

    rule output_data (outputConfigured &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage m = unpack(raw);
        dut.data_out.ack;
        if (m.id != owner(consumer)) $fatal(1, "Output context mismatch");
        case (m.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                if (d != tagged Tag_Tile pattern(consumer, received)
                    || st != truncate(received) || lt != 0 || received >= ctxLen(consumer))
                    $fatal(1, "Payload mismatch ctx=%0d idx=%0d", consumer, received);
                UInt#(32) gap = cycle - lastOutCycle;
                if (received > 0 && gap > maxGap) maxGap <= gap;
                lastOutCycle <= cycle;
                received <= received + 1;
            end
            tagged Tag_EndToken: begin
                if (received != ctxLen(consumer)) $fatal(1, "Early End ctx=%0d got=%0d", consumer, received);
                UInt#(32) dt = cycle - drainStartCycle;
                totalDrainCycles <= totalDrainCycles + dt;
                $display("DRAIN_CTX ctx=%0d tiles=%0d cycles=%0d max_gap=%0d",
                         consumer, ctxLen(consumer), dt, maxGap);
                received <= 0;
                consumer <= consumer + 1;
                outputConfigured <= False;
            end
            default: $fatal(1, "Bad output message");
        endcase
    endrule

    rule finish (consumer == 3);
        if (dut.fifo_context.occupied_and_reserved != 0)
            $fatal(1, "Leaked frames: occ=%0d", dut.fifo_context.occupied_and_reserved);
        $display("PASS PMUDonorChainedReadPerfTest total_tiles=5125 total_drain_cycles=%0d", totalDrainCycles);
        $finish(0);
    endrule
endmodule
