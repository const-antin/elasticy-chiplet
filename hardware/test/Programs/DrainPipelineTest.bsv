package DrainPipelineTest;

import Reconfigurable_META_CHAIN_3::*;
import Types::*;
import Parameters::*;
import Configs::*;
import Operation::*;
import Vector::*;
import StmtFSM::*;
import FIFOF::*;
import SpecialFIFOs::*;
import HandshakeTypes::*;
import CommitIfc::*;
import Reconfigurable_Any::*;
import InterconnectTypes::*;
import ConfigReg::*;

(* synthesize *)
module mkDrainPipelineTest(Empty);

    Location loc = Location { x: 0, y: 0 };
    let dut <- mkReconfigurableMETA_CHAIN_3(loc);

    StreamID sid1 = StreamID { id: 1, compute_type: ComputeType_MU };
    GlobalPortID gid1 = GlobalPortID { sid: sid1, pid: 0 };

    ReconfigurableMETA_CHAIN_3_Config config1 = ReconfigurableMETA_CHAIN_3_Config {
        mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
        id: sid1,
        targets: replicate(tagged Valid gid1),
        ready: True
    };

    Reg#(UInt#(32)) cycle_count <- mkReg(0);
    Reg#(UInt#(32)) configured_at <- mkReg(0);

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule drain_sched_requests (dut.public_output_handshakes[i].has_next_request_to_scheduler());
            let _ <- dut.public_output_handshakes[i].get_next_request_to_scheduler();
        endrule
    end

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule drain_outputs;
            let out = dut.sends_maybe[i].dataout();
            if (out matches tagged Valid ._)
                dut.sends_maybe[i].ack();
        endrule
    end

    rule count_cycles;
        cycle_count <= cycle_count + 1;
        if (cycle_count > 200) begin
            $display("[FAIL] Timed out at cycle %0d", cycle_count);
            $finish(1);
        end
    endrule

    rule consume_done if (dut.done.notEmpty);
        dut.done.deq;
        $display("[CC %0d] Done signal received (configured at %0d)", cycle_count, configured_at);
        $display("[PASS] Done FIFO works correctly");
        $finish(0);
    endrule

    mkAutoFSM(seq
        $display("=== DrainPipelineTest: verify done FIFO fires after configuration ===");

        action
            dut.reconfigure_me(config1);
            configured_at <= cycle_count;
            $display("[CC %0d] reconfigure_me called", cycle_count);
        endaction

        noAction;
        noAction;
    endseq);
endmodule

endpackage
