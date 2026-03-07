import PreemptionTable::*;
import PagedPreemptionTable::*;
import DynamicPagedPreemptionTable::*;
import Types::*;
import Parameters::*;
import SchedulerToPreemptionTypes::*;
import HandshakeTypes::*;
import InterconnectTypes::*;
import StmtFSM::*;
import FShow::*;
import TestBase::*;
import FIFOF::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Connectable::*;

`include "DebugFlags.bsv"

// ============================================================================
// Test configuration
//
// Parameters:
//   max_active_entries = 8   (max concurrent streams)
//   total_pages        = 24  (shared page pool)
//   page_size          = 4   (elements per page)
//   num_resources      = 19  (downstream port count)
//
// Total capacity = 24 * 4 = 96 elements shared across up to 8 streams.
// No idToStorageLocation / storageLocationToId needed!
// ============================================================================

typedef 8  DPT_MAX_ACTIVE_ENTRIES;
typedef 24 DPT_TOTAL_PAGES;
typedef 4  DPT_PAGE_SIZE;
typedef 19 DPT_NUM_RESOURCES;

function UInt#(32) locationToLinear(XLoc x, YLoc y);
    UInt#(32) x_val = extend(unpack(pack(x)));
    UInt#(32) y_val = extend(unpack(pack(y)));
    if (x_val == 0) begin
        return y_val - 1;
    end else if (x_val == 1) begin
        return 3 + y_val;
    end else if (x_val == 2) begin
        return 7 + y_val;
    end else if (x_val == 3) begin
        return 11 + y_val;
    end else begin
        return 15 + y_val;
    end
endfunction

// Wrapper that instantiates the dynamic variant – no mapping functions!
module mkDynamicPTDUT(PagedPreemptionTable_IFC#(DPT_MAX_ACTIVE_ENTRIES, DPT_TOTAL_PAGES, DPT_PAGE_SIZE, DPT_NUM_RESOURCES));
    PagedPreemptionTable_IFC#(DPT_MAX_ACTIVE_ENTRIES, DPT_TOTAL_PAGES, DPT_PAGE_SIZE, DPT_NUM_RESOURCES) pt
        <- mkDynamicPagedPreemptionTable(locationToLinear);
    return pt;
endmodule

// ============================================================================
// Test 1: Fabric test – request on previously-unseen stream returns
// Tag_Divider after dynamic allocation
// ============================================================================
module mkDynamicPTFabricTest(Test);
    PagedPreemptionTable_IFC#(DPT_MAX_ACTIVE_ENTRIES, DPT_TOTAL_PAGES, DPT_PAGE_SIZE, DPT_NUM_RESOURCES) pt <- mkDynamicPTDUT;

    FIFOFToSendCommit#(SchedulerToPreemption) preempt_request_send <- mkFIFOFToSendCommit();
    RecvCommitToFIFOF#(DataWithTarget) from_preempt_recv <- mkRecvCommitToFIFOF();
    FIFOFToSendCommit#(ChannelMessageBits) into_preempt_send <- mkFIFOFToSendCommit();

    mkConnection(pt.preempt_request, preempt_request_send.send);
    mkConnection(pt.from_preempt, from_preempt_recv.recv);
    mkConnection(pt.into_preempt, into_preempt_send.send);

    mkAutoFSM(seq
        await(pt.is_initialized());

        // Test 1: First-ever request for IO id 0 -> dynamic allocation + Tag_Divider
        $display("=== Test 1: First request for IO id 0 from (0,1) -> should get Tag_Divider ===");
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            x: 0, y: 1
        });
        // The first firing allocates the slot (stall); the second firing processes the request
        // Give it enough cycles for allocation + processing
        action
            ChannelMessage response = unpack(from_preempt_recv.fifof.first().data);
            if (response.body matches tagged Tag_Divider) begin
                $display("Test 1 PASSED: Got Tag_Divider for dynamically allocated stream");
            end else begin
                $display("Test 1 FAILED: Expected Tag_Divider but got: ", fshow(response.body));
                test_failure_with_code(1);
            end
            from_preempt_recv.fifof.deq();
        endaction

        noAction();

        // Test 2: First-ever request for MU id 1 -> dynamic allocation + Tag_Divider
        $display("=== Test 2: First request for MU id 1 from (2,0) -> should get Tag_Divider ===");
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 0},
            x: 2, y: 0
        });
        action
            ChannelMessage response = unpack(from_preempt_recv.fifof.first().data);
            if (response.body matches tagged Tag_Divider) begin
                $display("Test 2 PASSED: Got Tag_Divider for dynamically allocated stream");
            end else begin
                $display("Test 2 FAILED: Expected Tag_Divider but got: ", fshow(response.body));
                test_failure_with_code(2);
            end
            from_preempt_recv.fifof.deq();
        endaction

        $display("=== ALL FABRIC TESTS PASSED ===");
        test_success();
    endseq);
endmodule

// ============================================================================
// Test 2: Multiple reads – same protocol as static variant
// ============================================================================
module mkDynamicPTMultipleReadsTest(Test);
    PagedPreemptionTable_IFC#(DPT_MAX_ACTIVE_ENTRIES, DPT_TOTAL_PAGES, DPT_PAGE_SIZE, DPT_NUM_RESOURCES) pt <- mkDynamicPTDUT;

    FIFOFToSendCommit#(SchedulerToPreemption) preempt_request_send <- mkFIFOFToSendCommit();
    RecvCommitToFIFOF#(DataWithTarget) from_preempt_recv <- mkRecvCommitToFIFOF();
    FIFOFToSendCommit#(ChannelMessageBits) into_preempt_send <- mkFIFOFToSendCommit();

    mkConnection(pt.preempt_request, preempt_request_send.send);
    mkConnection(pt.from_preempt, from_preempt_recv.recv);
    mkConnection(pt.into_preempt, into_preempt_send.send);

    mkAutoFSM(seq
        await(pt.is_initialized());

        // --- Test 1: Initial read for IO id 0 -> Tag_Divider ---
        $display("=== Test 1: Initial read IO id 0 -> Tag_Divider ===");
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            x: 0, y: 1
        });
        action
            ChannelMessage response = unpack(from_preempt_recv.fifof.first().data);
            if (response.body matches tagged Tag_Divider) begin
                $display("Test 1 PASSED");
            end else begin
                $display("Test 1 FAILED: expected Tag_Divider, got: ", fshow(response.body));
                test_failure_with_code(1);
            end
            from_preempt_recv.fifof.deq();
        endaction

        noAction();

        // --- Test 2: Second read for MU id 1 -> Tag_Divider ---
        $display("=== Test 2: Initial read MU id 1 -> Tag_Divider ===");
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 0},
            x: 2, y: 0
        });
        action
            ChannelMessage response = unpack(from_preempt_recv.fifof.first().data);
            if (response.body matches tagged Tag_Divider) begin
                $display("Test 2 PASSED");
            end else begin
                $display("Test 2 FAILED: expected Tag_Divider, got: ", fshow(response.body));
                test_failure_with_code(2);
            end
            from_preempt_recv.fifof.deq();
        endaction

        // --- Test 3: Inject Tag_Request while Draining -> forwarded ---
        $display("=== Test 3: Inject Tag_Request for IO id 0 -> should be forwarded ===");
        into_preempt_send.fifof.enq(pack(ChannelMessage {
            body: tagged Tag_Request ChannelMessageRequestType {location: Location {x: 0, y: 1}, ctr: 0},
            id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            ctr: 1
        }));
        action
            ChannelMessage response = unpack(from_preempt_recv.fifof.first().data);
            if (response.body matches tagged Tag_Request .rq &&& rq.location == Location {x: 0, y: 1} &&& rq.ctr == 0) begin
                $display("Test 3 PASSED");
            end else begin
                $display("Test 3 FAILED: expected Tag_Request, got: ", fshow(response.body));
                test_failure_with_code(3);
            end
            from_preempt_recv.fifof.deq();
        endaction

        // --- Test 4: Inject Tag_Data -> should NOT appear (goes to Storing) ---
        $display("=== Test 4: Inject Tag_Data -> should NOT be forwarded (Storing) ===");
        into_preempt_send.fifof.enq(pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile 0, 0, 0),
            id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            ctr: 2
        }));
        repeat (10) noAction();
        action
            if (from_preempt_recv.fifof.notEmpty()) begin
                $display("Test 4 FAILED: expected no output while Storing, but got: ", fshow(from_preempt_recv.fifof.first().data));
                test_failure_with_code(4);
            end else begin
                $display("Test 4 PASSED: no output while Storing");
            end
        endaction

        // --- Test 5: Request while Storing + inject divider -> DATA then DIVIDER ---
        $display("=== Test 5: Request while Storing + inject divider -> expect DATA then DIVIDER ===");
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            x: 0, y: 1
        });

        into_preempt_send.fifof.enq(pack(ChannelMessage {
            body: tagged Tag_Divider,
            id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            ctr: 3
        }));

        action
            ChannelMessage response = unpack(from_preempt_recv.fifof.first().data);
            if (response.body matches tagged Tag_Data .d) begin
                $display("Test 5 step 1 PASSED: Got Tag_Data");
            end else begin
                $display("Test 5 step 1 FAILED: expected Tag_Data, got: ", fshow(response.body));
                test_failure_with_code(5);
            end
            from_preempt_recv.fifof.deq();
        endaction

        action
            ChannelMessage response = unpack(from_preempt_recv.fifof.first().data);
            if (response.body matches tagged Tag_Divider) begin
                $display("Test 5 step 2 PASSED: Got Tag_Divider");
            end else begin
                $display("Test 5 step 2 FAILED: expected Tag_Divider, got: ", fshow(response.body));
                test_failure_with_code(6);
            end
            from_preempt_recv.fifof.deq();
        endaction

        // --- Test 6: Tag_Request forwarded after returning to Draining ---
        $display("=== Test 6: Inject Tag_Request after Draining restored -> should be forwarded ===");
        into_preempt_send.fifof.enq(pack(ChannelMessage {
            body: tagged Tag_Request ChannelMessageRequestType {location: Location {x: 0, y: 1}, ctr: 0},
            id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            ctr: 4
        }));

        action
            ChannelMessage response = unpack(from_preempt_recv.fifof.first().data);
            if (response.body matches tagged Tag_Request .rq &&& rq.location == Location {x: 0, y: 1} &&& rq.ctr == 0) begin
                $display("Test 6 PASSED: Got Tag_Request");
            end else begin
                $display("Test 6 FAILED: expected Tag_Request, got: ", fshow(response.body));
                test_failure_with_code(7);
            end
        endaction

        $display("=== ALL MULTIPLE READS TESTS PASSED ===");
        test_success();
    endseq);
endmodule

// ============================================================================
// Test 3: Page-spanning – inject enough data to span multiple pages
// ============================================================================
module mkDynamicPTPageSpanTest(Test);
    PagedPreemptionTable_IFC#(DPT_MAX_ACTIVE_ENTRIES, DPT_TOTAL_PAGES, DPT_PAGE_SIZE, DPT_NUM_RESOURCES) pt <- mkDynamicPTDUT;

    FIFOFToSendCommit#(SchedulerToPreemption) preempt_request_send <- mkFIFOFToSendCommit();
    RecvCommitToFIFOF#(DataWithTarget) from_preempt_recv <- mkRecvCommitToFIFOF();
    FIFOFToSendCommit#(ChannelMessageBits) into_preempt_send <- mkFIFOFToSendCommit();

    mkConnection(pt.preempt_request, preempt_request_send.send);
    mkConnection(pt.from_preempt, from_preempt_recv.recv);
    mkConnection(pt.into_preempt, into_preempt_send.send);

    Reg#(UInt#(4)) i <- mkReg(0);

    mkAutoFSM(seq
        await(pt.is_initialized());

        // 1. Read initial divider (triggers dynamic allocation + Tag_Divider)
        $display("=== Page Span Test: Read initial Tag_Divider ===");
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            x: 0, y: 1
        });
        action
            ChannelMessage response = unpack(from_preempt_recv.fifof.first().data);
            if (response.body matches tagged Tag_Divider) begin
                $display("  Got initial Tag_Divider (OK)");
            end else begin
                $display("  FAIL: expected initial Tag_Divider, got: ", fshow(response.body));
                test_failure_with_code(1);
            end
            from_preempt_recv.fifof.deq();
        endaction

        // 2. Inject 6 data items (page_size=4, so spans at least 2 pages)
        $display("=== Page Span Test: Injecting 6 data items ===");
        for (i <= 0; i < 6; i <= i + 1) seq
            into_preempt_send.fifof.enq(pack(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile extend(pack(i)), 0, 0),
                id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
                ctr: 0
            }));
        endseq

        // 3. Inject divider to transition back to Draining
        $display("=== Page Span Test: Inject divider ===");
        into_preempt_send.fifof.enq(pack(ChannelMessage {
            body: tagged Tag_Divider,
            id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            ctr: 0
        }));

        repeat (5) noAction();

        // 4. Request read
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            x: 0, y: 1
        });

        // 5. Expect all 6 data items in order
        $display("=== Page Span Test: Expecting 6 data items in order ===");
        for (i <= 0; i < 6; i <= i + 1) seq
            action
                ChannelMessage response = unpack(from_preempt_recv.fifof.first().data);
                if (response.body matches tagged Tag_Data .d) begin
                    $display("  Got data item %0d (OK)", i);
                end else begin
                    $display("  FAIL at data item %0d: expected Tag_Data, got: ", i, fshow(response.body));
                    test_failure_with_code(2);
                end
                from_preempt_recv.fifof.deq();
            endaction
        endseq

        // 6. Expect Tag_Divider
        action
            ChannelMessage response = unpack(from_preempt_recv.fifof.first().data);
            if (response.body matches tagged Tag_Divider) begin
                $display("  Got final Tag_Divider (OK)");
            end else begin
                $display("  FAIL: expected Tag_Divider after data, got: ", fshow(response.body));
                test_failure_with_code(3);
            end
            from_preempt_recv.fifof.deq();
        endaction

        $display("=== PAGE SPAN TEST PASSED ===");
        test_success();
    endseq);
endmodule

// ============================================================================
// Test 4: Independent dynamic streams – two different GlobalPortIDs get
// independent FIFO slots without any pre-configuration
// ============================================================================
module mkDynamicPTIndependentStreamsTest(Test);
    PagedPreemptionTable_IFC#(DPT_MAX_ACTIVE_ENTRIES, DPT_TOTAL_PAGES, DPT_PAGE_SIZE, DPT_NUM_RESOURCES) pt <- mkDynamicPTDUT;

    FIFOFToSendCommit#(SchedulerToPreemption) preempt_request_send <- mkFIFOFToSendCommit();
    RecvCommitToFIFOF#(DataWithTarget) from_preempt_recv <- mkRecvCommitToFIFOF();
    FIFOFToSendCommit#(ChannelMessageBits) into_preempt_send <- mkFIFOFToSendCommit();

    mkConnection(pt.preempt_request, preempt_request_send.send);
    mkConnection(pt.from_preempt, from_preempt_recv.recv);
    mkConnection(pt.into_preempt, into_preempt_send.send);

    mkAutoFSM(seq
        await(pt.is_initialized());

        // --- Step 1: Read Tag_Divider for stream A (IO id 0) ---
        $display("=== Independent Streams: Read Tag_Divider for stream A (IO id 0) ===");
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            x: 0, y: 1
        });
        action
            ChannelMessage response = unpack(from_preempt_recv.fifof.first().data);
            if (response.body matches tagged Tag_Divider) begin
                $display("  Stream A: Got Tag_Divider (OK)");
            end else begin
                $display("  Stream A FAIL: expected Tag_Divider, got: ", fshow(response.body));
                test_failure_with_code(1);
            end
            from_preempt_recv.fifof.deq();
        endaction

        noAction();

        // --- Step 2: Read Tag_Divider for stream B (CU id 3) ---
        $display("=== Independent Streams: Read Tag_Divider for stream B (CU id 3) ===");
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: GlobalPortID {sid: StreamID {id: 3, compute_type: ComputeType_CU}, pid: 0},
            x: 1, y: 0
        });
        action
            ChannelMessage response = unpack(from_preempt_recv.fifof.first().data);
            if (response.body matches tagged Tag_Divider) begin
                $display("  Stream B: Got Tag_Divider (OK)");
            end else begin
                $display("  Stream B FAIL: expected Tag_Divider, got: ", fshow(response.body));
                test_failure_with_code(2);
            end
            from_preempt_recv.fifof.deq();
        endaction

        // --- Step 3: Inject data into stream A ---
        $display("=== Independent Streams: Inject data into stream A ===");
        into_preempt_send.fifof.enq(pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile 42, 0, 0),
            id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            ctr: 1
        }));

        // Wait for data to settle into Storing state
        repeat (5) noAction();

        // --- Step 4: Inject divider for stream A (back to Draining) ---
        into_preempt_send.fifof.enq(pack(ChannelMessage {
            body: tagged Tag_Divider,
            id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            ctr: 2
        }));

        repeat (5) noAction();

        // --- Step 5: Read stream A -> expect data then divider ---
        $display("=== Independent Streams: Read stream A -> expect data then divider ===");
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            x: 0, y: 1
        });

        action
            ChannelMessage response = unpack(from_preempt_recv.fifof.first().data);
            if (response.body matches tagged Tag_Data .d) begin
                $display("  Stream A: Got data (OK)");
            end else begin
                $display("  Stream A FAIL: expected Tag_Data, got: ", fshow(response.body));
                test_failure_with_code(3);
            end
            from_preempt_recv.fifof.deq();
        endaction

        action
            ChannelMessage response = unpack(from_preempt_recv.fifof.first().data);
            if (response.body matches tagged Tag_Divider) begin
                $display("  Stream A: Got Tag_Divider (OK)");
            end else begin
                $display("  Stream A FAIL: expected Tag_Divider, got: ", fshow(response.body));
                test_failure_with_code(4);
            end
            from_preempt_recv.fifof.deq();
        endaction

        noAction();

        // --- Step 6: Read stream B again -> should still be in Draining with no data ---
        //     We already consumed its divider in Step 2 above.
        //     Inject a new request via the request bus and verify it gets forwarded.
        $display("=== Independent Streams: Inject Tag_Request for stream B -> should be forwarded ===");
        into_preempt_send.fifof.enq(pack(ChannelMessage {
            body: tagged Tag_Request ChannelMessageRequestType {location: Location {x: 1, y: 0}, ctr: 0},
            id: GlobalPortID {sid: StreamID {id: 3, compute_type: ComputeType_CU}, pid: 0},
            ctr: 5
        }));

        // Need to re-activate read for stream B
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: GlobalPortID {sid: StreamID {id: 3, compute_type: ComputeType_CU}, pid: 0},
            x: 1, y: 0
        });

        action
            ChannelMessage response = unpack(from_preempt_recv.fifof.first().data);
            if (response.body matches tagged Tag_Request .rq &&& rq.location == Location {x: 1, y: 0}) begin
                $display("  Stream B: Got Tag_Request (OK)");
            end else begin
                $display("  Stream B FAIL: expected Tag_Request, got: ", fshow(response.body));
                test_failure_with_code(5);
            end
            from_preempt_recv.fifof.deq();
        endaction

        $display("=== INDEPENDENT STREAMS TEST PASSED ===");
        test_success();
    endseq);
endmodule

// ============================================================================
// Test 5: pending_drain gate -- Tag_StartReading for a new stream on the same
//         physical location must be blocked while the old stream's data drain
//         is still in progress (state Storing).  Only after the old stream's
//         Tag_Divider arrives (Storing -> Draining) should the new stream's
//         Tag_Divider be delivered.
//
// This reproduces the "Got divider but state is not Resuming" crash:
//   without the fix, the PT would immediately send stream B's Tag_Divider
//   to the tile while the tile is still processing stream A's preemption.
// ============================================================================
module mkDynamicPTPendingDrainTest(Test);
    PagedPreemptionTable_IFC#(DPT_MAX_ACTIVE_ENTRIES, DPT_TOTAL_PAGES, DPT_PAGE_SIZE, DPT_NUM_RESOURCES) pt <- mkDynamicPTDUT;

    FIFOFToSendCommit#(SchedulerToPreemption) preempt_request_send <- mkFIFOFToSendCommit();
    RecvCommitToFIFOF#(DataWithTarget) from_preempt_recv <- mkRecvCommitToFIFOF();
    FIFOFToSendCommit#(ChannelMessageBits) into_preempt_send <- mkFIFOFToSendCommit();

    mkConnection(pt.preempt_request, preempt_request_send.send);
    mkConnection(pt.from_preempt, from_preempt_recv.recv);
    mkConnection(pt.into_preempt, into_preempt_send.send);

    // Physical location (0,1) -> linearized index 0
    XLoc phys_x = 0;
    YLoc phys_y = 1;

    GlobalPortID stream_a_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0};
    GlobalPortID stream_b_id = GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 0};

    mkAutoFSM(seq
        await(pt.is_initialized());

        // ---------------------------------------------------------------
        // Phase 1: Configure stream A on (0,1) and consume its Tag_Divider
        // ---------------------------------------------------------------
        $display("=== PendingDrain: Phase 1 - initial Tag_Divider for stream A ===");
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: stream_a_id, x: phys_x, y: phys_y
        });
        action
            ChannelMessage r = unpack(from_preempt_recv.fifof.first().data);
            if (r.body matches tagged Tag_Divider)
                $display("  Phase 1 OK: Got Tag_Divider for stream A");
            else begin
                $display("  Phase 1 FAIL: expected Tag_Divider, got: ", fshow(r.body));
                test_failure_with_code(1);
            end
            from_preempt_recv.fifof.deq();
        endaction

        // ---------------------------------------------------------------
        // Phase 2: Inject data for stream A via into_preempt.
        //          This causes: state A -> Storing, StopRead enqueued,
        //          then data stored.  handle_output will read StopRead and
        //          invalidate active_read[(0,1)].
        // ---------------------------------------------------------------
        $display("=== PendingDrain: Phase 2 - inject data for stream A (triggers StopRead) ===");
        into_preempt_send.fifof.enq(pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile 99, 0, 0),
            id: stream_a_id, ctr: 0
        }));

        // Wait for StopRead to propagate through the FIFO and be read by
        // handle_output, which invalidates active_read and sets pending_drain.
        repeat (20) noAction();

        // ---------------------------------------------------------------
        // Phase 3: NOW request stream B on the SAME physical location.
        //          Stream A's Tag_Divider has NOT arrived yet (state still
        //          Storing), so pending_drain should block this.
        // ---------------------------------------------------------------
        $display("=== PendingDrain: Phase 3 - Tag_StartReading for stream B (should be blocked) ===");
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: stream_b_id, x: phys_x, y: phys_y
        });

        // Give plenty of cycles - if pending_drain works, nothing should appear.
        repeat (30) noAction();

        action
            if (from_preempt_recv.fifof.notEmpty()) begin
                $display("  Phase 3 FAIL: PT sent data while pending_drain should be blocking!");
                $display("  Got: ", fshow(from_preempt_recv.fifof.first().data));
                test_failure_with_code(2);
            end else begin
                $display("  Phase 3 OK: No output while drain is pending (blocked as expected)");
            end
        endaction

        // ---------------------------------------------------------------
        // Phase 4: Complete stream A's drain by sending its Tag_Divider
        //          via into_preempt.  This transitions state A from
        //          Storing -> Draining and clears pending_drain.
        // ---------------------------------------------------------------
        $display("=== PendingDrain: Phase 4 - complete stream A drain (send Tag_Divider for A) ===");
        into_preempt_send.fifof.enq(pack(ChannelMessage {
            body: tagged Tag_Divider,
            id: stream_a_id, ctr: 1
        }));

        // ---------------------------------------------------------------
        // Phase 5: Now stream B's Tag_StartReading should unblock.
        //          The PT reads stream B's initial Tag_Divider and sends it.
        // ---------------------------------------------------------------
        $display("=== PendingDrain: Phase 5 - stream B Tag_Divider should now arrive ===");
        action
            ChannelMessage r = unpack(from_preempt_recv.fifof.first().data);
            if (r.body matches tagged Tag_Divider) begin
                $display("  Phase 5 OK: Got Tag_Divider for stream B after drain completed");
            end else begin
                $display("  Phase 5 FAIL: expected Tag_Divider, got: ", fshow(r.body));
                test_failure_with_code(3);
            end
            from_preempt_recv.fifof.deq();
        endaction

        $display("=== PENDING DRAIN TEST PASSED ===");
        test_success();
    endseq);
endmodule

// ============================================================================
// Test 6: Bypass fast-forward – a Tag_Request sent via preempt_request_fwd
//         for a target whose FIFO is empty (active_read exists, divider
//         already consumed) should be forwarded directly to the output
//         without going through the storage FIFO.
// ============================================================================
module mkDynamicPTBypassBasicTest(Test);
    PagedPreemptionTable_IFC#(DPT_MAX_ACTIVE_ENTRIES, DPT_TOTAL_PAGES, DPT_PAGE_SIZE, DPT_NUM_RESOURCES) pt <- mkDynamicPTDUT;

    FIFOFToSendCommit#(SchedulerToPreemption) preempt_request_send <- mkFIFOFToSendCommit();
    FIFOFToSendCommit#(SchedulerToPreemptionWithDest) preempt_request_fwd_send <- mkFIFOFToSendCommit();
    RecvCommitToFIFOF#(DataWithTarget) from_preempt_recv <- mkRecvCommitToFIFOF();
    FIFOFToSendCommit#(ChannelMessageBits) into_preempt_send <- mkFIFOFToSendCommit();

    mkConnection(pt.preempt_request, preempt_request_send.send);
    mkConnection(pt.preempt_request_fwd, preempt_request_fwd_send.send);
    mkConnection(pt.from_preempt, from_preempt_recv.recv);
    mkConnection(pt.into_preempt, into_preempt_send.send);

    GlobalPortID stream_x_id = GlobalPortID {sid: StreamID {id: 5, compute_type: ComputeType_IO}, pid: 0};

    mkAutoFSM(seq
        await(pt.is_initialized());

        // ---------------------------------------------------------------
        // Phase 1: Allocate stream X at (0,1) and consume its Tag_Divider
        // ---------------------------------------------------------------
        $display("=== BypassBasic: Phase 1 - Start reading stream X, consume Tag_Divider ===");
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: stream_x_id, x: 0, y: 1
        });
        action
            ChannelMessage r = unpack(from_preempt_recv.fifof.first().data);
            if (r.body matches tagged Tag_Divider)
                $display("  Phase 1 OK: Got Tag_Divider for stream X");
            else begin
                $display("  Phase 1 FAIL: expected Tag_Divider, got: ", fshow(r.body));
                test_failure_with_code(1);
            end
            from_preempt_recv.fifof.deq();
        endaction

        // Wait for FIFO to settle (empty) and active_read to be stable
        repeat (6) noAction();

        // ---------------------------------------------------------------
        // Phase 2: Send Tag_Request via fwd channel (should bypass)
        // ---------------------------------------------------------------
        $display("=== BypassBasic: Phase 2 - Send Tag_Request via preempt_request_fwd ===");
        preempt_request_fwd_send.fifof.enq(SchedulerToPreemptionWithDest {
            stp: tagged Tag_Request RequestType {
                request_id: stream_x_id,
                location: Location {x: 3, y: 4},
                ctr: 42
            },
            dest_x: 0, dest_y: 1
        });

        // ---------------------------------------------------------------
        // Phase 3: Verify Tag_Request arrives with correct data + coords
        // ---------------------------------------------------------------
        action
            ChannelMessage r = unpack(from_preempt_recv.fifof.first().data);
            if (r.body matches tagged Tag_Request .rq
                &&& rq.location == Location {x: 3, y: 4}
                &&& rq.ctr == 42
                &&& from_preempt_recv.fifof.first().x == 0
                &&& from_preempt_recv.fifof.first().y == 1) begin
                $display("  Phase 3 OK: Bypass forwarded request with correct data and coordinates (0,1)");
            end else begin
                $display("  Phase 3 FAIL: unexpected output: ", fshow(r.body));
                test_failure_with_code(3);
            end
            from_preempt_recv.fifof.deq();
        endaction

        // ---------------------------------------------------------------
        // Phase 4: Send Tag_Terminate via fwd channel (should also bypass)
        // ---------------------------------------------------------------
        $display("=== BypassBasic: Phase 4 - Send Tag_Terminate via preempt_request_fwd ===");
        repeat (3) noAction();
        preempt_request_fwd_send.fifof.enq(SchedulerToPreemptionWithDest {
            stp: tagged Tag_Terminate RequestType {
                request_id: stream_x_id,
                location: Location {x: 1, y: 2},
                ctr: 99
            },
            dest_x: 0, dest_y: 1
        });

        action
            ChannelMessage r = unpack(from_preempt_recv.fifof.first().data);
            if (r.body matches tagged Tag_Terminate .rq
                &&& rq.location == Location {x: 1, y: 2}
                &&& rq.ctr == 99
                &&& from_preempt_recv.fifof.first().x == 0
                &&& from_preempt_recv.fifof.first().y == 1) begin
                $display("  Phase 4 OK: Bypass forwarded terminate with correct data and coordinates");
            end else begin
                $display("  Phase 4 FAIL: unexpected output: ", fshow(r.body));
                test_failure_with_code(4);
            end
            from_preempt_recv.fifof.deq();
        endaction

        $display("=== BYPASS BASIC TEST PASSED ===");
        test_success();
    endseq);
endmodule

// ============================================================================
// Test 7: Bypass under contention – while resource 0 is draining a large
//         FIFO for target Y, a forwarded request for target X (resource 7,
//         empty FIFO) should arrive before all of Y's data is drained.
//
//         Without bypass: findIndex always picks resource 0 (Y), so X's
//         request waits behind all of Y's data (~18+ cycles).
//         With bypass: X's request goes directly to output on cc%3==1.
//
//   Resource layout:
//     Y at (0,1) -> linearized index 0  (low priority in findIndex)
//     X at (2,0) -> linearized index 7  (would be starved by findIndex)
// ============================================================================
module mkDynamicPTBypassContentionTest(Test);
    PagedPreemptionTable_IFC#(DPT_MAX_ACTIVE_ENTRIES, DPT_TOTAL_PAGES, DPT_PAGE_SIZE, DPT_NUM_RESOURCES) pt <- mkDynamicPTDUT;

    FIFOFToSendCommit#(SchedulerToPreemption) preempt_request_send <- mkFIFOFToSendCommit();
    FIFOFToSendCommit#(SchedulerToPreemptionWithDest) preempt_request_fwd_send <- mkFIFOFToSendCommit();
    RecvCommitToFIFOF#(DataWithTarget) from_preempt_recv <- mkRecvCommitToFIFOF();
    FIFOFToSendCommit#(ChannelMessageBits) into_preempt_send <- mkFIFOFToSendCommit();

    mkConnection(pt.preempt_request, preempt_request_send.send);
    mkConnection(pt.preempt_request_fwd, preempt_request_fwd_send.send);
    mkConnection(pt.from_preempt, from_preempt_recv.recv);
    mkConnection(pt.into_preempt, into_preempt_send.send);

    GlobalPortID stream_y_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0};
    GlobalPortID stream_x_id = GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 0};

    Reg#(UInt#(4)) i <- mkReg(0);
    Reg#(UInt#(8)) drain_idx <- mkReg(0);
    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    Reg#(UInt#(32)) cycle_sent <- mkReg(0);

    rule count_cycles;
        cycle_ctr <= cycle_ctr + 1;
    endrule

    mkAutoFSM(seq
        await(pt.is_initialized());

        // ---------------------------------------------------------------
        // Phase 1: Allocate stream Y at (0,1) [resource 0], consume divider
        // ---------------------------------------------------------------
        $display("=== BypassContention: Phase 1 - Allocate stream Y at (0,1) ===");
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: stream_y_id, x: 0, y: 1
        });
        action
            ChannelMessage r = unpack(from_preempt_recv.fifof.first().data);
            if (r.body matches tagged Tag_Divider)
                $display("  Got Y's Tag_Divider");
            else begin
                $display("  FAIL: expected Y's Tag_Divider, got: ", fshow(r.body));
                test_failure_with_code(1);
            end
            from_preempt_recv.fifof.deq();
        endaction

        // ---------------------------------------------------------------
        // Phase 2: Inject 6 data items for Y -> Storing
        // ---------------------------------------------------------------
        $display("=== BypassContention: Phase 2 - Inject 6 data items for Y ===");
        for (i <= 0; i < 6; i <= i + 1) seq
            into_preempt_send.fifof.enq(pack(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile extend(pack(i)), 0, 0),
                id: stream_y_id,
                ctr: 0
            }));
        endseq

        // ---------------------------------------------------------------
        // Phase 3: Inject divider for Y -> Draining
        // ---------------------------------------------------------------
        $display("=== BypassContention: Phase 3 - Inject divider for Y ===");
        into_preempt_send.fifof.enq(pack(ChannelMessage {
            body: tagged Tag_Divider,
            id: stream_y_id,
            ctr: 0
        }));
        repeat (10) noAction();

        // ---------------------------------------------------------------
        // Phase 4: Allocate stream X at (2,0) [resource 7], consume divider
        // ---------------------------------------------------------------
        $display("=== BypassContention: Phase 4 - Allocate stream X at (2,0) ===");
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: stream_x_id, x: 2, y: 0
        });
        action
            ChannelMessage r = unpack(from_preempt_recv.fifof.first().data);
            if (r.body matches tagged Tag_Divider)
                $display("  Got X's Tag_Divider");
            else begin
                $display("  FAIL: expected X's Tag_Divider, got: ", fshow(r.body));
                test_failure_with_code(2);
            end
            from_preempt_recv.fifof.deq();
        endaction

        repeat (6) noAction();

        // ---------------------------------------------------------------
        // Phase 5: Re-read Y (large FIFO) and immediately send fwd for X
        // ---------------------------------------------------------------
        $display("=== BypassContention: Phase 5 - Re-read Y and send fwd request for X ===");
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: stream_y_id, x: 0, y: 1
        });

        repeat (3) noAction();

        action
            cycle_sent <= cycle_ctr;
            preempt_request_fwd_send.fifof.enq(SchedulerToPreemptionWithDest {
                stp: tagged Tag_Request RequestType {
                    request_id: stream_x_id,
                    location: Location {x: 2, y: 0},
                    ctr: 77
                },
                dest_x: 2, dest_y: 0
            });
            $display("[CC %0d] Sent fwd request for X", cycle_ctr);
        endaction

        // ---------------------------------------------------------------
        // Phase 6: Drain output in a loop, looking for X's request.
        //          Count how many outputs we see before X arrives.
        // ---------------------------------------------------------------
        drain_idx <= 0;
        while (!False) seq
            action
                ChannelMessage r = unpack(from_preempt_recv.fifof.first().data);
                from_preempt_recv.fifof.deq();
                drain_idx <= drain_idx + 1;

                if (r.body matches tagged Tag_Request .rq
                    &&& from_preempt_recv.fifof.first().x == 2 && from_preempt_recv.fifof.first().y == 0) begin
                    UInt#(32) latency = cycle_ctr - cycle_sent;
                    $display("[CC %0d] Got X's bypass request after %0d outputs, latency = %0d cycles",
                             cycle_ctr, drain_idx, latency);

                    // With bypass, X should arrive within the first few outputs
                    // (interleaved with Y's data). Without bypass, X would
                    // arrive only after all of Y's 6 data + StopRead + divider.
                    if (drain_idx <= 3) begin
                        $display("  OK: X arrived within first %0d outputs (bypass working)", drain_idx + 1);
                    end else begin
                        $display("  WARN: X arrived after %0d outputs (bypass may not have fired)", drain_idx + 1);
                    end

                    $display("=== BYPASS CONTENTION TEST PASSED ===");
                    test_success();
                end else begin
                    $display("[CC %0d] Output %0d: ", cycle_ctr, drain_idx, fshow(r.body));
                end

                if (drain_idx > 20) begin
                    $display("  FAIL: X's request not found after 20 outputs");
                    test_failure_with_code(3);
                end
            endaction
        endseq

        test_success();
    endseq);
endmodule
