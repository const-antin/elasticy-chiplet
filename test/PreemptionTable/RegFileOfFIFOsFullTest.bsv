package RegFileOfFIFOsFullTest;

import RegFileOfFIFOs::*;
import Vector::*;
import StmtFSM::*;
import TestBase::*;

// Comprehensive test module for RegFile-based FIFOs
(* synthesize *)
module mkRegFileOfFIFOsFullTest (Test);
    // Create test instances with different configurations
    
    // Small instance: 4 FIFOs of depth 4
    RegFileOfFIFOs#(4, 4, UInt#(16)) small_fifos <- mkRegFileOfFIFOs();
    
    // Medium instance: 8 FIFOs of depth 8
    RegFileOfFIFOs#(8, 8, UInt#(32)) med_fifos <- mkRegFileOfFIFOs();
    
    // Large instance: 16 FIFOs of depth 16
    RegFileOfFIFOs#(16, 16, Int#(32)) large_fifos <- mkRegFileOfFIFOs();
    
    Reg#(UInt#(32)) cycle_count <- mkReg(0);
    Reg#(UInt#(32)) test_errors <- mkReg(0);
    
    // Increment cycle counter
    rule count_cycles;
        cycle_count <= cycle_count + 1;
    endrule
    
    // Test FSM
    Stmt test_sequence = seq
        $display("\n========================================");
        $display("RegFileOfFIFOs Comprehensive Test");
        $display("========================================\n");
        
        // =============================================
        // TEST 1: Basic enqueue and dequeue
        // =============================================
        $display("[%0d] TEST 1: Basic Enqueue/Dequeue", cycle_count);
        $display("-------------------------------------");
        
        // Fill FIFO 0
        action
            small_fifos.enq(0, 100);
            $display("  Enqueued 100 to FIFO 0");
        endaction
        
        action
            small_fifos.enq(0, 101);
            $display("  Enqueued 101 to FIFO 0");
        endaction
        
        action
            small_fifos.enq(0, 102);
            $display("  Enqueued 102 to FIFO 0");
        endaction
        
        // Verify order
        action
            UInt#(16) val = small_fifos.first(0);
            if (val != 100) begin
                $display("  ERROR: Expected 100, got %0d", val);
                test_errors <= test_errors + 1;
            end else
                $display("  ✓ First = 100 (correct)");
            small_fifos.deq(0);
        endaction
        
        action
            UInt#(16) val = small_fifos.first(0);
            if (val != 101) begin
                $display("  ERROR: Expected 101, got %0d", val);
                test_errors <= test_errors + 1;
            end else
                $display("  ✓ First = 101 (correct)");
            small_fifos.deq(0);
        endaction
        
        action
            UInt#(16) val = small_fifos.first(0);
            if (val != 102) begin
                $display("  ERROR: Expected 102, got %0d", val);
                test_errors <= test_errors + 1;
            end else
                $display("  ✓ First = 102 (correct)");
            small_fifos.deq(0);
        endaction
        
        // =============================================
        // TEST 2: Fill and drain multiple FIFOs
        // =============================================
        $display("\n[%0d] TEST 2: Multiple FIFOs", cycle_count);
        $display("-------------------------------------");
        
        // Fill FIFOs 0-3
        action
            small_fifos.enq(0, 1000);
            $display("  FIFO 0: enqueued 1000");
        endaction
        
        action
            small_fifos.enq(1, 2000);
            $display("  FIFO 1: enqueued 2000");
        endaction
        
        action
            small_fifos.enq(2, 3000);
            $display("  FIFO 2: enqueued 3000");
        endaction
        
        action
            small_fifos.enq(3, 4000);
            $display("  FIFO 3: enqueued 4000");
        endaction
        
        // Verify all are not empty
        action
            if (!small_fifos.notEmpty(0) || !small_fifos.notEmpty(1) || 
                !small_fifos.notEmpty(2) || !small_fifos.notEmpty(3)) begin
                $display("  ERROR: Some FIFOs are empty when they shouldn't be");
                test_errors <= test_errors + 1;
            end else
                $display("  ✓ All FIFOs 0-3 are not empty");
        endaction
        
        // Drain in reverse order
        action
            UInt#(16) val = small_fifos.first(3);
            small_fifos.deq(3);
            if (val == 4000)
                $display("  ✓ FIFO 3: dequeued 4000 (correct)");
            else begin
                $display("  ERROR: FIFO 3 expected 4000, got %0d", val);
                test_errors <= test_errors + 1;
            end
        endaction
        
        action
            UInt#(16) val = small_fifos.first(2);
            small_fifos.deq(2);
            if (val == 3000)
                $display("  ✓ FIFO 2: dequeued 3000 (correct)");
            else begin
                $display("  ERROR: FIFO 2 expected 3000, got %0d", val);
                test_errors <= test_errors + 1;
            end
        endaction
        
        action
            UInt#(16) val = small_fifos.first(1);
            small_fifos.deq(1);
            if (val == 2000)
                $display("  ✓ FIFO 1: dequeued 2000 (correct)");
            else begin
                $display("  ERROR: FIFO 1 expected 2000, got %0d", val);
                test_errors <= test_errors + 1;
            end
        endaction
        
        action
            UInt#(16) val = small_fifos.first(0);
            small_fifos.deq(0);
            if (val == 1000)
                $display("  ✓ FIFO 0: dequeued 1000 (correct)");
            else begin
                $display("  ERROR: FIFO 0 expected 1000, got %0d", val);
                test_errors <= test_errors + 1;
            end
        endaction
        
        // =============================================
        // TEST 3: Circular buffer behavior
        // =============================================
        $display("\n[%0d] TEST 3: Circular Buffer", cycle_count);
        $display("-------------------------------------");
        
        // Fill FIFO completely (depth 4)
        action
            small_fifos.enq(1, 10);
            $display("  Enqueued 10");
        endaction
        action
            small_fifos.enq(1, 20);
            $display("  Enqueued 20");
        endaction
        action
            small_fifos.enq(1, 30);
            $display("  Enqueued 30");
        endaction
        action
            small_fifos.enq(1, 40);
            $display("  Enqueued 40");
        endaction
        
        // Check it's full
        action
            if (small_fifos.notFull(1)) begin
                $display("  ERROR: FIFO should be full");
                test_errors <= test_errors + 1;
            end else
                $display("  ✓ FIFO is full");
        endaction
        
        // Dequeue 2 elements
        action
            UInt#(16) val = small_fifos.first(1);
            small_fifos.deq(1);
            $display("  Dequeued %0d", val);
        endaction
        action
            UInt#(16) val = small_fifos.first(1);
            small_fifos.deq(1);
            $display("  Dequeued %0d", val);
        endaction
        
        // Enqueue 2 more (tests wrap-around)
        action
            small_fifos.enq(1, 50);
            $display("  Enqueued 50");
        endaction
        action
            small_fifos.enq(1, 60);
            $display("  Enqueued 60");
        endaction
        
        // Should be full again
        action
            if (small_fifos.notFull(1)) begin
                $display("  ERROR: FIFO should be full after circular wrap");
                test_errors <= test_errors + 1;
            end else
                $display("  ✓ FIFO is full after wrap-around");
        endaction
        
        // Drain and verify order
        action
            UInt#(16) val = small_fifos.first(1);
            small_fifos.deq(1);
            if (val == 30)
                $display("  ✓ Dequeued 30 (correct)");
            else begin
                $display("  ERROR: Expected 30, got %0d", val);
                test_errors <= test_errors + 1;
            end
        endaction
        action
            UInt#(16) val = small_fifos.first(1);
            small_fifos.deq(1);
            if (val == 40)
                $display("  ✓ Dequeued 40 (correct)");
            else begin
                $display("  ERROR: Expected 40, got %0d", val);
                test_errors <= test_errors + 1;
            end
        endaction
        action
            UInt#(16) val = small_fifos.first(1);
            small_fifos.deq(1);
            if (val == 50)
                $display("  ✓ Dequeued 50 (correct)");
            else begin
                $display("  ERROR: Expected 50, got %0d", val);
                test_errors <= test_errors + 1;
            end
        endaction
        action
            UInt#(16) val = small_fifos.first(1);
            small_fifos.deq(1);
            if (val == 60)
                $display("  ✓ Dequeued 60 (correct)");
            else begin
                $display("  ERROR: Expected 60, got %0d", val);
                test_errors <= test_errors + 1;
            end
        endaction
        
        // =============================================
        // TEST 4: Clear functionality
        // =============================================
        $display("\n[%0d] TEST 4: Clear Operation", cycle_count);
        $display("-------------------------------------");
        
        // Fill FIFO
        action
            small_fifos.enq(2, 111);
            $display("  Enqueued 111");
        endaction
        action
            small_fifos.enq(2, 222);
            $display("  Enqueued 222");
        endaction
        action
            small_fifos.enq(2, 333);
            $display("  Enqueued 333");
        endaction
        
        action
            if (!small_fifos.notEmpty(2)) begin
                $display("  ERROR: FIFO should not be empty");
                test_errors <= test_errors + 1;
            end else
                $display("  ✓ FIFO is not empty before clear");
        endaction
        
        // Clear it
        action
            small_fifos.clear(2);
            $display("  Cleared FIFO 2");
        endaction
        
        // Verify it's empty
        action
            if (small_fifos.notEmpty(2)) begin
                $display("  ERROR: FIFO should be empty after clear");
                test_errors <= test_errors + 1;
            end else
                $display("  ✓ FIFO is empty after clear");
        endaction
        
        // Verify it's not full
        action
            if (!small_fifos.notFull(2)) begin
                $display("  ERROR: FIFO should not be full after clear");
                test_errors <= test_errors + 1;
            end else
                $display("  ✓ FIFO is not full after clear");
        endaction
        
        // =============================================
        // TEST 5: Medium instance test
        // =============================================
        $display("\n[%0d] TEST 5: Medium Instance (8 FIFOs)", cycle_count);
        $display("-------------------------------------");
        
        // Enqueue to all 8 FIFOs
        action
            med_fifos.enq(0, 0);
            $display("  FIFO 0: enqueued 0");
        endaction
        action
            med_fifos.enq(1, 1000);
            $display("  FIFO 1: enqueued 1000");
        endaction
        action
            med_fifos.enq(2, 2000);
            $display("  FIFO 2: enqueued 2000");
        endaction
        action
            med_fifos.enq(3, 3000);
            $display("  FIFO 3: enqueued 3000");
        endaction
        action
            med_fifos.enq(4, 4000);
            $display("  FIFO 4: enqueued 4000");
        endaction
        action
            med_fifos.enq(5, 5000);
            $display("  FIFO 5: enqueued 5000");
        endaction
        action
            med_fifos.enq(6, 6000);
            $display("  FIFO 6: enqueued 6000");
        endaction
        action
            med_fifos.enq(7, 7000);
            $display("  FIFO 7: enqueued 7000");
        endaction
        
        // Verify FIFOs 0-3 are not empty
        action
            if (med_fifos.notEmpty(0) && med_fifos.notEmpty(1) && 
                med_fifos.notEmpty(2) && med_fifos.notEmpty(3))
                $display("  ✓ FIFOs 0-3 are not empty");
            else begin
                $display("  ERROR: Some FIFOs 0-3 are empty");
                test_errors <= test_errors + 1;
            end
        endaction
        
        // Verify FIFOs 4-7 are not empty
        action
            if (med_fifos.notEmpty(4) && med_fifos.notEmpty(5) && 
                med_fifos.notEmpty(6) && med_fifos.notEmpty(7))
                $display("  ✓ FIFOs 4-7 are not empty");
            else begin
                $display("  ERROR: Some FIFOs 4-7 are empty");
                test_errors <= test_errors + 1;
            end
        endaction
        
        // Drain all
        action
            UInt#(32) val = med_fifos.first(0);
            med_fifos.deq(0);
            if (val == 0)
                $display("  ✓ FIFO 0: dequeued 0 (correct)");
            else begin
                $display("  ERROR: FIFO 0 expected 0, got %0d", val);
                test_errors <= test_errors + 1;
            end
        endaction
        action
            UInt#(32) val = med_fifos.first(1);
            med_fifos.deq(1);
            if (val == 1000)
                $display("  ✓ FIFO 1: dequeued 1000 (correct)");
            else begin
                $display("  ERROR: FIFO 1 expected 1000, got %0d", val);
                test_errors <= test_errors + 1;
            end
        endaction
        action
            UInt#(32) val = med_fifos.first(2);
            med_fifos.deq(2);
            if (val == 2000)
                $display("  ✓ FIFO 2: dequeued 2000 (correct)");
            else begin
                $display("  ERROR: FIFO 2 expected 2000, got %0d", val);
                test_errors <= test_errors + 1;
            end
        endaction
        action
            UInt#(32) val = med_fifos.first(3);
            med_fifos.deq(3);
            if (val == 3000)
                $display("  ✓ FIFO 3: dequeued 3000 (correct)");
            else begin
                $display("  ERROR: FIFO 3 expected 3000, got %0d", val);
                test_errors <= test_errors + 1;
            end
        endaction
        action
            UInt#(32) val = med_fifos.first(4);
            med_fifos.deq(4);
            if (val == 4000)
                $display("  ✓ FIFO 4: dequeued 4000 (correct)");
            else begin
                $display("  ERROR: FIFO 4 expected 4000, got %0d", val);
                test_errors <= test_errors + 1;
            end
        endaction
        action
            UInt#(32) val = med_fifos.first(5);
            med_fifos.deq(5);
            if (val == 5000)
                $display("  ✓ FIFO 5: dequeued 5000 (correct)");
            else begin
                $display("  ERROR: FIFO 5 expected 5000, got %0d", val);
                test_errors <= test_errors + 1;
            end
        endaction
        action
            UInt#(32) val = med_fifos.first(6);
            med_fifos.deq(6);
            if (val == 6000)
                $display("  ✓ FIFO 6: dequeued 6000 (correct)");
            else begin
                $display("  ERROR: FIFO 6 expected 6000, got %0d", val);
                test_errors <= test_errors + 1;
            end
        endaction
        action
            UInt#(32) val = med_fifos.first(7);
            med_fifos.deq(7);
            if (val == 7000)
                $display("  ✓ FIFO 7: dequeued 7000 (correct)");
            else begin
                $display("  ERROR: FIFO 7 expected 7000, got %0d", val);
                test_errors <= test_errors + 1;
            end
        endaction
        
        // =============================================
        // TEST 6: Large instance with signed integers
        // =============================================
        $display("\n[%0d] TEST 6: Large Instance (16 FIFOs, signed)", cycle_count);
        $display("-------------------------------------");
        
        // Test with negative and positive values
        action
            large_fifos.enq(0, -1000);
            $display("  FIFO 0: enqueued -1000");
        endaction
        
        action
            large_fifos.enq(15, 1000);
            $display("  FIFO 15: enqueued 1000");
        endaction
        
        action
            large_fifos.enq(7, 0);
            $display("  FIFO 7: enqueued 0");
        endaction
        
        action
            Int#(32) val = large_fifos.first(0);
            large_fifos.deq(0);
            if (val == -1000)
                $display("  ✓ FIFO 0: dequeued -1000 (correct)");
            else begin
                $display("  ERROR: FIFO 0 expected -1000, got %0d", val);
                test_errors <= test_errors + 1;
            end
        endaction
        
        action
            Int#(32) val = large_fifos.first(15);
            large_fifos.deq(15);
            if (val == 1000)
                $display("  ✓ FIFO 15: dequeued 1000 (correct)");
            else begin
                $display("  ERROR: FIFO 15 expected 1000, got %0d", val);
                test_errors <= test_errors + 1;
            end
        endaction
        
        action
            Int#(32) val = large_fifos.first(7);
            large_fifos.deq(7);
            if (val == 0)
                $display("  ✓ FIFO 7: dequeued 0 (correct)");
            else begin
                $display("  ERROR: FIFO 7 expected 0, got %0d", val);
                test_errors <= test_errors + 1;
            end
        endaction
        
        // =============================================
        // TEST 7: Status methods consistency
        // =============================================
        $display("\n[%0d] TEST 7: Status Methods", cycle_count);
        $display("-------------------------------------");
        
        // Empty FIFO
        action
            if (small_fifos.notEmpty(3)) begin
                $display("  ERROR: Empty FIFO reports notEmpty");
                test_errors <= test_errors + 1;
            end else
                $display("  ✓ Empty FIFO: notEmpty = False");
        endaction
        
        action
            if (!small_fifos.notFull(3)) begin
                $display("  ERROR: Empty FIFO reports full");
                test_errors <= test_errors + 1;
            end else
                $display("  ✓ Empty FIFO: notFull = True");
        endaction
        
        // Add one element
        action
            small_fifos.enq(3, 999);
            $display("  Enqueued one element");
        endaction
        
        action
            if (!small_fifos.notEmpty(3)) begin
                $display("  ERROR: Non-empty FIFO reports empty");
                test_errors <= test_errors + 1;
            end else
                $display("  ✓ Non-empty FIFO: notEmpty = True");
        endaction
        
        action
            if (!small_fifos.notFull(3)) begin
                $display("  ERROR: Non-full FIFO reports full");
                test_errors <= test_errors + 1;
            end else
                $display("  ✓ Non-full FIFO: notFull = True");
        endaction
        
        // Drain it
        action
            small_fifos.deq(3);
        endaction
        
        // =============================================
        // Final Results
        // =============================================
        action
            $display("\n========================================");
            $display("Test Complete!");
            $display("========================================");
            $display("Total Errors: %0d", test_errors);
            if (test_errors == 0)
                $display("✓ ALL TESTS PASSED!");
            else
                $display("✗ SOME TESTS FAILED");
            $display("========================================\n");
        endaction
        
        test_success();
    endseq;
    
    mkAutoFSM(test_sequence);
endmodule

endpackage

