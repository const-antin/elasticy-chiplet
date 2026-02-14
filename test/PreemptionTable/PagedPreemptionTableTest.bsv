import PreemptionTable::*;
import PagedPreemptionTable::*;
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
// Test configuration – "fabric-like" but small
//
// Parameters:
//   num_entries  = 6   (logical FIFOs, one per stream slot)
//   total_pages  = 12  (shared page pool)
//   page_size    = 4   (elements per page)
//   num_resources = 19 (downstream port count)
//
// Total capacity = 12 * 4 = 48 elements shared across 6 FIFOs.
// After init (one Tag_Divider per entry = 6 pages used), 6 pages remain free.
// ============================================================================

typedef 6  PT_FABRIC_NUM_ENTRIES;
typedef 12 PT_FABRIC_TOTAL_PAGES;
typedef 4  PT_FABRIC_PAGE_SIZE;
typedef 19 PT_FABRIC_NUM_RESOURCES;
typedef 2  PT_MAX_STREAM_IDS_PER_TYPE;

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

function UInt#(TLog#(PT_FABRIC_NUM_ENTRIES)) idToStorageLocation(GlobalPortID x);
    UInt#(32) max_per_type = fromInteger(valueOf(PT_MAX_STREAM_IDS_PER_TYPE));
    UInt#(32) base_offset = case (x.sid.compute_type) matches
        ComputeType_IO:  return 0;
        ComputeType_CU:  return max_per_type;
        ComputeType_MU:  return 2 * max_per_type;
        ComputeType_MMU: return 3 * max_per_type;
        ComputeType_PMU: return 4 * max_per_type;
        default: return 0;
    endcase;
    return truncate(base_offset + extend(x.sid.id));
endfunction

function GlobalPortID storageLocationToId(UInt#(TLog#(PT_FABRIC_NUM_ENTRIES)) x);
    UInt#(32) loc = extend(x);
    UInt#(32) max_per_type = fromInteger(valueOf(PT_MAX_STREAM_IDS_PER_TYPE));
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

// Wrapper that instantiates the paged variant with direct pool parameters
module mkPagedPreemptionTableDUT(PagedPreemptionTable_IFC#(PT_FABRIC_NUM_ENTRIES, PT_FABRIC_TOTAL_PAGES, PT_FABRIC_PAGE_SIZE, PT_FABRIC_NUM_RESOURCES));
    PagedPreemptionTable_IFC#(PT_FABRIC_NUM_ENTRIES, PT_FABRIC_TOTAL_PAGES, PT_FABRIC_PAGE_SIZE, PT_FABRIC_NUM_RESOURCES) pt
        <- mkPagedPreemptionTable(idToStorageLocation, storageLocationToId, locationToLinear);
    return pt;
endmodule

// ============================================================================
// Test 1: Fabric test – request on empty FIFOs returns Tag_Divider
// ============================================================================
module mkPagedPreemptionTableFabricTest(Test);
    PagedPreemptionTable_IFC#(PT_FABRIC_NUM_ENTRIES, PT_FABRIC_TOTAL_PAGES, PT_FABRIC_PAGE_SIZE, PT_FABRIC_NUM_RESOURCES) preemption_table <- mkPagedPreemptionTableDUT;

    FIFOFToSendCommit#(SchedulerToPreemption) preempt_request_send <- mkFIFOFToSendCommit();
    RecvCommitToFIFOF#(DataWithTarget) from_preempt_recv <- mkRecvCommitToFIFOF();
    FIFOFToSendCommit#(ChannelMessage) into_preempt_send <- mkFIFOFToSendCommit();

    mkConnection(preemption_table.preempt_request, preempt_request_send.send);
    mkConnection(preemption_table.from_preempt, from_preempt_recv.recv);
    mkConnection(preemption_table.into_preempt, into_preempt_send.send);

    mkAutoFSM(seq
        await(preemption_table.is_initialized());

        $display("=== Test 1: Request for IO id 0 from (0,1) -> should get Tag_Divider ===");
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            x: 0, y: 1
        });
        action
            let response = from_preempt_recv.fifof.first();
            if (response.data.body matches tagged Tag_Divider) begin
                $display("Test 1 PASSED: Got Tag_Divider for empty FIFO");
            end else begin
                $display("Test 1 FAILED: Expected Tag_Divider but got: ", fshow(response.data.body));
                test_failure_with_code(1);
            end
            from_preempt_recv.fifof.deq();
        endaction

        noAction();

        $display("=== Test 2: Request from (2,0) for MU id 1 -> should get Tag_Divider ===");
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 0},
            x: 2, y: 0
        });
        action
            let response = from_preempt_recv.fifof.first();
            if (response.data.body matches tagged Tag_Divider) begin
                $display("Test 2 PASSED: Got Tag_Divider for empty FIFO");
            end else begin
                $display("Test 2 FAILED: Expected Tag_Divider but got: ", fshow(response.data.body));
                test_failure_with_code(2);
            end
            from_preempt_recv.fifof.deq();
        endaction

        $display("=== ALL FABRIC TESTS PASSED ===");
        test_success();
    endseq);
endmodule

// ============================================================================
// Test 2: Multiple reads – Tag_Request forwarding, Storing state, divider
// transitions
// ============================================================================
module mkPagedPreemptionTableMultipleReadsTest(Test);
    PagedPreemptionTable_IFC#(PT_FABRIC_NUM_ENTRIES, PT_FABRIC_TOTAL_PAGES, PT_FABRIC_PAGE_SIZE, PT_FABRIC_NUM_RESOURCES) preemption_table <- mkPagedPreemptionTableDUT;

    FIFOFToSendCommit#(SchedulerToPreemption) preempt_request_send <- mkFIFOFToSendCommit();
    RecvCommitToFIFOF#(DataWithTarget) from_preempt_recv <- mkRecvCommitToFIFOF();
    FIFOFToSendCommit#(ChannelMessage) into_preempt_send <- mkFIFOFToSendCommit();

    mkConnection(preemption_table.preempt_request, preempt_request_send.send);
    mkConnection(preemption_table.from_preempt, from_preempt_recv.recv);
    mkConnection(preemption_table.into_preempt, into_preempt_send.send);

    mkAutoFSM(seq
        await(preemption_table.is_initialized());

        $display("=== Test 1: Initial read IO id 0 -> Tag_Divider ===");
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            x: 0, y: 1
        });
        action
            let response = from_preempt_recv.fifof.first();
            if (response.data.body matches tagged Tag_Divider) begin
                $display("Test 1 PASSED");
            end else begin
                $display("Test 1 FAILED: expected Tag_Divider, got: ", fshow(response.data.body));
                test_failure_with_code(1);
            end
            from_preempt_recv.fifof.deq();
        endaction

        noAction();

        $display("=== Test 2: Initial read MU id 1 -> Tag_Divider ===");
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 0},
            x: 2, y: 0
        });
        action
            let response = from_preempt_recv.fifof.first();
            if (response.data.body matches tagged Tag_Divider) begin
                $display("Test 2 PASSED");
            end else begin
                $display("Test 2 FAILED: expected Tag_Divider, got: ", fshow(response.data.body));
                test_failure_with_code(2);
            end
            from_preempt_recv.fifof.deq();
        endaction

        $display("=== Test 3: Inject Tag_Request for IO id 0 -> should be forwarded ===");
        into_preempt_send.fifof.enq(ChannelMessage {
            body: tagged Tag_Request ChannelMessageRequestType {location: Location {x: 0, y: 1}, ctr: 0},
            id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            ctr: 1
        });
        action
            let response = from_preempt_recv.fifof.first();
            if (response.data.body matches tagged Tag_Request .rq &&& rq.location == Location {x: 0, y: 1} &&& rq.ctr == 0) begin
                $display("Test 3 PASSED");
            end else begin
                $display("Test 3 FAILED: expected Tag_Request, got: ", fshow(response.data.body));
                test_failure_with_code(3);
            end
            from_preempt_recv.fifof.deq();
        endaction

        $display("=== Test 4: Inject Tag_Data -> should NOT be forwarded (Storing) ===");
        into_preempt_send.fifof.enq(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile 0, 0, 0),
            id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            ctr: 2
        });
        repeat (10) noAction();
        action
            if (from_preempt_recv.fifof.notEmpty()) begin
                $display("Test 4 FAILED: expected no output while Storing, but got: ", fshow(from_preempt_recv.fifof.first()));
                test_failure_with_code(4);
            end else begin
                $display("Test 4 PASSED: no output while Storing");
            end
        endaction

        $display("=== Test 5: Request while Storing + inject divider -> expect DATA then DIVIDER ===");
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            x: 0, y: 1
        });

        into_preempt_send.fifof.enq(ChannelMessage {
            body: tagged Tag_Divider,
            id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            ctr: 3
        });

        action
            let response = from_preempt_recv.fifof.first();
            if (response.data.body matches tagged Tag_Data .d) begin
                $display("Test 5 step 1 PASSED: Got Tag_Data");
            end else begin
                $display("Test 5 step 1 FAILED: expected Tag_Data, got: ", fshow(response.data.body));
                test_failure_with_code(5);
            end
            from_preempt_recv.fifof.deq();
        endaction

        action
            let response = from_preempt_recv.fifof.first();
            if (response.data.body matches tagged Tag_Divider) begin
                $display("Test 5 step 2 PASSED: Got Tag_Divider");
            end else begin
                $display("Test 5 step 2 FAILED: expected Tag_Divider, got: ", fshow(response.data.body));
                test_failure_with_code(6);
            end
            from_preempt_recv.fifof.deq();
        endaction

        $display("=== Test 6: Inject Tag_Request after Draining restored -> should be forwarded ===");
        into_preempt_send.fifof.enq(ChannelMessage {
            body: tagged Tag_Request ChannelMessageRequestType {location: Location {x: 0, y: 1}, ctr: 0},
            id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            ctr: 4
        });

        action
            let response = from_preempt_recv.fifof.first();
            if (response.data.body matches tagged Tag_Request .rq &&& rq.location == Location {x: 0, y: 1} &&& rq.ctr == 0) begin
                $display("Test 6 PASSED: Got Tag_Request");
            end else begin
                $display("Test 6 FAILED: expected Tag_Request, got: ", fshow(response.data.body));
                test_failure_with_code(7);
            end
        endaction

        $display("=== ALL MULTIPLE READS TESTS PASSED ===");
        test_success();
    endseq);
endmodule

// ============================================================================
// Test 3: Page-spanning – inject enough data to span multiple pages,
// then drain everything in order.
// ============================================================================
module mkPagedPreemptionTablePageSpanTest(Test);
    PagedPreemptionTable_IFC#(PT_FABRIC_NUM_ENTRIES, PT_FABRIC_TOTAL_PAGES, PT_FABRIC_PAGE_SIZE, PT_FABRIC_NUM_RESOURCES) preemption_table <- mkPagedPreemptionTableDUT;

    FIFOFToSendCommit#(SchedulerToPreemption) preempt_request_send <- mkFIFOFToSendCommit();
    RecvCommitToFIFOF#(DataWithTarget) from_preempt_recv <- mkRecvCommitToFIFOF();
    FIFOFToSendCommit#(ChannelMessage) into_preempt_send <- mkFIFOFToSendCommit();

    mkConnection(preemption_table.preempt_request, preempt_request_send.send);
    mkConnection(preemption_table.from_preempt, from_preempt_recv.recv);
    mkConnection(preemption_table.into_preempt, into_preempt_send.send);

    Reg#(UInt#(4)) i <- mkReg(0);

    mkAutoFSM(seq
        await(preemption_table.is_initialized());

        $display("=== Page Span Test: Read initial Tag_Divider ===");
        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            x: 0, y: 1
        });
        action
            let response = from_preempt_recv.fifof.first();
            if (response.data.body matches tagged Tag_Divider) begin
                $display("  Got initial Tag_Divider (OK)");
            end else begin
                $display("  FAIL: expected initial Tag_Divider");
                test_failure_with_code(1);
            end
            from_preempt_recv.fifof.deq();
        endaction

        $display("=== Page Span Test: Injecting 6 data items ===");
        for (i <= 0; i < 6; i <= i + 1) seq
            into_preempt_send.fifof.enq(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile extend(pack(i)), 0, 0),
                id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
                ctr: 0
            });
        endseq

        $display("=== Page Span Test: Inject divider ===");
        into_preempt_send.fifof.enq(ChannelMessage {
            body: tagged Tag_Divider,
            id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            ctr: 0
        });

        repeat (5) noAction();

        preempt_request_send.fifof.enq(tagged Tag_StartReading StartReading {
            request_id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0},
            x: 0, y: 1
        });

        $display("=== Page Span Test: Expecting 6 data items in order ===");
        for (i <= 0; i < 6; i <= i + 1) seq
            action
                let response = from_preempt_recv.fifof.first();
                if (response.data.body matches tagged Tag_Data .d) begin
                    $display("  Got data item %0d (OK)", i);
                end else begin
                    $display("  FAIL at data item %0d: expected Tag_Data, got: ", i, fshow(response.data.body));
                    test_failure_with_code(2);
                end
                from_preempt_recv.fifof.deq();
            endaction
        endseq

        action
            let response = from_preempt_recv.fifof.first();
            if (response.data.body matches tagged Tag_Divider) begin
                $display("  Got final Tag_Divider (OK)");
            end else begin
                $display("  FAIL: expected Tag_Divider after data, got: ", fshow(response.data.body));
                test_failure_with_code(3);
            end
            from_preempt_recv.fifof.deq();
        endaction

        $display("=== PAGE SPAN TEST PASSED ===");
        test_success();
    endseq);
endmodule
