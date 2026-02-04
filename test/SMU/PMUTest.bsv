import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Connectable::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import Reconfigurable_Any::*;
import CPMUGrid::*;
import PMU::*;
import TestBase::*;

module mkPMUTest(Test);

    // Instantiate the C grid to ensure the tick rule runs
    // This is necessary for the C-side PMU processing to work
    Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, PMU_IFC)) pmus <- mkCPMUGrid;

    // Create the reconfigurable PMU unit
    let pmu_unit <- mkReconfigurablePMU_3META_COMPUTE(0, 0);

    // Create adapters for input/output communication
    Vector#(NUM_PORTS, FIFOFToSendCommit#(ChannelMessage)) input_adapters <- replicateM(mkFIFOFToSendCommit);
    Vector#(NUM_PORTS, RecvCommitToFIFOF#(Tuple2#(ChannelMessage, Bool))) output_adapters <- replicateM(mkRecvCommitToFIFOF);

    // Connect the adapters to the PMU unit
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        mkConnection(input_adapters[i].send, pmu_unit.recvs[i]);
        mkConnection(pmu_unit.sends[i], output_adapters[i].recv);
    end

    Reg#(ChannelMessage) data_message <- mkRegU;

    mkAutoFSM(
        seq
            action 
                // Create configuration with BufferizeConfig for PMU stage
                let cfg = ReconfigurablePMU_3META_COMPUTE_Config {
                    pmu1: tagged Valid tagged Tag_Bufferize BufferizeConfig {
                        rank: 1,
                        data_input_idx: 0,
                        token_input_idx: 1,
                        token_output_idx: 1,
                        data_output_idx: 0
                    },
                    mu1: tagged Invalid,
                    mu2: tagged Invalid,
                    mu3: tagged Invalid,
                    cu1: tagged Invalid,
                    id: StreamID { id: 0, compute_type: ComputeType_PMU },
                    ready: False,
                    targets: replicate(tagged Invalid)
                };
                // Set targets for output ports
                cfg.targets[0] = tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };
                cfg.targets[1] = tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 1 };
                let x <- pmu_unit.reconfigure_me(cfg);
            endaction 
            // Send input messages
            input_adapters[0].fifof.enq(ChannelMessage { body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 0), id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }, ctr: 0 });
            input_adapters[0].fifof.enq(ChannelMessage { body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 1), id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }, ctr: 0 });
            action 
                // Receive from output port 1 (token output)
                let {msg, to_preempt} = output_adapters[1].fifof.first;
                output_adapters[1].fifof.deq;
                let x = msg.body;
                if (x matches tagged Tag_Data .d) begin
                    x = tagged Tag_Data tuple2(tpl_1(d), tpl_2(d));
                end
                data_message <= ChannelMessage { body: x, id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 1 }, ctr: 0 };
                $display("output: ", fshow(msg.body));
            endaction 
            action 
                $display("data_message: ", fshow(data_message));
                // Send token back to input port 1
                input_adapters[1].fifof.enq(data_message);
            endaction 
            repeat (5)
                action 
                    // Receive data from output port 0
                    let {msg, to_preempt} = output_adapters[0].fifof.first;
                    output_adapters[0].fifof.deq;
                    $display("output (data): ", fshow(msg.body));
                endaction 
            repeat(50) noAction();
            test_success();
        endseq
    );

endmodule


module mkTestPMUGrid(Empty);

    // Use the reusable PMU grid instantiation module
    Vector#(NUM_PMUS, Vector#(NUM_PMUS, PMU_IFC)) pmus <- mkPMUGrid;

    Reg#(Bool) initialized <- mkReg(False);

    function TaggedTile testValues(Bit#(TLog#(TAdd#(NUM_TEST_VALUES, 2))) i);
        Vector#(TILE_SIZE, Vector#(TILE_SIZE, Scalar)) mat = replicate(replicate(0));
        StopToken token = 0;
        // if (i == fromInteger(valueOf(NUM_TEST_VALUES) / 2 - 1)) begin
        //     token = 1;
        // end
        if (i == 3) begin
            token = 1;
        end
        if (i == fromInteger(valueOf(NUM_TEST_VALUES) - 1)) begin
            token = 2;
        end
        
        let cur = unpack(extend(i));
        let tile_size = fromInteger(valueOf(TILE_SIZE));
        let tile_size_squared = tile_size * tile_size;  
        for (Integer k = 0; k < valueOf(TILE_SIZE); k = k + 1) begin
            for (Integer l = 0; l < valueOf(TILE_SIZE); l = l + 1) begin
                mat[k][l] = tile_size_squared * cur + tile_size * fromInteger(k) + fromInteger(l);
            end
        end
        return TaggedTile { t: pack(mat), st: token };
    endfunction

    // === State tracking ===
    Reg#(Bit#(TLog#(TAdd#(NUM_TEST_VALUES, 2)))) putIndex <- mkReg(0);
    Reg#(Bit#(TLog#(TAdd#(NUM_TEST_VALUES, 2)))) getIndex <- mkReg(0);
    Reg#(Bit#(TLog#(TAdd#(NUM_TEST_VALUES, 2)))) valIndex <- mkReg(0);

    // === Put values ===
    rule driveInput (initialized);
        if (putIndex < fromInteger(valueOf(NUM_TEST_VALUES))) begin 
            pmus[1][1].put_data(tagged Tag_Data tuple2(tagged Tag_Tile testValues(putIndex).t, testValues(putIndex).st));
            // $display("Test: Putting value");
            // printTile(testValues[putIndex]);
            putIndex <= putIndex + 1;
        end else if (putIndex == fromInteger(valueOf(NUM_TEST_VALUES))) begin
            pmus[1][1].put_data(tagged Tag_EndToken 0);
            putIndex <= putIndex + 1;
            // $display("Test: Putting end token");
        end
    endrule

    // === Handle token output ===
    rule handleToken (initialized);
        let token <- pmus[1][1].get_token();
        case (token) matches
            tagged Tag_Data {.d, .st}: begin
                case (d) matches
                    tagged Tag_Ref {.r, .deallocate}: begin
                        // tokens.upd(getIndex, tuple2(r, deallocate));
                        `DEBUG_TESTPMU_DISPLAY(("[TESTBENCH] Got token %d %d %d", r, deallocate, st));
                        getIndex <= getIndex + 1;
                        pmus[1][1].put_token(tagged Tag_Data tuple2(tagged Tag_Ref tuple2(r, False), st));
                    end
                    default: begin
                        `DEBUG_TESTPMU_DISPLAY(("Expected scalar token, got something else"));
                        test_failure();
                    end
                endcase
            end
            tagged Tag_EndToken .et: begin
                `DEBUG_TESTPMU_DISPLAY(("[TESTBENCH] End token received in token out"));
                pmus[1][1].put_token(tagged Tag_EndToken 0);
            end
            default: begin
                `DEBUG_TESTPMU_DISPLAY(("Expected Tag_Data in token_out"));
                test_failure();
            end
        endcase
    endrule

    // === Handle returned value ===
    rule handleValue (initialized);
        let value <- pmus[1][1].get_data();

        case (value) matches
            tagged Tag_Data {.d, .st}: begin
                case (d) matches
                    tagged Tag_Tile .t: begin
                        let expected = testValues(valIndex);
                        valIndex <= valIndex + 1;

                        if (TaggedTile { t: t, st: st } == expected) begin
                            `DEBUG_TESTPMU_DISPLAY(("[TESTBENCH] PASSED:"));
                            // printTile(TaggedTile { t: t, st: st });
                            `DEBUG_TESTPMU_DISPLAY(("Expected [st = %0d]:", expected.st));
                            `DEBUG_TESTPMU_DISPLAY(("Got [st = %0d]:", st));
                            // printTile(expected);
                        end else begin
                            `DEBUG_TESTPMU_DISPLAY(("[TESTBENCH] FAILED:"));
                            // printTile(TaggedTile { t: t, st: st });
                            `DEBUG_TESTPMU_DISPLAY(("Expected [st = %0d]:", expected.st));
                            `DEBUG_TESTPMU_DISPLAY(("Got [st = %0d]:", st));
                            // printTile(expected);
                            // $finish(0); // Exits on failure
                        end
                    end
                    default: begin
                        `DEBUG_TESTPMU_DISPLAY(("Expected tile, got something else"));
                        test_failure();
                    end
                endcase
            end
            tagged Tag_EndToken .et: begin
                `DEBUG_TESTPMU_DISPLAY(("[TESTBENCH] End token received"));
                `DEBUG_TESTPMU_DISPLAY(("All tests completed at cycle %d", pmus[1][1].get_cycle_count()));
                test_failure();
            end
            default: begin
                `DEBUG_TESTPMU_DISPLAY(("Expected Tag_Data in data_out"));
                test_failure();
            end
        endcase
    endrule

    rule print_grid_info (!initialized);
        `DEBUG_TESTPMU_DISPLAY(("[GRID] Created %dx%d PMU grid", valueOf(NUM_PMUS), valueOf(NUM_PMUS)));
        initialized <= True;
    endrule

endmodule

typedef 28 NUM_TEST_VALUES1;
typedef 17 NUM_TEST_VALUES2;

// When i use NUM_TEST_VALUES in here its technically wrong
module mkTestPMUGrid2(Empty);


    Vector#(NUM_PMUS, Vector#(NUM_PMUS, PMU_IFC)) pmus <- mkPMUGrid;
    Reg#(Bool) initialized <- mkReg(False);

    function TaggedTile testValues(Bit#(TLog#(TAdd#(NUM_TEST_VALUES, 2))) i, Integer num_values);
        Vector#(TILE_SIZE, Vector#(TILE_SIZE, Scalar)) mat = replicate(replicate(0));
        StopToken token = 0;
        if (i == 3) begin
            token = 1;
        end
        if (i == fromInteger(num_values - 1)) begin
            token = 2;
        end
        
        let cur = unpack(extend(i));
        let tile_size = fromInteger(valueOf(TILE_SIZE));
        let tile_size_squared = tile_size * tile_size;  
        for (Integer k = 0; k < valueOf(TILE_SIZE); k = k + 1) begin
            for (Integer l = 0; l < valueOf(TILE_SIZE); l = l + 1) begin
                mat[k][l] = tile_size_squared * cur + tile_size * fromInteger(k) + fromInteger(l);
            end
        end
        return TaggedTile { t: pack(mat), st: token };
    endfunction

    // === State tracking ===
    Reg#(Bit#(TLog#(TAdd#(NUM_TEST_VALUES, 2)))) putIndex0 <- mkReg(0);
    Reg#(Bit#(TLog#(TAdd#(NUM_TEST_VALUES, 2)))) getIndex0 <- mkReg(0);
    Reg#(Bit#(TLog#(TAdd#(NUM_TEST_VALUES, 2)))) valIndex0 <- mkReg(0);

    Reg#(Bit#(TLog#(TAdd#(NUM_TEST_VALUES, 2)))) putIndex1 <- mkReg(0);
    Reg#(Bit#(TLog#(TAdd#(NUM_TEST_VALUES, 2)))) getIndex1 <- mkReg(0);
    Reg#(Bit#(TLog#(TAdd#(NUM_TEST_VALUES, 2)))) valIndex1 <- mkReg(0);

    // === Put values ===
    rule driveInput (initialized);
        if (putIndex0 < fromInteger(valueOf(NUM_TEST_VALUES1))) begin 
            pmus[1][1].put_data(tagged Tag_Data tuple2(tagged Tag_Tile testValues(putIndex0, fromInteger(valueOf(NUM_TEST_VALUES1))).t, testValues(putIndex0, fromInteger(valueOf(NUM_TEST_VALUES1))).st));
            // $display("Test: Putting value");
            // printTile(testValues[putIndex]);
            putIndex0 <= putIndex0 + 1;
        end else if (putIndex0 == fromInteger(valueOf(NUM_TEST_VALUES1))) begin
            pmus[1][1].put_data(tagged Tag_EndToken 0);
            putIndex0 <= putIndex0 + 1;
            // $display("Test: Putting end token");
        end

        if (putIndex1 < fromInteger(valueOf(NUM_TEST_VALUES2))) begin 
            pmus[2][1].put_data(tagged Tag_Data tuple2(tagged Tag_Tile testValues(putIndex1, fromInteger(valueOf(NUM_TEST_VALUES2))).t, testValues(putIndex1, fromInteger(valueOf(NUM_TEST_VALUES2))).st));
            // $display("Test: Putting value");
            // printTile(testValues[putIndex]);
            putIndex1 <= putIndex1 + 1;
        end else if (putIndex1 == fromInteger(valueOf(NUM_TEST_VALUES2))) begin
            pmus[2][1].put_data(tagged Tag_EndToken 0);
            putIndex1 <= putIndex1 + 1;
            // $display("Test: Putting end token");
        end
    endrule

    // === Handle token output ===
    rule handleToken0 (initialized);
        let token <- pmus[1][1].get_token();
        case (token) matches
            tagged Tag_Data {.d, .st}: begin
                case (d) matches
                    tagged Tag_Ref {.r, .deallocate}: begin
                        // tokens.upd(getIndex, tuple2(r, deallocate));
                        `DEBUG_TESTPMU_DISPLAY(("[TESTBENCH] Got token %d %d %d", r, deallocate, st));
                        getIndex0 <= getIndex0 + 1;
                        pmus[1][1].put_token(tagged Tag_Data tuple2(tagged Tag_Ref tuple2(r, False), st));
                    end
                    default: begin
                        `DEBUG_TESTPMU_DISPLAY(("Expected scalar token, got something else"));
                        test_failure();
                    end
                endcase
            end
            tagged Tag_EndToken .et: begin
                `DEBUG_TESTPMU_DISPLAY(("[TESTBENCH] End token received in token out"));
                pmus[1][1].put_token(tagged Tag_EndToken 0);
            end
            default: begin
                `DEBUG_TESTPMU_DISPLAY(("Expected Tag_Data in token_out"));
                test_failure();
            end
        endcase
    endrule

    rule handleToken1 (initialized);
        let token <- pmus[2][1].get_token();
        case (token) matches
            tagged Tag_Data {.d, .st}: begin
                case (d) matches
                    tagged Tag_Ref {.r, .deallocate}: begin
                        // tokens.upd(getIndex, tuple2(r, deallocate));
                        `DEBUG_TESTPMU_DISPLAY(("[TESTBENCH] Got token %d %d %d", r, deallocate, st));
                        getIndex1 <= getIndex1 + 1;
                        pmus[2][1].put_token(tagged Tag_Data tuple2(tagged Tag_Ref tuple2(r, False), st));
                    end
                    default: begin
                        `DEBUG_TESTPMU_DISPLAY(("Expected scalar token, got something else"));
                        test_failure();
                    end
                endcase
            end
            tagged Tag_EndToken .et: begin
                `DEBUG_TESTPMU_DISPLAY(("[TESTBENCH] End token received in token out"));
                pmus[2][1].put_token(tagged Tag_EndToken 0);
            end
            default: begin
                `DEBUG_TESTPMU_DISPLAY(("Expected Tag_Data in token_out"));
                test_failure();
            end
        endcase
    endrule

    // === Handle returned value ===
    rule handleValue0 (initialized);
        let value <- pmus[1][1].get_data();

        case (value) matches
            tagged Tag_Data {.d, .st}: begin
                case (d) matches
                    tagged Tag_Tile .t: begin
                        let expected = testValues(valIndex0, fromInteger(valueOf(NUM_TEST_VALUES1)));
                        valIndex0 <= valIndex0 + 1;

                        if (TaggedTile { t: t, st: st } == expected) begin
                            `DEBUG_TESTPMU_DISPLAY(("[TESTBENCH] PASSED (pmu[1][1]):"));
                            // printTile(TaggedTile { t: t, st: st });
                            `DEBUG_TESTPMU_DISPLAY(("Expected [st = %0d]:", expected.st));
                            `DEBUG_TESTPMU_DISPLAY(("Got [st = %0d]:", st));
                            // printTile(expected);
                        end else begin
                            `DEBUG_TESTPMU_DISPLAY(("[TESTBENCH] FAILED (pmu[1][1]):"));
                            // printTile(TaggedTile { t: t, st: st });
                            `DEBUG_TESTPMU_DISPLAY(("Expected [st = %0d]:", expected.st));
                            `DEBUG_TESTPMU_DISPLAY(("Got [st = %0d]:", st));
                            // printTile(expected);
                            // $finish(0); // Exits on failure
                        end
                    end
                    default: begin
                        `DEBUG_TESTPMU_DISPLAY(("Expected tile, got something else"));
                        test_failure();
                    end
                endcase
            end
            tagged Tag_EndToken .et: begin
                `DEBUG_TESTPMU_DISPLAY(("[TESTBENCH] End token received"));
                `DEBUG_TESTPMU_DISPLAY(("All tests completed at cycle %d", pmus[1][1].get_cycle_count()));
                if (valIndex1 < fromInteger(valueOf(NUM_TEST_VALUES2))) begin
                    `DEBUG_TESTPMU_DISPLAY(("[TESTBENCH] Not all values were processed in PMU 2"));
                end else if (valIndex1 > fromInteger(valueOf(NUM_TEST_VALUES2))) begin
                    `DEBUG_TESTPMU_DISPLAY(("[TESTBENCH] More values were processed in PMU 2 than expected"));
                end
                if (valIndex0 < fromInteger(valueOf(NUM_TEST_VALUES1))) begin
                    `DEBUG_TESTPMU_DISPLAY(("[TESTBENCH] Not all values were processed in PMU 1"));
                end else if (valIndex0 > fromInteger(valueOf(NUM_TEST_VALUES1))) begin
                    `DEBUG_TESTPMU_DISPLAY(("[TESTBENCH] More values were processed in PMU 1 than expected"));
                end
                // $finish(0);
            end
            default: begin
                `DEBUG_TESTPMU_DISPLAY(("Expected Tag_Data in data_out"));
                test_failure();
            end
        endcase
    endrule

    rule handleValue1 (initialized);
        let value <- pmus[2][1].get_data();

        case (value) matches
            tagged Tag_Data {.d, .st}: begin
                case (d) matches
                    tagged Tag_Tile .t: begin
                        let expected = testValues(valIndex1, fromInteger(valueOf(NUM_TEST_VALUES2)));
                        valIndex1 <= valIndex1 + 1;

                        if (TaggedTile { t: t, st: st } == expected) begin
                            `DEBUG_TESTPMU_DISPLAY(("[TESTBENCH] PASSED (pmu[2][1]):"));
                            // printTile(TaggedTile { t: t, st: st });
                            `DEBUG_TESTPMU_DISPLAY(("Expected [st = %0d]:", expected.st));
                            `DEBUG_TESTPMU_DISPLAY(("Got [st = %0d]:", st));
                            // printTile(expected);
                        end else begin
                            `DEBUG_TESTPMU_DISPLAY(("[TESTBENCH] FAILED (pmu[2][1]):"));
                            // printTile(TaggedTile { t: t, st: st });
                            `DEBUG_TESTPMU_DISPLAY(("Expected [st = %0d]:", expected.st));
                            `DEBUG_TESTPMU_DISPLAY(("Got [st = %0d]:", st));
                            // printTile(expected);
                            // $finish(0); // Exits on failure
                        end
                    end
                    default: begin
                        `DEBUG_TESTPMU_DISPLAY(("Expected tile, got something else"));
                        test_failure();
                    end
                endcase
            end
            tagged Tag_EndToken .et: begin
                `DEBUG_TESTPMU_DISPLAY(("[TESTBENCH] End token received"));
                `DEBUG_TESTPMU_DISPLAY(("All tests completed at cycle %d", pmus[1][1].get_cycle_count()));
                test_failure();
            end
            default: begin
                `DEBUG_TESTPMU_DISPLAY(("Expected Tag_Data in data_out"));
                test_failure();
            end
        endcase
    endrule

    rule print_grid_info (!initialized);
        `DEBUG_TESTPMU_DISPLAY(("[GRID] Created %dx%d PMU grid", valueOf(NUM_PMUS), valueOf(NUM_PMUS)));
        initialized <= True;
    endrule

endmodule

// ============================================================================
// Helper modules (you may need to define mkRepeatStatic if its not available)
// ============================================================================

// Uncomment and modify this if you dont have mkRepeatStatic available elsewhere
/*
interface RepeatStatic_IFC;
    method Action put(Int#(32) i, ChannelMessage msg);
    method ActionValue#(ChannelMessage) get(Int#(32) i);
endinterface

module mkRepeatStatic#(Integer delay)(RepeatStatic_IFC);
    FIFO#(ChannelMessage) fifo <- mkSizedFIFO(delay + 1);
    
    method Action put(Int#(32) i, ChannelMessage msg);
        fifo.enq(msg);
    endmethod
    
    method ActionValue#(ChannelMessage) get(Int#(32) i);
        fifo.deq();
        return fifo.first();
    endmethod
endmodule
*/