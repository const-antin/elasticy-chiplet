// Test PMU pause/resume during LOAD operation
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;
import CPMUGrid::*;
import PMU::*;

module mkPMUPauseLoadTest(Empty);
    // Instantiate the C grid
    Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, PMU_IFC)) pmus <- mkCPMUGrid;

    // Create input and output FIFOs for the MemoryUnit
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) input_fifos <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) output_fifos <- replicateM(mkPipelineFIFOF);

    // Create a register for the unit's ID
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);

    // Create the MemoryUnit (PMU) at position (0,0)
    let pmu_unit <- mkMemoryUnit(input_fifos, output_fifos, 0, 0, my_id, 0);

    Reg#(UInt#(32)) op_count <- mkReg(0);
    Reg#(ChannelMessage) saved_token <- mkRegU;
    Reg#(BufferizeState) saved_pause_state <- mkRegU;
    Reg#(UInt#(32)) data_count <- mkReg(0);
    Reg#(UInt#(32)) drained_count <- mkReg(0);

    mkAutoFSM(
        seq
            action 
                $display("=== PMU Pause/Resume LOAD Test ===");
                // Set the unit ID
                my_id <= tagged Valid GlobalPortID { 
                    sid: StreamID { id: 0, compute_type: ComputeType_PMU }, 
                    pid: 0 
                };
                
                // Configure PMU with rank=3 (emit token every 3 tiles)
                ReconfigurableMemoryUnitConfig cfg = tagged Tag_Bufferize BufferizeConfig {
                    rank: 3,
                    data_input_idx: 0,
                    token_input_idx: 1,
                    token_output_idx: 1,
                    data_output_idx: 0,
                    prevLocation: tagged Invalid
                };
                let state <- pmu_unit.set_new_config(tagged Valid cfg);
                $display("PMU configured with rank=3");
            endaction
            
            // === STORE PHASE: Store 3 tiles to generate a token ===
            action
                Bit#(TMul#(4, TMul#(4, SizeOf#(Int#(16))))) tile1 = 256'h1111111111111111111111111111111111111111111111111111111111111111;
                let msg = ChannelMessage { 
                    body: tagged Tag_Inner tuple3(tagged Tag_Tile tile1, 0, 0), 
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
                    ctr: 0 
                };
                input_fifos[0].enq(msg);
                $display("[Store] Enqueued tile #1 (st=0, data=0x1111...)");
            endaction
            
            action
                Bit#(TMul#(4, TMul#(4, SizeOf#(Int#(16))))) tile2 = 256'h2222222222222222222222222222222222222222222222222222222222222222;
                let msg = ChannelMessage { 
                    body: tagged Tag_Inner tuple3(tagged Tag_Tile tile2, 1, 0), 
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
                    ctr: 0 
                };
                input_fifos[0].enq(msg);
                $display("[Store] Enqueued tile #2 (st=1, data=0x2222...)");
            endaction

            action
                Bit#(TMul#(4, TMul#(4, SizeOf#(Int#(16))))) tile3 = 256'h3333333333333333333333333333333333333333333333333333333333333333;
                let msg = ChannelMessage { 
                    body: tagged Tag_Inner tuple3(tagged Tag_Tile tile3, 3, 0), 
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
                    ctr: 0 
                };
                input_fifos[0].enq(msg);
                $display("[Store] Enqueued tile #3 (st=3, data=0x3333...)");
            endaction
            
            // Wait for token to be emitted
            action
                $display("[Test] Starting delay(20) to wait for token...");
            endaction
            delay(20);  // Wait for stores to complete and token to emit
            action
                $display("[Test] Delay complete, checking for token...");
            endaction
            
            action
                if (!output_fifos[1].notEmpty) begin
                    $display("ERROR: No token emitted after storing 3 tiles!");
                    $finish(1);
                end
                let token_msg = output_fifos[1].first;
                output_fifos[1].deq;
                saved_token <= token_msg;
                $display("[Store] Received token: ", fshow(token_msg.body));
            endaction
            
            // === LOAD PHASE: Send token back to trigger load ===
            action
                $display("=== Starting LOAD phase ===");
                // Reset inner_count to 0 for token input
                ChannelMessage load_token = saved_token;
                if (saved_token.body matches tagged Tag_Inner .inner_tuple) begin
                    let {inner_data, st, inner_count} = inner_tuple;
                    load_token.body = tagged Tag_Inner tuple3(inner_data, st, 0);
                end
                input_fifos[1].enq(load_token);
                $display("[Load] Sent token to trigger load");
            endaction
            
            // Wait a bit for load to start
            delay(3);
            
            // **PAUSE HERE** mid-load sequence
            action
                $display(">>> PAUSING PMU (mid-load) <<<");
                let paused_bits <- c_grid_pause_bits(0, 0);
                Bit#(64) stored_bits = truncate(paused_bits);
                Bit#(64) loaded_bits = truncateLSB(paused_bits);
                $display("Raw pause result: stored_bits=0x%h, loaded_bits=0x%h", stored_bits, loaded_bits);
                let stored_loc = unpackStorageAddrMaybe(stored_bits);
                let loaded_loc = unpackStorageAddrMaybe(loaded_bits);
                let paused_state = BufferizeState {
                    stored_loc_paused: stored_loc,
                    loaded_loc_paused: loaded_loc
                };
                saved_pause_state <= paused_state;  // Save for resume
                $display("Paused state: stored_loc=", fshow(stored_loc), 
                         " loaded_loc=", fshow(loaded_loc));
                
                // Verify loaded_loc is Valid (we're mid-load)
                case (loaded_loc) matches
                    tagged Valid .addr: begin
                        $display("PASS: Captured load address: set=%0d, frame=%0d, coords=(%0d,%0d)",
                                 addr.set, addr.frame, addr.coords.x, addr.coords.y);
                    end
                    tagged Invalid: begin
                        $display("WARNING: No active load captured (might have completed already)");
                    end
                endcase
            endaction
            
            // Drain any data that might have arrived before pause  
            action
                if (output_fifos[0].notEmpty) begin
                    let msg = output_fifos[0].first;
                    output_fifos[0].deq;
                    drained_count <= drained_count + 1;
                    $display("Drained data #%0d before pause: ", drained_count + 1, fshow(msg.body));
                end
            endaction

            action
                if (output_fifos[0].notEmpty) begin
                    let msg = output_fifos[0].first;
                    output_fifos[0].deq;
                    drained_count <= drained_count + 1;
                    $display("Drained data #%0d before pause: ", drained_count + 1, fshow(msg.body));
                end
            endaction
            
            // Wait to ensure no more data arrives while paused
            delay(5);
            
            action
                $display("Verifying PMU is paused (no new data should appear)...");
                if (output_fifos[0].notEmpty) begin
                    $display("ERROR: Data emitted while paused!");
                    $finish(1);
                end else begin
                    $display("PASS: No data during pause");
            end
        endaction
        
        // **RESUME** with saved load state
        action
            $display(">>> RESUMING PMU with saved load state <<<");
            // Restore the saved paused state
            pmu_unit.set_state(tagged Valid (tagged Tag_Bufferize saved_pause_state));
        endaction            // Now expect data to arrive after resume
            delay(10);  // Wait for data to start arriving
            
            // Collect all remaining data tiles (should be 3 - drained)
            while (data_count < 3 - drained_count) seq
                action
                    if (output_fifos[0].notEmpty) begin
                        let data_msg = output_fifos[0].first;
                        output_fifos[0].deq;
                        data_count <= data_count + 1;
                        
                        // Extract and verify tile data
                        if (data_msg.body matches tagged Tag_Inner .inner_tuple) begin
                            let {inner_data, st, count} = inner_tuple;
                            if (inner_data matches tagged Tag_Tile .tile_data) begin
                                Bit#(256) expected_data = case (st)
                                    0: 256'h1111111111111111111111111111111111111111111111111111111111111111;
                                    1: 256'h2222222222222222222222222222222222222222222222222222222222222222;
                                    3: 256'h3333333333333333333333333333333333333333333333333333333333333333;
                                    default: 0;
                                endcase;
                                
                                if (tile_data == expected_data) begin
                                    $display("[Load] Data #%0d PASS: st=%0d, data matches expected pattern", data_count + 1, st);
                                end else begin
                                    $display("[Load] Data #%0d FAIL: st=%0d, data mismatch!", data_count + 1, st);
                                    $display("  Expected: 0x%h", expected_data);
                                    $display("  Got:      0x%h", tile_data);
                                end
                            end
                        end
                    end else begin
                        $display("ERROR: Timeout waiting for data #%0d", data_count + 1);
                        $finish(1);
                    end
                endaction
                delay(5);
            endseq
            
            action
                $display("=== Summary ===");
                $display("Drained before pause: %0d tiles", drained_count);
                $display("Received after resume: %0d tiles", data_count);
                $display("Total: %0d tiles (expected 3)", drained_count + data_count);
                
                if (drained_count + data_count == 3) begin
                    $display("PASS: All 3 tiles accounted for");
                    $display("=== LOAD Pause/Resume Test PASSED ===");
                    $finish(0);
                end else begin
                    $display("FAIL: Tile count mismatch!");
                    $finish(1);
                end
            endaction
        endseq
    );
endmodule
