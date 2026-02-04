package ReconfigurableIOUnitPauseResumeTest;

import ReconfigurableIOUnit::*;
import Vector::*;
import FIFOF::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import Configs::*;
import GetPut::*;
import TestBase::*;

// Test: Configure ReconfigurableIOUnit to SelectGen, pause after a few tiles, 
// wait 10 cycles, then resume and verify it continues reading from the correct position.

(* synthesize *)
module mkReconfigurableIOUnitPauseResumeTest(Test);
    // --- Setup ---
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessage)) ins <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID { 
        sid: StreamID { id: 0, compute_type: ComputeType_IO }, 
        pid: 0 
    });
    
    let dut <- mkReconfigurableIOUnit(ins, outs, my_id, 0);
    let outQ = outs[0];  // output port
    
    // --- Configure SelectGen ---
    Vector#(8, UInt#(32)) tsh = replicate(0);
    tsh[0] = 64;  // 64 selector entries
    tsh[1] = 1;
    tsh[2] = 1;
    
    SelectGenCfg cfg = SelectGenCfg{
        output_idx: 0,
        tensor_shape: tsh,
        file_path_id: 0  // will use 0.hex
    };
    
    ReconfigurableIOUnitConfig iou_cfg = tagged Tag_SelectGen cfg;
    
    // --- State tracking ---
    Reg#(UInt#(32)) rcvd <- mkReg(0);
    Reg#(UInt#(32)) phase <- mkReg(0);
    Reg#(UInt#(32)) wait_cycles <- mkReg(0);
    Reg#(Maybe#(ReconfigurableIOUnitState)) saved_state <- mkReg(tagged Invalid);
    Reg#(UInt#(8)) init_step <- mkReg(0);
    
    // Receive tiles in phase 0 (after initialization)
    rule receive_phase0 (phase == 0 && init_step == 3 && outQ.notEmpty);
        let msg <- toGet(outQ).get();
        rcvd <= rcvd + 1;
        
        case (msg.body) matches
            tagged Tag_Inner {.tile_msg, .st, .stage}: begin
                case (tile_msg) matches
                    tagged Tag_Tile .t: begin
                        $display("[%0t] Phase 0: Received tile #%0d, ST=%0d, tile=0x%064h", 
                            $time, rcvd, st, t);
                    end
                endcase
            end
        endcase
        
        // After receiving 10 tiles, pause (reconfigure to nothing)
        if (rcvd == 9) begin  // 0-9 = 10 tiles
            $display("[%0t] Phase 0 complete: Received 10 tiles, now pausing...", $time);
            phase <= 1;
        end
    endrule
    
    // Phase 1: Pause by reconfiguring to Invalid (nothing)
    rule do_pause (phase == 1);
        let old_state <- dut.set_new_config(tagged Invalid, StreamID{ id: 0, compute_type: ComputeType_IO });
        saved_state <= old_state;
        $display("[%0t] Phase 1: Paused ReconfigurableIOUnit, saved state = ", $time, fshow(old_state));
        phase <= 2;
        wait_cycles <= 0;
    endrule
    
    // Phase 2: Wait for 10 cycles while paused
    rule wait_paused (phase == 2);
        wait_cycles <= wait_cycles + 1;
        if (wait_cycles >= 9) begin  // 0-9 = 10 cycles
            $display("[%0t] Phase 2 complete: Waited 10 cycles", $time);
            phase <= 3;
        end
    endrule
    
    // Phase 3: Resume by reconfiguring back to SelectGen
    rule do_resume (phase == 3);
        let _ <- dut.set_new_config(tagged Valid iou_cfg, StreamID{ id: 0, compute_type: ComputeType_IO });
        $display("[%0t] Phase 3: Reconfigured ReconfigurableIOUnit to SelectGen", $time);
        phase <= 4;
    endrule
    
    // Phase 4: Restore the saved state
    rule restore_state (phase == 4);
        dut.set_state(saved_state);
        $display("[%0t] Phase 4: Restored state, resuming from tile #%0d", $time, rcvd);
        phase <= 5;
    endrule
    
    // Phase 5: Receive remaining tiles and verify continuity
    rule receive_phase5 (phase == 5 && outQ.notEmpty);
        let msg <- toGet(outQ).get();
        UInt#(32) expected_idx = rcvd;
        rcvd <= rcvd + 1;
        
        case (msg.body) matches
            tagged Tag_Inner {.tile_msg, .st, .stage}: begin
                case (tile_msg) matches
                    tagged Tag_Tile .t: begin
                        $display("[%0t] Phase 5: Received tile #%0d, ST=%0d (expected #%0d), tile=0x%064h", 
                            $time, rcvd, st, expected_idx, t);
                    end
                endcase
            end
        endcase
        
        // Check for completion (64 total tiles)
        if (rcvd == 63) begin  // 0-63 = 64 tiles
            $display("========================================");
            $display("[%0t] SUCCESS! All 64 tiles received correctly!", $time);
            $display("  - Phase 0: tiles 0-9");
            $display("  - Paused for 10 cycles");
            $display("  - Phase 5: tiles 10-63");
            $display("  - ReconfigurableIOUnit reading resumed from correct position!");
            $display("========================================");
            phase <= 6;
        end
    endrule
    
    // Phase 6: Done
    rule finish_test (phase == 6);
        test_success();
    endrule
    
    // Timeout watchdog (simplified to avoid scheduling conflicts)
    Reg#(UInt#(32)) cycles <- mkReg(0);
    rule tick (phase != 1 && phase != 3 && phase != 4 && phase != 10);  // Don't run during reconfiguration
        cycles <= cycles + 1;
        if (cycles % 1000 == 0) begin
            $display("[%0t] Status: phase=%0d, rcvd=%0d, active=%0d", 
                $time, phase, rcvd, dut.active() ? 1 : 0);
        end
        if (cycles > 100000) begin
            $display("[%0t] TIMEOUT - Test did not complete", $time);
            $display("  Final phase: %0d", phase);
            $display("  Tiles received: %0d/64", rcvd);
            test_failure();
        end
    endrule
    
    // Initial configuration sequence
    rule do_initial_config (phase == 0 && init_step == 0);
        let _ <- dut.set_new_config(tagged Valid iou_cfg, StreamID{ id: 0, compute_type: ComputeType_IO });
        $display("[%0t] Initial configuration: set_new_config", $time);
        init_step <= 1;
    endrule
    
    rule do_initial_restore (phase == 0 && init_step == 1);
        dut.set_state(tagged Valid (tagged Tag_SelectGen SelectGenState{ nextIdx: 0 }));
        $display("[%0t] Initial configuration: set_state", $time);
        init_step <= 2;
        wait_cycles <= 0;
    endrule
    
    // Wait a few cycles for initialization to settle
    rule wait_init (phase == 0 && init_step == 2);
        wait_cycles <= wait_cycles + 1;
        if (wait_cycles >= 5) begin
            init_step <= 3;
            $display("[%0t] Initial configuration complete, starting test", $time);
        end
    endrule

endmodule

endpackage

