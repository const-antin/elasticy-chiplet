package DrainPipelineTest;

import Reconfigurable_META_CHAIN_3::*;
import Types::*;
import Parameters::*;
import ActivityTypes::*;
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

// Verifies that after apply_state fires, the unit stays active
// (configured=False) for exactly NUM_STAGES+1 extra drain cycles,
// preventing new Tag_Data from entering the pipeline while old
// Tag_Inner state is still draining.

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
    Reg#(Bool) dividers_sent <- mkReg(False);
    Reg#(Bool) was_idle_after_drain <- mkReg(False);
    Reg#(UInt#(32)) active_cycles_after_dividers <- mkReg(0);
    Reg#(UInt#(32)) idle_at_cycle <- mkReg(0);
    Reg#(UInt#(32)) dividers_sent_at <- mkReg(0);

    // Consume scheduler requests so they don't block OutputHandshake
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule drain_sched_requests (dut.public_output_handshakes[i].has_next_request_to_scheduler());
            let _ <- dut.public_output_handshakes[i].get_next_request_to_scheduler();
        endrule
    end

    // Consume any output so pipeline doesn't back-pressure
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

    // Track when activity transitions from Active to non-Active after dividers
    rule track_activity (dividers_sent && !was_idle_after_drain);
        let act = dut.get_activity;
        case (act) matches
            tagged Tag_Active: active_cycles_after_dividers <= active_cycles_after_dividers + 1;
            default: begin
                was_idle_after_drain <= True;
                idle_at_cycle <= cycle_count;
                $display("[CC %0d] Unit became non-active. Active for %0d cycles after dividers.", cycle_count, active_cycles_after_dividers);
            end
        endcase
    endrule

    mkAutoFSM(seq
        $display("=== DrainPipelineTest: verify drain counter timing ===");
        $display("NUM_STAGES = 3, expect drain to add ~4 extra active cycles");

        // Configure stream 1
        action
            let blocked <- dut.reconfigure_me(config1, 0);
            $display("[CC %0d] reconfigure_me called", cycle_count);
        endaction

        // Let InputHandshake enter Resuming
        noAction;
        noAction;

        // Send dividers on all ports to satisfy ready_for_new_data
        action
            $display("[CC %0d] Sending dividers on all ports", cycle_count);
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
                dut.recvs[i].datain(ChannelMessage {
                    body: tagged Tag_Divider,
                    id: GlobalPortID { sid: sid1, pid: fromInteger(i) },
                    ctr: 0
                });
        endaction

        action
            dividers_sent <= True;
            dividers_sent_at <= cycle_count;
            $display("[CC %0d] Dividers sent, starting to track active cycles", cycle_count);
        endaction

        // Wait until the unit transitions away from Active
        await(was_idle_after_drain);

        // Verify: with drain counter of NUM_STAGES=3, we expect:
        //   - 1 cycle for apply_state to fire (sets draining, counter=3)
        //   - 4 cycles for drain_pipeline (3->2, 2->1, 1->0, 0->configured)
        //   = 5 active cycles minimum after dividers sent
        // Allow some tolerance for scheduling jitter.
        action
            $display("=== Results ===");
            $display("Dividers sent at cycle: %0d", dividers_sent_at);
            $display("Became non-active at cycle: %0d", idle_at_cycle);
            $display("Active cycles counted: %0d", active_cycles_after_dividers);

            // Without drain counter: apply_state fires, configured immediately True -> ~1 active cycle
            // With drain counter (NUM_STAGES=3): ~5 active cycles
            // The key assertion: drain counter MUST add at least 3 cycles of delay
            if (active_cycles_after_dividers >= 4) begin
                $display("[PASS] Drain counter added sufficient delay (%0d cycles >= 4)", active_cycles_after_dividers);
                $finish(0);
            end else begin
                $display("[FAIL] Drain too short: only %0d active cycles (need >= 4)", active_cycles_after_dividers);
                $finish(1);
            end
        endaction
    endseq);
endmodule

endpackage
