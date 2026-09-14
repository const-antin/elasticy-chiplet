// GH #18 diagnostic system: the benchmark's two active groups and two routers.
// Reads the same instructions.hex as ModernHeteroSystem, without re-encoding or
// changing benchmark coordinates. Includes the production group schedulers,
// handshake bridges, credit backpressure, and fabric token self-loop.
//
// This fixture has no neighboring PMUs. Its IO and PMU share the production
// off-chip credit arbiter, allowing local spill tests without the full grid.
// Use membench's count/payload checks on its trace; the full system remains the
// final integration gate. A Printer end token is the single benchmark sink.
package PMUSmallFabric;

import Vector::*;
import StmtFSM::*;
import Parameters::*;
import Types::*;
import Configs::*;
import Reconfigurable_Any::*;
import SerDesInstruction::*;
import VCInterconnect::*;
import InterconnectTypes::*;
import HandshakeFabricBridge::*;
import Reconfigurable_IO_3META::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import ConfigReg::*;
import OffChipCredit::*;
import ModernHeteroSystemImports::*;

(* synthesize *)
module mkPMUSmallFabric(Empty);
    Location io_loc = Location { x: 5, y: 9 };
    Location pmu_loc = Location { x: 4, y: 9 };
    let io <- mkReconfigurableIO_3META(io_loc);
    let pmu <- mkReconfigurablePMU_3META_COMPUTE(
        pmu_loc, Location { x: 0, y: 0 }, 0);
    VCInterconnectIfc#(2, 1, NUM_PORTS) ic <-
        mkVCInterconnect(valueOf(INTERCONNECT_CREDIT_SLOTS), 4, 9);
    InstructionDecoder#(AnyGroupConfig, 512) decoder <- mkInstructionDecoder;

    for (Integer p = 0; p < valueOf(NUM_PORTS); p = p + 1) begin
        mkHandshakeFabricBridge(io_loc, p, io.sends[p], io.recvs[p],
            io.public_output_handshakes, io.get_port_responses[p],
            ic.recv[0][1][p], ic.get[0][1][p], ic.get_ctrl[0][1][p]);
        mkHandshakeFabricBridge(pmu_loc, p, pmu.sends[p], pmu.recvs[p],
            pmu.public_output_handshakes, pmu.get_port_responses[p],
            ic.recv[0][0][p], ic.get[0][0][p], ic.get_ctrl[0][0][p]);
    end

    Vector#(2, Reg#(Bool)) read_want <- replicateM(mkConfigReg(False));
    Vector#(2, Reg#(Bool)) write_want <- replicateM(mkConfigReg(False));
    function Bool readWant(UInt#(8) client);
        return client == 0 ? read_want[0] : client == 1 ? read_want[1] : False;
    endfunction
    function Bool writeWant(UInt#(8) client);
        return client == 0 ? write_want[0] : client == 1 ? write_want[1] : False;
    endfunction
    function UInt#(32) readCost(UInt#(8) client);
        return fromInteger(valueOf(OFFCHIP_READ_BURST_CREDITS));
    endfunction
    function UInt#(32) writeCost(UInt#(8) client);
        return fromInteger(valueOf(OFFCHIP_WRITE_OC_TILE_CREDITS));
    endfunction
    OffChipCreditHubIfc credit_hub <- mkOffChipCreditMultiArbiter(
        2,
        fromInteger(valueOf(OFFCHIP_READ_REFILL_PER_CYCLE)),
        fromInteger(valueOf(OFFCHIP_WRITE_REFILL_PER_CYCLE)),
        fromInteger(valueOf(OFFCHIP_READ_BUCKET_MAX)),
        fromInteger(valueOf(OFFCHIP_WRITE_BUCKET_MAX)),
        readWant, readCost, writeWant, writeCost);

    // Match the full system's separate sampling and grant rules.
    rule sample_io_wants;
        read_want[0] <= io.offchip_read_credit_wanted;
        write_want[0] <= io.offchip_write_credit_wanted;
    endrule
    rule sample_pmu_wants;
        read_want[1] <= pmu.offchip_read_credit_wanted;
        write_want[1] <= pmu.offchip_write_credit_wanted;
    endrule
    rule grant_io_credits;
        io.offchip_read_credit_grant(credit_hub.read_granted(0));
        io.offchip_write_credit_grant(credit_hub.write_granted(0));
    endrule
    rule grant_pmu_credits;
        pmu.offchip_read_credit_grant(credit_hub.read_granted(1));
        pmu.offchip_write_credit_grant(credit_hub.write_granted(1));
    endrule

    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(8)) io_configs <- mkReg(0);
    Reg#(UInt#(8)) pmu_configs <- mkReg(0);
    rule tick;
        cycle <= cycle + 1;
    endrule
    // Four-pass N1024 replay can exceed 500k cycles through local off-chip
    // storage. Keep a finite bound with room for all 131072 output tiles.
    rule timeout (cycle == 2000000);
        $display("FAIL PMUSmallFabric timeout: io_finished=%0d pmu_finished=%0d",
                 io.is_finished, pmu.is_finished);
        $finish(1);
    endrule

    mkAutoFSM(seq
        while (decoder.hasMore) action
            let cfg <- decoder.readInstruction();
            case (cfg) matches
                tagged Tag_IO_3META .c: begin
                    if (c.placement != tagged Valid io_loc) begin
                        $display("FAIL PMUSmallFabric: unexpected IO placement");
                        $finish(1);
                    end
                    io.write_config(c, c.ready);
                    io_configs <= io_configs + 1;
                end
                tagged Tag_PMU_3META_COMPUTE .c: begin
                    if (c.placement != tagged Valid pmu_loc) begin
                        $display("FAIL PMUSmallFabric: unexpected PMU placement");
                        $finish(1);
                    end
                    pmu.write_config(c, c.ready);
                    pmu_configs <= pmu_configs + 1;
                end
                default: begin
                    $display("FAIL PMUSmallFabric: unsupported group type");
                    $finish(1);
                end
            endcase
        endaction
        action
            if (io_configs != 1 || pmu_configs != 1) begin
                $display("FAIL PMUSmallFabric: expected one IO and one PMU config");
                $finish(1);
            end
            io.start();
            pmu.start();
        endaction
        await(io.is_finished && pmu.is_finished);
        repeat (1000) noAction;
        pmu.print_pmu_stats();
        $display("PMUSmallFabric complete at cycle %0d", cycle);
        $finish(0);
    endseq);
endmodule

endpackage
