package IOUnitNoPauseTest;

import ReconfigurableIOUnit::*;
import Vector::*;
import FIFOF::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import Configs::*;
import GetPut::*;
import TestBase::*;

// Test: Read all 64 tiles from SelectGen without any pause/resume
// This is the baseline to compare against the pause/resume test

(* synthesize *)
module mkIOUnitNoPauseTest(Test);
    // --- Setup ---
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);
    Reg#(SelectedIOUnit) selected <- mkReg(None_Selected);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID { 
        sid: StreamID { id: 0, compute_type: ComputeType_IO }, 
        pid: 0 
    });
    
    let dut <- mkSelectGen(outs, selected, my_id, 0);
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
    
    // --- State tracking ---
    Reg#(UInt#(32)) rcvd <- mkReg(0);
    Reg#(Bool) did_initial_config <- mkReg(False);
    Reg#(Int#(8)) init_phase <- mkReg(-1);
    
    // Receive all tiles (no pause)
    rule receive_tiles (did_initial_config && outQ.notEmpty);
        let msg <- toGet(outQ).get();
        rcvd <= rcvd + 1;
        
        case (msg.body) matches
            tagged Tag_Inner {.tile_msg, .st, .stage}: begin
                case (tile_msg) matches
                    tagged Tag_Tile .t: begin
                        $display("[%0t] NO-PAUSE: Received tile #%0d, ST=%0d, tile=0x%064h", 
                            $time, rcvd, st, t);
                    end
                endcase
            end
        endcase
        
        // Check for completion (64 total tiles)
        if (rcvd == 63) begin  // 0-63 = 64 tiles
            $display("========================================");
            $display("[%0t] NO-PAUSE SUCCESS! All 64 tiles received!", $time);
            $display("========================================");
            test_success();
        end
    endrule
    
    // Timeout watchdog
    Reg#(UInt#(32)) cycles <- mkReg(0);
    rule tick;
        cycles <= cycles + 1;
        if (cycles % 1000 == 0) begin
            $display("[%0t] NO-PAUSE Status: rcvd=%0d", $time, rcvd);
        end
        if (cycles > 100000) begin
            $display("[%0t] TIMEOUT - Test did not complete", $time);
            $display("  Tiles received: %0d/64", rcvd);
            test_failure_with_code(1);
        end
    endrule
    
    // Initial configuration
    rule initial_config (init_phase == -1);
        let _ <- dut.set_new_config(tagged Valid (tagged Tag_SelectGen cfg));
        $display("[%0t] Initial configuration started", $time);
        init_phase <= 0;
    endrule
    
    rule activate_selectgen (init_phase == 0);
        dut.set_state(tagged Tag_SelectGen SelectGenState{ nextIdx: 0 });
        selected <= SelectGen_Selected;
        did_initial_config <= True;
        init_phase <= 1;
        $display("[%0t] Initial configuration complete, SelectGen activated", $time);
    endrule

endmodule

endpackage

