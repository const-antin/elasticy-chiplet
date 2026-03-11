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
    Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, PMU_IFC)) pmus <- mkCPMUGrid;

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) input_fifos <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) output_fifos <- replicateM(mkPipelineFIFOF);
    FIFOF#(ChannelMessageBits) neighbor_in <- mkPipelineFIFOF;
    FIFOF#(ChannelMessageBits) neighbor_out <- mkPipelineFIFOF;

    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);

    let pmu_unit <- mkMemoryUnit(input_fifos, output_fifos, my_id, 0, 0, 0, neighbor_in, neighbor_out, replicate(False));

    Reg#(UInt#(32)) store_count <- mkReg(0);
    Reg#(UInt#(32)) token_count <- mkReg(0);
    Reg#(Maybe#(ReconfigurableMemoryUnitState)) saved_state <- mkReg(tagged Invalid);

    function Action enq_data(FIFOF#(ChannelMessageBits) f, ChannelMessage m);
        action f.enq(pack(m)); endaction
    endfunction

    mkAutoFSM(
        seq
            action
                $display("=== PMU Pause/Resume STORE Test ===");
                my_id <= tagged Valid GlobalPortID {
                    sid: StreamID { id: 0, compute_type: ComputeType_PMU },
                    pid: 0
                };

                ReconfigurableMemoryUnitConfig cfg = tagged Tag_Bufferize BufferizeConfig {
                    rank: 2,
                    data_input_idx: 0,
                    token_input_idx: 1,
                    token_output_idx: 1,
                    data_output_idx: 0,
                    storage_limit: 1000
                };
                let state <- pmu_unit.set_new_config(tagged Valid cfg);
                $display("PMU configured with rank=2");
            endaction

            action
                pmu_unit.set_default_config();
                $display("PMU transitioned to CONFIGURED");
            endaction

            action
                Tile tile1 = unpack(256'h1111);
                let msg = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile tile1, 0, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
                    ctr: 0
                };
                enq_data(input_fifos[0], msg);
                store_count <= store_count + 1;
                $display("[Cycle %0d] Enqueued tile #1 (st=0)", store_count);
            endaction

            action
                Tile tile2 = unpack(256'h2222);
                let msg = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile tile2, 1, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
                    ctr: 0
                };
                enq_data(input_fifos[0], msg);
                store_count <= store_count + 1;
                $display("[Cycle %0d] Enqueued tile #2 (st=1)", store_count);
            endaction

            delay(5);

            action
                $display(">>> PAUSING PMU (mid-store) <<<");
                ReconfigurableMemoryUnitConfig cfg = tagged Tag_Bufferize BufferizeConfig {
                    rank: 2,
                    data_input_idx: 0,
                    token_input_idx: 1,
                    token_output_idx: 1,
                    data_output_idx: 0,
                    storage_limit: 1000
                };
                let paused <- pmu_unit.set_new_config(tagged Valid cfg);
                saved_state <= paused;
                case (paused) matches
                    tagged Valid .st: begin
                        case (st) matches
                            tagged Tag_Bufferize .bst: begin
                                $display("Paused state: stored_loc=", fshow(bst.stored_loc_paused),
                                         " loaded_loc=", fshow(bst.loaded_loc_paused));
                            end
                        endcase
                    end
                    tagged Invalid: begin
                        $display("ERROR: set_new_config returned Invalid!");
                        $finish(1);
                    end
                endcase

                if (output_fifos[1].notEmpty) begin
                    $display("ERROR: Token emitted before pause completed!");
                    $finish(1);
                end
            endaction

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

            action
                $display(">>> RESUMING PMU <<<");
                pmu_unit.set_state(saved_state);
            endaction

            action
                Tile tile3 = unpack(256'h3333);
                let msg = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile tile3, 2, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
                    ctr: 0
                };
                enq_data(input_fifos[0], msg);
                store_count <= store_count + 1;
                $display("[Cycle %0d] Enqueued tile #3 (st=2) after resume", store_count);
            endaction

            while (!output_fifos[1].notEmpty) noAction;

            action
                ChannelMessage token_msg = unpack(output_fifos[1].first);
                output_fifos[1].deq;
                token_count <= token_count + 1;
                $display(">>> Received token after resume: ", fshow(token_msg.body));

                case (token_msg.body) matches
                    tagged Tag_Inner .inner_tuple: begin
                        let {inner_data, st, inner_pos, end_tok} = inner_tuple;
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
                        $display("ERROR: Expected Tag_Inner in token, got: ", fshow(token_msg.body));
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
