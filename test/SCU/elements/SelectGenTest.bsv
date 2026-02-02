package SelectGenTest;

import ReconfigurableIOUnit::*;
import Vector::*;
import FIFOF::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import Configs::*;
import GetPut::*;
import TestBase::*;

(* synthesize *)
module mkSelectGenTest(Test);
    // --- Setup ---
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);
    Reg#(SelectedIOUnit) selected <- mkReg(SelectGen_Selected);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID { 
        sid: StreamID { id: 8, compute_type: ComputeType_IO }, 
        pid: 0 
    });
    
    let dut <- mkSelectGen(outs, selected, my_id, 0);
    let outQ = outs[1];  // output_idx will be 1
    
    // --- Configure SelectGen ---
    Vector#(8, UInt#(32)) tsh = replicate(0);
    tsh[0] = 64;  // 64 selector entries
    tsh[1] = 1;
    tsh[2] = 1;
    tsh[3] = 128; // 128 bits per entry
    
    SelectGenCfg cfg = SelectGenCfg{
        output_idx: 1,
        tensor_shape: tsh,
        file_path_id: 0  // will use 0.hex
    };
    
    Reg#(UInt#(32)) rcvd <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    
    // Configure the module
    rule do_config (!configured);
        let _ <- dut.set_new_config(tagged Valid (tagged Tag_SelectGen cfg), StreamID{ id: 0, compute_type: ComputeType_IO });
        configured <= True;
        $display("[%0t] SelectGenTest: Configured with file_path_id=0", $time);
    endrule
    
    // Monitor output
    rule receive (configured);
        let msg <- toGet(outQ).get();
        rcvd <= rcvd + 1;
        
        case (msg.body) matches
            tagged Tag_Inner {.tile_msg, .st, .stage}: begin
                case (tile_msg) matches
                    tagged Tag_Tile .t: begin
                        $display("[%0t] SelectGenTest: Received tile #%0d, tile=0x%032h, ST=%0d, stage=%0d", 
                            $time, rcvd, t, st, stage);
                    end
                endcase
            end
            default: $display("[%0t] SelectGenTest: Received unexpected message type", $time);
        endcase
        
        // Check for completion
        if (rcvd == 63) begin
            $display("[%0t] SelectGenTest: SUCCESS - Received all 64 tiles!", $time);
            test_success();
        end
    endrule
    
    // Timeout watchdog
    Reg#(UInt#(32)) cycles <- mkReg(0);
    rule tick;
        cycles <= cycles + 1;
        if (cycles % 1000 == 0) begin
            $display("[%0t] SelectGenTest: Still running... rcvd=%0d, active=%0d", 
                $time, rcvd, dut.active() ? 1 : 0);
        end
        if (cycles > 100000) begin
            $display("[%0t] SelectGenTest: TIMEOUT - only received %0d/64 tiles", $time, rcvd);
            test_failure();
        end
    endrule

endmodule

endpackage

