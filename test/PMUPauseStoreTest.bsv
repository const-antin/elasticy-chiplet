// Test PMU pause/resume during STORE operation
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

module mkPMUPauseStoreTest(Empty);
    // Instantiate the C grid
    Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, PMU_IFC)) pmus <- mkCPMUGrid;

    // Create input and output FIFOs for the MemoryUnit
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) input_fifos <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) output_fifos <- replicateM(mkPipelineFIFOF);

    // Create a register for the unit's ID
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);

    // Create the MemoryUnit (PMU) at position (0,0)
    let pmu_unit <- mkMemoryUnit(input_fifos, output_fifos, 0, 0, my_id, 0);

    Reg#(UInt#(32)) store_count <- mkReg(0);
    Reg#(UInt#(32)) token_count <- mkReg(0);
    Reg#(Maybe#(ReconfigurableMemoryUnitState)) saved_state <- mkReg(tagged Invalid);

    mkAutoFSM(
        seq
            action 
                $display("=== PMU Pause/Resume STORE Test ===");
                // Set the unit ID
                my_id <= tagged Valid GlobalPortID { 
                    sid: StreamID { id: 0, compute_type: ComputeType_PMU }, 
                    pid: 0 
                };
                
                // Configure PMU with rank=2 (emit token every 2 tiles)
                ReconfigurableMemoryUnitConfig cfg = tagged Tag_Bufferize BufferizeConfig {
                    rank: 2,
                    data_input_idx: 0,
                    token_input_idx: 1,
                    token_output_idx: 1,
                    data_output_idx: 0,
                    prevLocation: tagged Invalid
                };
                let state <- pmu_unit.set_new_config(tagged Valid cfg);
                $display("PMU configured with rank=2");
            endaction
            
            // Store first tile (st=0, no token yet)
            action
                Bit#(TMul#(4, TMul#(4, SizeOf#(Int#(16))))) tile1 = 256'h1111;
                let msg = ChannelMessage { 
                    body: tagged Tag_Inner tuple3(tagged Tag_Tile tile1, 0, 0), 
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
                    ctr: 0 
                };
                input_fifos[0].enq(msg);
                store_count <= store_count + 1;
                $display("[Cycle %0d] Enqueued tile #1 (st=0)", store_count);
            endaction
            
            // Store second tile (st=1, no token yet)
            action
                Bit#(TMul#(4, TMul#(4, SizeOf#(Int#(16))))) tile2 = 256'h2222;
                let msg = ChannelMessage { 
                    body: tagged Tag_Inner tuple3(tagged Tag_Tile tile2, 1, 0), 
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
                    ctr: 0 
                };
                input_fifos[0].enq(msg);
                store_count <= store_count + 1;
                $display("[Cycle %0d] Enqueued tile #2 (st=1)", store_count);
            endaction
            
            // Wait for stores to be processed
            delay(5);
            
            // **PAUSE HERE** mid-store sequence
            action
                $display(">>> PAUSING PMU (mid-store) <<<");
                let paused_bits <- c_grid_pause_bits(0, 0);
                Bit#(64) stored_bits = truncate(paused_bits);
                Bit#(64) loaded_bits = truncateLSB(paused_bits);
                let stored_loc = unpackStorageAddrMaybe(stored_bits);
                let loaded_loc = unpackStorageAddrMaybe(loaded_bits);
                let paused_state = BufferizeState {
                    stored_loc_paused: stored_loc,
                    loaded_loc_paused: loaded_loc
                };
                saved_state <= tagged Valid (tagged Tag_Bufferize paused_state);
                $display("Paused state: stored_loc=", fshow(stored_loc), 
                         " loaded_loc=", fshow(loaded_loc));
                
                // Verify PMU stopped accepting stores by checking no token emitted yet
                if (output_fifos[1].notEmpty) begin
                    $display("ERROR: Token emitted before pause completed!");
                    $finish(1);
                end
            endaction
            
            // Wait a few cycles to ensure PMU is truly paused
            delay(5);
            
            action
                $display("Verifying PMU is paused (no tokens should appear)...");
                if (output_fifos[1].notEmpty) begin
                    $display("ERROR: Token emitted while paused!");
                    $finish(1);
                end else begin
                    $display("PASS: No tokens during pause");
                end
            endaction
            
            // **RESUME** and continue
            action
                $display(">>> RESUMING PMU <<<");
                // Restore the saved state
                pmu_unit.set_state(saved_state);
            endaction
            
            // Store third tile (st=2, should emit token now)
            action
                Bit#(TMul#(4, TMul#(4, SizeOf#(Int#(16))))) tile3 = 256'h3333;
                let msg = ChannelMessage { 
                    body: tagged Tag_Inner tuple3(tagged Tag_Tile tile3, 2, 0), 
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
                    ctr: 0 
                };
                input_fifos[0].enq(msg);
                store_count <= store_count + 1;
                $display("[Cycle %0d] Enqueued tile #3 (st=2) after resume", store_count);
            endaction
            
            // Wait for token to appear
            while (!output_fifos[1].notEmpty) noAction;
            
            action
                let token_msg = output_fifos[1].first;
                output_fifos[1].deq;
                token_count <= token_count + 1;
                $display(">>> Received token after resume: ", fshow(token_msg.body));
                
                // Verify token is valid
                case (token_msg.body) matches
                    tagged Tag_Inner .inner_tuple: begin
                        let {inner_data, st, inner_count} = inner_tuple;
                        case (inner_data) matches
                            tagged Tag_Ref .r: begin
                                $display("PASS: Token ID=%0d, deallocate=%0d, st=%0d", 
                                         tpl_1(r), tpl_2(r), st);
                            end
                            default: begin
                                $display("ERROR: Expected Tag_Ref in token");
                                $finish(1);
                            end
                        endcase
                    end
                    default: begin
                        $display("ERROR: Expected Tag_Inner in token");
                        $finish(1);
                    end
                endcase
            endaction
            
            action
                $display("=== STORE Pause/Resume Test PASSED ===");
                $finish(0);
            endaction
        endseq
    );
endmodule
