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
    Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, PMU_IFC)) pmus <- mkCPMUGrid;

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) input_fifos <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) output_fifos <- replicateM(mkPipelineFIFOF);
    FIFOF#(ChannelMessageBits) neighbor_in <- mkPipelineFIFOF;
    FIFOF#(ChannelMessageBits) neighbor_out <- mkPipelineFIFOF;

    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);

    let pmu_unit <- mkMemoryUnit(input_fifos, output_fifos, my_id, 0, 0, 0, neighbor_in, neighbor_out, replicate(False));

    Reg#(UInt#(32)) op_count <- mkReg(0);
    Reg#(ChannelMessageBits) saved_token <- mkRegU;
    Reg#(BufferizeState) saved_pause_state <- mkRegU;
    Reg#(UInt#(32)) data_count <- mkReg(0);
    Reg#(UInt#(32)) drained_count <- mkReg(0);

    function Action enq_data(FIFOF#(ChannelMessageBits) f, ChannelMessage m);
        action f.enq(pack(m)); endaction
    endfunction

    mkAutoFSM(
        seq
            action
                $display("=== PMU Pause/Resume LOAD Test ===");
                my_id <= tagged Valid GlobalPortID {
                    sid: StreamID { id: 0, compute_type: ComputeType_PMU },
                    pid: 0
                };

                ReconfigurableMemoryUnitConfig cfg = tagged Tag_Bufferize BufferizeConfig {
                    rank: 3,
                    data_input_idx: 0,
                    token_input_idx: 1,
                    token_output_idx: 1,
                    data_output_idx: 0,
                    storage_limit: 1000
                };
                let state <- pmu_unit.set_new_config(tagged Valid cfg);
                $display("PMU configured with rank=3");
            endaction

            action
                pmu_unit.set_default_config();
                $display("PMU transitioned to CONFIGURED");
            endaction

            // === STORE PHASE: Store 3 tiles to generate a token ===
            action
                Tile tile1 = unpack(256'h1111111111111111111111111111111111111111111111111111111111111111);
                let msg = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile tile1, 0, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
                    ctr: 0
                };
                enq_data(input_fifos[0], msg);
                $display("[Store] Enqueued tile #1 (st=0, data=0x1111...)");
            endaction

            action
                Tile tile2 = unpack(256'h2222222222222222222222222222222222222222222222222222222222222222);
                let msg = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile tile2, 1, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
                    ctr: 0
                };
                enq_data(input_fifos[0], msg);
                $display("[Store] Enqueued tile #2 (st=1, data=0x2222...)");
            endaction

            action
                Tile tile3 = unpack(256'h3333333333333333333333333333333333333333333333333333333333333333);
                let msg = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile tile3, 3, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
                    ctr: 0
                };
                enq_data(input_fifos[0], msg);
                $display("[Store] Enqueued tile #3 (st=3, data=0x3333...)");
            endaction

            action
                $display("[Test] Starting delay(20) to wait for token...");
            endaction
            delay(20);
            action
                $display("[Test] Delay complete, checking for token...");
            endaction

            action
                if (!output_fifos[1].notEmpty) begin
                    $display("ERROR: No token emitted after storing 3 tiles!");
                    $finish(1);
                end
                ChannelMessage token_msg = unpack(output_fifos[1].first);
                output_fifos[1].deq;
                saved_token <= pack(token_msg);
                $display("[Store] Received token: ", fshow(token_msg.body));
            endaction

            // === LOAD PHASE: Send token back to trigger load ===
            action
                $display("=== Starting LOAD phase ===");
                ChannelMessage load_token = unpack(saved_token);
                if (load_token.body matches tagged Tag_Inner .inner_tuple) begin
                    let {inner_data, st, inner_pos, end_tok} = inner_tuple;
                    load_token.body = tagged Tag_Inner tuple4(inner_data, st, 0, 0);
                end
                enq_data(input_fifos[1], load_token);
                $display("[Load] Sent token to trigger load");
            endaction

            delay(3);

            // **PAUSE HERE** mid-load sequence (via set_new_config which calls c_grid_pause internally)
            action
                $display(">>> PAUSING PMU (mid-load) <<<");
                ReconfigurableMemoryUnitConfig cfg = tagged Tag_Bufferize BufferizeConfig {
                    rank: 3,
                    data_input_idx: 0,
                    token_input_idx: 1,
                    token_output_idx: 1,
                    data_output_idx: 0,
                    storage_limit: 1000
                };
                let saved_state <- pmu_unit.set_new_config(tagged Valid cfg);
                case (saved_state) matches
                    tagged Valid .st: begin
                        case (st) matches
                            tagged Tag_Bufferize .bst: begin
                                saved_pause_state <= bst;
                                $display("Paused state: stored_loc=", fshow(bst.stored_loc_paused),
                                         " loaded_loc=", fshow(bst.loaded_loc_paused));
                                case (bst.loaded_loc_paused) matches
                                    tagged Valid .addr: begin
                                        $display("PASS: Captured load address: set=%0d, frame=%0d, coords=(%0d,%0d)",
                                                 addr.set, addr.frame, addr.coords.x, addr.coords.y);
                                    end
                                    tagged Invalid: begin
                                        $display("WARNING: No active load captured (might have completed already)");
                                    end
                                endcase
                            end
                        endcase
                    end
                    tagged Invalid: begin
                        $display("ERROR: set_new_config returned Invalid state!");
                        $finish(1);
                    end
                endcase
            endaction

            action
                if (output_fifos[0].notEmpty) begin
                    ChannelMessage msg = unpack(output_fifos[0].first);
                    output_fifos[0].deq;
                    drained_count <= drained_count + 1;
                    $display("Drained data #%0d before pause: ", drained_count + 1, fshow(msg.body));
                end
            endaction

            action
                if (output_fifos[0].notEmpty) begin
                    ChannelMessage msg = unpack(output_fifos[0].first);
                    output_fifos[0].deq;
                    drained_count <= drained_count + 1;
                    $display("Drained data #%0d before pause: ", drained_count + 1, fshow(msg.body));
                end
            endaction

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
                pmu_unit.set_state(tagged Valid (tagged Tag_Bufferize saved_pause_state));
            endaction

            delay(10);

            // Collect all remaining data tiles (should be 3 - drained)
            while (data_count < 3 - drained_count) seq
                action
                    if (output_fifos[0].notEmpty) begin
                        ChannelMessage data_msg = unpack(output_fifos[0].first);
                        output_fifos[0].deq;
                        data_count <= data_count + 1;

                        if (data_msg.body matches tagged Tag_Inner .inner_tuple) begin
                            let {inner_data, st, inner_pos, end_tok} = inner_tuple;
                            if (inner_data matches tagged Tag_Tile .tile_data) begin
                                $display("[Load] Data #%0d: st=%0d", data_count + 1, st);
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
