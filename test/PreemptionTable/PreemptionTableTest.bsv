import PreemptionTable::*;
import Types::*;
import Parameters::*;
import SchedulerToPreemptionTypes::*;
import HandshakeTypes::*;
import Types::*;
import InterconnectTypes::*;
import Parameters::*;
import StmtFSM::*;
import FShow::*;
import DebugFlags::*;
import TestBase::*;

`include "DebugFlags.bsv"
`include "PreemptionTable/PreemptionTable.bsv"



typedef 2 NUM_RESOURCES_TEST;
typedef 10 NUM_ENTRIES_TEST;

// Synthesized version of PreemptionTable for testing
module mkPreemptionTable1(PreemptionTable_IFC#(NUM_ENTRIES_TEST, 5, NUM_RESOURCES_TEST));
    function idToStorageLocation(x) = truncate(x.sid.id);
    function storageLocationToId(x) = GlobalPortID {sid: StreamID {id: extend(x), compute_type: ComputeType_CU}, pid: 0};
    function locationToLinear(x, y) = 1;
    
    PreemptionTable_IFC#(NUM_ENTRIES_TEST, 5, NUM_RESOURCES_TEST) _ifc <- mkPreemptionTable(idToStorageLocation, storageLocationToId, locationToLinear);
    return _ifc;
endmodule

module mkPreemptionTableTest(Test); 
    PreemptionTable_IFC#(NUM_ENTRIES_TEST, 5, NUM_RESOURCES_TEST) preemption_table <- mkPreemptionTable1;

    FIFOF#(ChannelMessage) into_preempt <- mkFIFOF();
    FIFOF#(DataWithTarget) from_preempt <- mkFIFOF();
    FIFOF#(SchedulerToPreemption) preempt_request <- mkFIFOF();
    
    FIFOFToSendCommit#(SchedulerToPreemption) preempt_request_send <- mkFIFOFToSendCommit();
    RecvCommitToFIFOF#(DataWithTarget) from_preempt_recv <- mkRecvCommitToFIFOF();
    FIFOFToSendCommit#(ChannelMessage) into_preempt_send <- mkFIFOFToSendCommit();

    mkConnection(preemption_table.preempt_request, preempt_request_send.send);
    mkConnection(preemption_table.from_preempt, from_preempt_recv.recv);
    mkConnection(preemption_table.into_preempt, into_preempt_send.send);

    mkAutoFSM(
        seq     
            preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 0}, x: 0, y: 0 });
            action 
                `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got from preemption table: ", fshow(from_preempt_recv.fifof.first())));
                from_preempt_recv.fifof.deq();
            endaction 

            into_preempt_send.fifof.enq(ChannelMessage {body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 0, 0), id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 0}});
            into_preempt_send.fifof.enq(ChannelMessage {body: tagged Tag_Divider, id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 0}});

            noAction();
            noAction();
            preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 0}, x: 0, y: 0 });

            repeat (2)
                action 
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got from preemption table: ", fshow(from_preempt_recv.fifof.first())));
                    from_preempt_recv.fifof.deq();
                endaction 

            into_preempt_send.fifof.enq(ChannelMessage {body: tagged Tag_Unblock unpack(0), id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 0}});
            action 
                `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got from preemption table: ", fshow(from_preempt_recv.fifof.first())));
                from_preempt_recv.fifof.deq();
            endaction 

        endseq
    );
endmodule

// ----------------------------------------------------------------
// "Fabric" test configuration (keep as small as possible)
//
// Constraints from the tests:
// - Need IO id 0 (storage loc 0)
// - Need MU id 1 (storage loc = 2*MAX_STREAM_IDS_PER_TYPE + 1)
// - Need depth >= 2 to buffer DATA + DIVIDER simultaneously
// - Need resource/port space big enough for the original fabric port mapping:
//   locationToLinear(4,3) == 18  => num_resources >= 19
// ----------------------------------------------------------------
typedef 6  FABRIC_NUM_ENTRIES;       // >= (2*MAX_STREAM_IDS_PER_TYPE + 1) + 1 = 6 when MAX_STREAM_IDS_PER_TYPE=2
typedef 5  FABRIC_DEPTH;             // buffer at least {DATA, DIVIDER}
typedef 19 FABRIC_NUM_RESOURCES;     // ports 0..18
typedef 2  MAX_STREAM_IDS_PER_TYPE;  // allow id 0 and id 1 per compute type

function UInt#(32) locationToLinear(XLoc x, YLoc y);
    UInt#(32) x_val = extend(unpack(pack(x)));
    UInt#(32) y_val = extend(unpack(pack(y)));
    if (x_val == 0) begin
        // IO units: y=1->0, y=2->1, y=3->2
        return y_val - 1;
    end else if (x_val == 1) begin
        // ComputeDirect: y=0->3, y=1->4, y=2->5, y=3->6
        return 3 + y_val;
    end else if (x_val == 2) begin
        // Meta: y=0->7, y=1->8, y=2->9, y=3->10
        return 7 + y_val;
    end else if (x_val == 3) begin
        // Matmul: y=0->11, y=1->12, y=2->13, y=3->14
        return 11 + y_val;
    end else begin // x_val == 4
        // PMU: y=0->15, y=1->16, y=2->17, y=3->18
        return 15 + y_val;
    end
endfunction

function UInt#(TLog#(FABRIC_NUM_ENTRIES)) idToStorageLocation(GlobalPortID x);
    // Account for compute_type to avoid collisions between different compute types
    // Use offsets based on MAX_STREAM_IDS_PER_TYPE
    UInt#(32) max_per_type = fromInteger(valueOf(MAX_STREAM_IDS_PER_TYPE));
    UInt#(32) base_offset = case (x.sid.compute_type) matches
        ComputeType_IO: return 0;
        ComputeType_CU: return max_per_type;
        ComputeType_MU: return 2 * max_per_type;
        ComputeType_MMU: return 3 * max_per_type;
        ComputeType_PMU: return 4 * max_per_type;
        default: return 0;
    endcase;
    return truncate(base_offset + extend(x.sid.id));
endfunction

function GlobalPortID storageLocationToId(UInt#(TLog#(FABRIC_NUM_ENTRIES)) x);
    // Reverse mapping - determine compute_type from storage location
    UInt#(32) loc = extend(x);
    UInt#(32) max_per_type = fromInteger(valueOf(MAX_STREAM_IDS_PER_TYPE));
    ComputeType ct = (loc < max_per_type) ? ComputeType_IO :
                     (loc < 2 * max_per_type) ? ComputeType_CU :
                     (loc < 3 * max_per_type) ? ComputeType_MU :
                     (loc < 4 * max_per_type) ? ComputeType_MMU : ComputeType_PMU;
    UInt#(32) base_offset = (loc < max_per_type) ? 0 :
                            (loc < 2 * max_per_type) ? max_per_type :
                            (loc < 3 * max_per_type) ? 2 * max_per_type :
                            (loc < 4 * max_per_type) ? 3 * max_per_type : 4 * max_per_type;
    return GlobalPortID {sid: StreamID {id: truncate(loc - base_offset), compute_type: ct}, pid: 0};
endfunction

module mkPreemptionTable2(PreemptionTable_IFC#(FABRIC_NUM_ENTRIES, FABRIC_DEPTH, FABRIC_NUM_RESOURCES));
    PreemptionTable_IFC#(FABRIC_NUM_ENTRIES, FABRIC_DEPTH, FABRIC_NUM_RESOURCES) p_table <- mkPreemptionTable(idToStorageLocation, storageLocationToId, locationToLinear);
    return p_table;
endmodule

// Test case matching the exact trace from the log
module mkPreemptionTableFabricTest(Test);
    PreemptionTable_IFC#(FABRIC_NUM_ENTRIES, FABRIC_DEPTH, FABRIC_NUM_RESOURCES) preemption_table <- mkPreemptionTable2;

    FIFOFToSendCommit#(SchedulerToPreemption) preempt_request_send <- mkFIFOFToSendCommit();
    RecvCommitToFIFOF#(DataWithTarget) from_preempt_recv <- mkRecvCommitToFIFOF();
    FIFOFToSendCommit#(ChannelMessage) into_preempt_send <- mkFIFOFToSendCommit();

    mkConnection(preemption_table.preempt_request, preempt_request_send.send);
    mkConnection(preemption_table.from_preempt, from_preempt_recv.recv);
    mkConnection(preemption_table.into_preempt, into_preempt_send.send);

    mkAutoFSM(
        seq
            // Wait for initialization
            await(preemption_table.is_initialized());
            
            // Test 1: Request for IO, id 0 from port (0, 1) -> port 0
            // locationToLinear(0, 1) = 1 - 1 = 0
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("=== Test 1: Request for IO id 0 from (0,1) -> should get Tag_Divider ==="));
            preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0}, x: 0, y: 1 });
            action
                let response = from_preempt_recv.fifof.first();
                `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got response: ", fshow(response)));
                if (response.data.body matches tagged Tag_Divider) begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 1 PASSED: Got Tag_Divider for empty FIFO"));
                end else begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 1 FAILED: Expected Tag_Divider but got: ", fshow(response.data.body)));
                    test_failure_with_code(1);
                end
                from_preempt_recv.fifof.deq();
            endaction

            noAction();
            
            // Test 2: Request from (2,0) for MU id 1 -> port 7 (matches the original trace)
            // locationToLinear(2, 0) = 7 + 0 = 7
            // idToStorageLocation(MU,id=1) = 2*MAX_STREAM_IDS_PER_TYPE + 1 = 5
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("=== Test 2: Request from (2,0) for MU id 1 -> port 7 -> should get Tag_Divider ==="));
            preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 0}, x: 2, y: 0 });
            action
                let response = from_preempt_recv.fifof.first();
                `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got response: ", fshow(response)));
                if (response.data.body matches tagged Tag_Divider) begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 2 PASSED: Got Tag_Divider for empty FIFO"));
                end else begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 2 FAILED: Expected Tag_Divider but got: ", fshow(response.data.body)));
                    test_failure_with_code(1);
                end
                from_preempt_recv.fifof.deq();
            endaction

            `DEBUG_PREEMPTIONTABLE_DISPLAY(("=== ALL TESTS PASSED ==="));
            test_success();
        endseq
    );
endmodule

module mkPreemptionTableMultipleReadsTest(Test);
    PreemptionTable_IFC#(FABRIC_NUM_ENTRIES, FABRIC_DEPTH, FABRIC_NUM_RESOURCES) preemption_table <- mkPreemptionTable2;

    FIFOFToSendCommit#(SchedulerToPreemption) preempt_request_send <- mkFIFOFToSendCommit();
    RecvCommitToFIFOF#(DataWithTarget) from_preempt_recv <- mkRecvCommitToFIFOF();
    FIFOFToSendCommit#(ChannelMessage) into_preempt_send <- mkFIFOFToSendCommit();

    mkConnection(preemption_table.preempt_request, preempt_request_send.send);
    mkConnection(preemption_table.from_preempt, from_preempt_recv.recv);
    mkConnection(preemption_table.into_preempt, into_preempt_send.send);

    mkAutoFSM(
        seq
            // Wait for initialization
            await(preemption_table.is_initialized());
            
            // Test 1: Request for IO, id 0 from port (0, 1) -> port 0
            // locationToLinear(0, 1) = 1 - 1 = 0
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("=== Test 1: Request for IO id 0 from (0,1) -> should get Tag_Divider ==="));
            preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0}, x: 0, y: 1 });
            action
                let response = from_preempt_recv.fifof.first();
                `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got response: ", fshow(response)));
                if (response.data.body matches tagged Tag_Divider) begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 1 PASSED: Got Tag_Divider for empty FIFO"));
                end else begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 1 FAILED: Expected Tag_Divider but got: ", fshow(response.data.body)));
                    test_failure_with_code(1);
                end
                from_preempt_recv.fifof.deq();
            endaction

            noAction();
            
            // Test 2: Request from (2, 0) for MU id 1 -> port 7
            // locationToLinear(2, 0) = 7 + 0 = 7
            // idToStorageLocation for MU id 1 = 2 * MAX_STREAM_IDS_PER_TYPE + 1
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("=== Test 2: Request from (2,0) for MU id 1 -> port 7 -> should get Tag_Divider ==="));
            preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 0}, x: 2, y: 0 });
            action
                let response = from_preempt_recv.fifof.first();
                `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got response: ", fshow(response)));
                if (response.data.body matches tagged Tag_Divider) begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 2 PASSED: Got Tag_Divider for empty FIFO"));
                end else begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 2 FAILED: Expected Tag_Divider but got: ", fshow(response.data.body)));
                    test_failure_with_code(1);
                end
                from_preempt_recv.fifof.deq();
            endaction


            // Test 3: Send another request for IO, id 0 from (0, 1) -> port 0
            // A Tag_Request on the network side should be forwardable while Draining.
            // IMPORTANT: `from_preempt_recv.fifof.first()` is blocking, so we must `await(notEmpty)` first.
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("=== Test 3: Inject Tag_Request for IO id 0 -> should be forwarded ==="));
            into_preempt_send.fifof.enq(ChannelMessage {body: tagged Tag_Request ChannelMessageRequestType {location: Location {x: 0, y: 1}, ctr: 0}, id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0}, ctr: 1});
            action
                let response = from_preempt_recv.fifof.first();
                `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got response: ", fshow(response)));
                if (response.data.body matches tagged Tag_Request .rq &&& rq.location == Location {x: 0, y: 1} &&& rq.ctr == 0) begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 3 PASSED: Got Tag_Request"));
                end else begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 3 FAILED: Expected Tag_Request but got: ", fshow(response.data.body)));
                    test_failure_with_code(1);
                end
                from_preempt_recv.fifof.deq();
            endaction
            
            // Test 4: Send some data and a divider for IO, id 0 from (0, 1) -> port 0
            // This should NOT be forwarded until the divider returns (slot is Storing after DATA).
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("=== Test 4: Inject Tag_Data for IO id 0 -> should NOT be forwarded yet (Storing) ==="));
            into_preempt_send.fifof.enq(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile 0, 0, 0), id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0}, ctr: 2});
            repeat (10) noAction();
            action
                if (from_preempt_recv.fifof.notEmpty()) begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 4 FAILED: Expected no output while Storing, but got: ", fshow(from_preempt_recv.fifof.first())));
                    test_failure_with_code(1);
                end else begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 4 PASSED: No output while Storing"));
                end
            endaction

            // Test 5: Send a scheduler request while still Storing (it should wait), then return DIVIDER.
            // Once DIVIDER arrives, the slot becomes Draining again and we should see DATA then DIVIDER.
            `DEBUG_PREEMPTIONTABLE_DISPLAY(("=== Test 5: While Storing, issue request; then inject divider -> expect DATA then DIVIDER ==="));
            preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0}, x: 0, y: 1 });

            into_preempt_send.fifof.enq(ChannelMessage {
                body: tagged Tag_Divider,
                id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
                ctr: 3
            });

            action
                let response = from_preempt_recv.fifof.first();
                `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got response: ", fshow(response)));
                if (response.data.body matches tagged Tag_Data .data) begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 5 step 1 PASSED: Got Tag_Data"));
                end else begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 5 step 1 FAILED: Expected Tag_Data but got: ", fshow(response.data.body)));
                    test_failure_with_code(1);
                end
                from_preempt_recv.fifof.deq();
            endaction

            action
                let response = from_preempt_recv.fifof.first();
                `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got response: ", fshow(response)));
                if (response.data.body matches tagged Tag_Divider) begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 5 step 2 PASSED: Got Tag_Divider"));
                end else begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 5 step 2 FAILED: Expected Tag_Divider but got: ", fshow(response.data.body)));
                    test_failure_with_code(1);
                end
                from_preempt_recv.fifof.deq();
            endaction

            `DEBUG_PREEMPTIONTABLE_DISPLAY(("=== Test 6: Inject Tag_Request for IO id 0 -> should be forwarded ==="));
            into_preempt_send.fifof.enq(ChannelMessage {
                body: tagged Tag_Request ChannelMessageRequestType {location: Location {x: 0, y: 1}, ctr: 0}, 
                id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, 
                pid: 0}, 
                ctr: 4
            });

            action
                let response = from_preempt_recv.fifof.first();
                `DEBUG_PREEMPTIONTABLE_DISPLAY(("Got response: ", fshow(response)));
                if (response.data.body matches tagged Tag_Request .rq &&& rq.location == Location {x: 0, y: 1} &&& rq.ctr == 0) begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 5 step 3 PASSED: Got Tag_Request"));
                end else begin
                    `DEBUG_PREEMPTIONTABLE_DISPLAY(("Test 5 step 3 FAILED: Expected Tag_Request but got: ", fshow(response.data.body)));
                    test_failure_with_code(1);
                end
            endaction 

            `DEBUG_PREEMPTIONTABLE_DISPLAY(("=== ALL TESTS PASSED ==="));
            test_success();
        endseq
    );
endmodule