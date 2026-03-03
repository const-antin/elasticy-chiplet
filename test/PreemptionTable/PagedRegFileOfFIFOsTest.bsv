package PagedRegFileOfFIFOsTest;

import PagedRegFileOfFIFOs::*;
import Vector::*;
import StmtFSM::*;
import TestBase::*;

// ============================================================================
// Test 1: Basic enq/deq, notEmpty, notFull, first
// 4 FIFOs, 8 pages of size 4 = 32 total slots
// ============================================================================
(* synthesize *)
module mkPagedRegFileOfFIFOsBasicTest(Test);
    PagedRegFileOfFIFOs#(4, 8, 4, UInt#(32)) pf <- mkPagedRegFileOfFIFOs();

    mkAutoFSM(seq
        await(pf.is_ready());
        $display("=== PagedRegFileOfFIFOs Basic Test ===");

        // Enqueue to FIFO 0
        action
            pf.enq(0, 100);
            $display("  Enqueued 100 to FIFO 0");
        endaction

        // Check notEmpty
        action
            if (!pf.notEmpty(0)) begin
                $display("FAIL: FIFO 0 should be notEmpty after enq");
                test_failure_with_code(1);
            end
            $display("  FIFO 0 notEmpty: %0d (expect 1)", pf.notEmpty(0));
        endaction

        // Check first
        action
            let val = pf.first(0);
            if (val != 100) begin
                $display("FAIL: first(0) = %0d, expected 100", val);
                test_failure_with_code(2);
            end
            $display("  first(0) = %0d (expect 100)", val);
        endaction

        // Dequeue
        action
            let val = pf.first(0);
            pf.deq(0);
            $display("  Dequeued %0d from FIFO 0", val);
        endaction

        // After deq, should be empty
        action
            if (pf.notEmpty(0)) begin
                $display("FAIL: FIFO 0 should be empty after deq");
                test_failure_with_code(3);
            end
            $display("  FIFO 0 notEmpty: %0d (expect 0)", pf.notEmpty(0));
        endaction

        // Enqueue to different FIFOs
        pf.enq(1, 200);
        pf.enq(2, 300);
        pf.enq(3, 400);

        // Check isolation
        action
            let v1 = pf.first(1);
            let v2 = pf.first(2);
            let v3 = pf.first(3);
            if (v1 != 200 || v2 != 300 || v3 != 400) begin
                $display("FAIL: isolation check: first(1)=%0d first(2)=%0d first(3)=%0d", v1, v2, v3);
                test_failure_with_code(4);
            end
            $display("  first(1)=%0d first(2)=%0d first(3)=%0d (expect 200,300,400)", v1, v2, v3);
        endaction

        // Dequeue all
        action pf.deq(1); endaction
        action pf.deq(2); endaction
        action pf.deq(3); endaction

        $display("=== Basic Test PASSED ===");
        test_success();
    endseq);
endmodule

// ============================================================================
// Test 2: Page boundary crossing
// 2 FIFOs, 4 pages of size 4 = 16 total slots
// Enqueue 8 items into FIFO 0 (spans 2 pages), dequeue all in order
// ============================================================================
(* synthesize *)
module mkPagedRegFileOfFIFOsPageBoundaryTest(Test);
    PagedRegFileOfFIFOs#(2, 4, 4, UInt#(32)) pf <- mkPagedRegFileOfFIFOs();

    Reg#(UInt#(4)) i <- mkReg(0);
    Reg#(Bool) enq_done <- mkReg(False);
    Reg#(Bool) deq_done <- mkReg(False);

    mkAutoFSM(seq
        await(pf.is_ready());
        $display("=== PagedRegFileOfFIFOs Page Boundary Test ===");

        // Enqueue 8 items (page_size=4, so this spans 2 pages)
        for (i <= 0; i < 8; i <= i + 1) seq
            action
                UInt#(32) val = extend(i) * 10;
                pf.enq(0, val);
                $display("  Enqueued %0d to FIFO 0", val);
            endaction
        endseq

        // Dequeue 8 items and verify order
        for (i <= 0; i < 8; i <= i + 1) seq
            action
                let val = pf.first(0);
                UInt#(32) expected = extend(i) * 10;
                if (val != expected) begin
                    $display("FAIL: deq[%0d] = %0d, expected %0d", i, val, expected);
                    test_failure_with_code(1);
                end
                pf.deq(0);
                $display("  Dequeued %0d (expect %0d)", val, expected);
            endaction
        endseq

        // FIFO should be empty now
        action
            if (pf.notEmpty(0)) begin
                $display("FAIL: FIFO 0 should be empty after dequeuing all");
                test_failure_with_code(2);
            end
        endaction

        $display("=== Page Boundary Test PASSED ===");
        test_success();
    endseq);
endmodule

// ============================================================================
// Test 3: Exhaustion and recovery
// 2 FIFOs, 3 pages of size 4 = 12 total slots
// Fill FIFO 0 completely (3 pages = 12 items), check notFull is False,
// then dequeue some and check notFull becomes True again
// ============================================================================
(* synthesize *)
module mkPagedRegFileOfFIFOsExhaustionTest(Test);
    PagedRegFileOfFIFOs#(2, 3, 4, UInt#(32)) pf <- mkPagedRegFileOfFIFOs();

    Reg#(UInt#(4)) i <- mkReg(0);

    mkAutoFSM(seq
        await(pf.is_ready());
        $display("=== PagedRegFileOfFIFOs Exhaustion Test ===");

        // Fill FIFO 0 with 12 items (3 pages x 4 elements)
        for (i <= 0; i < 12; i <= i + 1) seq
            action
                UInt#(32) v = extend(i);
                pf.enq(0, v);
                $display("  Enqueued %0d, notFull(0)=%0d notFull(1)=%0d", i, pf.notFull(0), pf.notFull(1));
            endaction
        endseq

        // All pages exhausted - notFull should be False for both FIFOs
        action
            if (pf.notFull(0)) begin
                $display("FAIL: notFull(0) should be False after exhausting all pages");
                test_failure_with_code(1);
            end
            if (pf.notFull(1)) begin
                $display("FAIL: notFull(1) should be False (no free pages)");
                test_failure_with_code(2);
            end
            $display("  After exhaust: notFull(0)=%0d notFull(1)=%0d (expect 0,0)", pf.notFull(0), pf.notFull(1));
        endaction

        // Dequeue 4 items from FIFO 0 (frees 1 page)
        for (i <= 0; i < 4; i <= i + 1) seq
            action
                let val = pf.first(0);
                pf.deq(0);
                $display("  Dequeued %0d", val);
            endaction
        endseq

        // Now one page is free - notFull should be True again
        action
            if (!pf.notFull(0)) begin
                $display("FAIL: notFull(0) should be True after freeing a page");
                test_failure_with_code(3);
            end
            $display("  After free: notFull(0)=%0d notFull(1)=%0d", pf.notFull(0), pf.notFull(1));
        endaction

        // Can enqueue to FIFO 1 now
        action
            pf.enq(1, 999);
            $display("  Enqueued 999 to FIFO 1");
        endaction

        action
            let val = pf.first(1);
            if (val != 999) begin
                $display("FAIL: first(1) = %0d, expected 999", val);
                test_failure_with_code(4);
            end
            $display("  first(1) = %0d (expect 999)", val);
        endaction

        $display("=== Exhaustion Test PASSED ===");
        test_success();
    endseq);
endmodule

// ============================================================================
// Test 4: Clear operation
// 4 FIFOs, 8 pages of size 4 = 32 total slots
// Enqueue data, clear, verify empty, then enqueue again
// ============================================================================
(* synthesize *)
module mkPagedRegFileOfFIFOsClearTest(Test);
    PagedRegFileOfFIFOs#(4, 8, 4, UInt#(32)) pf <- mkPagedRegFileOfFIFOs();

    Reg#(UInt#(4)) i <- mkReg(0);

    mkAutoFSM(seq
        await(pf.is_ready());
        $display("=== PagedRegFileOfFIFOs Clear Test ===");

        // Enqueue 6 items to FIFO 0 (spans 2 pages)
        for (i <= 0; i < 6; i <= i + 1) seq
            action UInt#(32) v = extend(i) * 100; pf.enq(0, v); endaction
        endseq

        action
            $display("  FIFO 0 notEmpty before clear: %0d (expect 1)", pf.notEmpty(0));
            if (!pf.notEmpty(0)) begin
                $display("FAIL: should be notEmpty before clear");
                test_failure_with_code(1);
            end
        endaction

        // Clear FIFO 0
        pf.clear(0);

        // Immediately after clear, FIFO should appear empty
        action
            if (pf.notEmpty(0)) begin
                $display("FAIL: FIFO 0 should appear empty after clear");
                test_failure_with_code(2);
            end
            $display("  FIFO 0 notEmpty after clear: %0d (expect 0)", pf.notEmpty(0));
        endaction

        // Wait a few cycles for lazy page reclamation
        repeat (10) noAction;

        // Now we should be able to enqueue again
        action
            pf.enq(0, 42);
            $display("  Enqueued 42 to FIFO 0 after clear");
        endaction

        action
            let val = pf.first(0);
            if (val != 42) begin
                $display("FAIL: first(0) = %0d, expected 42", val);
                test_failure_with_code(3);
            end
            pf.deq(0);
            $display("  first(0) = %0d (expect 42)", val);
        endaction

        $display("=== Clear Test PASSED ===");
        test_success();
    endseq);
endmodule

// ============================================================================
// Test 5: Multi-FIFO sharing
// 4 FIFOs, 6 pages of size 4 = 24 total slots
// Interleave enqueue/dequeue across FIFOs, verify data integrity
// ============================================================================
(* synthesize *)
module mkPagedRegFileOfFIFOsMultiFIFOTest(Test);
    PagedRegFileOfFIFOs#(4, 6, 4, UInt#(32)) pf <- mkPagedRegFileOfFIFOs();

    Reg#(UInt#(4)) i <- mkReg(0);

    mkAutoFSM(seq
        await(pf.is_ready());
        $display("=== PagedRegFileOfFIFOs Multi-FIFO Test ===");

        // Enqueue 5 items to each of FIFOs 0,1,2 (spans pages)
        for (i <= 0; i < 5; i <= i + 1) seq
            action UInt#(32) v = 1000 + extend(i); pf.enq(0, v); endaction
        endseq
        for (i <= 0; i < 5; i <= i + 1) seq
            action UInt#(32) v = 2000 + extend(i); pf.enq(1, v); endaction
        endseq
        for (i <= 0; i < 5; i <= i + 1) seq
            action UInt#(32) v = 3000 + extend(i); pf.enq(2, v); endaction
        endseq

        // Verify first of each
        action
            let v0 = pf.first(0);
            let v1 = pf.first(1);
            let v2 = pf.first(2);
            if (v0 != 1000) begin $display("FAIL: first(0)=%0d expect 1000", v0); test_failure_with_code(1); end
            if (v1 != 2000) begin $display("FAIL: first(1)=%0d expect 2000", v1); test_failure_with_code(2); end
            if (v2 != 3000) begin $display("FAIL: first(2)=%0d expect 3000", v2); test_failure_with_code(3); end
            $display("  first(0)=%0d first(1)=%0d first(2)=%0d", v0, v1, v2);
        endaction

        // Dequeue all from FIFO 1 and verify order
        for (i <= 0; i < 5; i <= i + 1) seq
            action
                let val = pf.first(1);
                UInt#(32) expected = 2000 + extend(i);
                if (val != expected) begin
                    $display("FAIL: FIFO1 deq[%0d]=%0d expect %0d", i, val, expected);
                    test_failure_with_code(4);
                end
                pf.deq(1);
            endaction
        endseq

        // FIFO 1 empty, FIFOs 0 and 2 still intact
        action
            if (pf.notEmpty(1)) begin $display("FAIL: FIFO 1 should be empty"); test_failure_with_code(5); end
            if (!pf.notEmpty(0)) begin $display("FAIL: FIFO 0 should be notEmpty"); test_failure_with_code(6); end
            if (!pf.notEmpty(2)) begin $display("FAIL: FIFO 2 should be notEmpty"); test_failure_with_code(7); end
        endaction

        // Dequeue all from FIFOs 0 and 2
        for (i <= 0; i < 5; i <= i + 1) seq
            action
                let val = pf.first(0);
                UInt#(32) expected = 1000 + extend(i);
                if (val != expected) begin
                    $display("FAIL: FIFO0 deq[%0d]=%0d expect %0d", i, val, expected);
                    test_failure_with_code(8);
                end
                pf.deq(0);
            endaction
        endseq
        for (i <= 0; i < 5; i <= i + 1) seq
            action
                let val = pf.first(2);
                UInt#(32) expected = 3000 + extend(i);
                if (val != expected) begin
                    $display("FAIL: FIFO2 deq[%0d]=%0d expect %0d", i, val, expected);
                    test_failure_with_code(9);
                end
                pf.deq(2);
            endaction
        endseq

        $display("=== Multi-FIFO Test PASSED ===");
        test_success();
    endseq);
endmodule

endpackage
