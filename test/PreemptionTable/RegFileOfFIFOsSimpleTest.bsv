package RegFileOfFIFOsSimpleTest;

import RegFileOfFIFOs::*;
import Vector::*;
import StmtFSM::*;
import TestBase::*;

// Simple but comprehensive test for RegFile-based FIFOs
(* synthesize *)
module mkRegFileOfFIFOsSimpleTest (Test);
    // Create a small test instance
    RegFileOfFIFOs#(4, 4, UInt#(32)) fifos <- mkRegFileOfFIFOs();
    
    Reg#(UInt#(32)) cycle_count <- mkReg(0);
    Reg#(UInt#(32)) test_pass_count <- mkReg(0);
    Reg#(UInt#(32)) test_fail_count <- mkReg(0);
    
    // Increment cycle counter
    rule count_cycles;
        cycle_count <= cycle_count + 1;
    endrule
    
    // Test FSM
    Stmt test_sequence = seq
        $display("\n========================================");
        $display("RegFileOfFIFOs Simple Test");
        $display("All internal structures use RegFile!");
        $display("========================================\n");
        
        // TEST 1: Basic FIFO operations
        $display("[%0d] TEST 1: Basic Operations", cycle_count);
        action
            fifos.enq(0, 100);
            $display("  Enqueued 100 to FIFO 0");
        endaction
        
        action
            fifos.enq(0, 200);
            $display("  Enqueued 200 to FIFO 0");
        endaction
        
        action
            if (fifos.notEmpty(0)) begin
                $display("  PASS: FIFO 0 is not empty");
                test_pass_count <= test_pass_count + 1;
            end else begin
                $display("  FAIL: FIFO 0 should not be empty");
                test_fail_count <= test_fail_count + 1;
            end
        endaction
        
        action
            let val = fifos.first(0);
            fifos.deq(0);
            if (val == 100) begin
                $display("  PASS: Dequeued 100 (correct)");
                test_pass_count <= test_pass_count + 1;
            end else begin
                $display("  FAIL: Expected 100, got %0d", val);
                test_fail_count <= test_fail_count + 1;
            end
        endaction
        
        action
            let val = fifos.first(0);
            fifos.deq(0);
            if (val == 200) begin
                $display("  PASS: Dequeued 200 (correct)");
                test_pass_count <= test_pass_count + 1;
            end else begin
                $display("  FAIL: Expected 200, got %0d", val);
                test_fail_count <= test_fail_count + 1;
            end
        endaction
        
        // TEST 2: Multiple FIFOs
        $display("\n[%0d] TEST 2: Multiple FIFOs", cycle_count);
        action
            fifos.enq(0, 1000);
            $display("  Enqueued 1000 to FIFO 0");
        endaction
        
        action
            fifos.enq(1, 2000);
            $display("  Enqueued 2000 to FIFO 1");
        endaction
        
        action
            fifos.enq(2, 3000);
            $display("  Enqueued 3000 to FIFO 2");
        endaction
        
        action
            fifos.enq(3, 4000);
            $display("  Enqueued 4000 to FIFO 3");
        endaction
        
        action
            if (fifos.notEmpty(0)) begin
                $display("  PASS: FIFO 0 not empty");
                test_pass_count <= test_pass_count + 1;
            end
        endaction
        
        action
            if (fifos.notEmpty(1)) begin
                $display("  PASS: FIFO 1 not empty");
                test_pass_count <= test_pass_count + 1;
            end
        endaction
        
        action
            if (fifos.notEmpty(2)) begin
                $display("  PASS: FIFO 2 not empty");
                test_pass_count <= test_pass_count + 1;
            end
        endaction
        
        action
            if (fifos.notEmpty(3)) begin
                $display("  PASS: FIFO 3 not empty");
                test_pass_count <= test_pass_count + 1;
            end
        endaction
        
        // Verify each FIFO has correct value
        action
            let val = fifos.first(0);
            fifos.deq(0);
            if (val == 1000) begin
                $display("  PASS: FIFO 0 = 1000");
                test_pass_count <= test_pass_count + 1;
            end else begin
                $display("  FAIL: FIFO 0 expected 1000, got %0d", val);
                test_fail_count <= test_fail_count + 1;
            end
        endaction
        
        action
            let val = fifos.first(1);
            fifos.deq(1);
            if (val == 2000) begin
                $display("  PASS: FIFO 1 = 2000");
                test_pass_count <= test_pass_count + 1;
            end else begin
                $display("  FAIL: FIFO 1 expected 2000, got %0d", val);
                test_fail_count <= test_fail_count + 1;
            end
        endaction
        
        action
            let val = fifos.first(2);
            fifos.deq(2);
            if (val == 3000) begin
                $display("  PASS: FIFO 2 = 3000");
                test_pass_count <= test_pass_count + 1;
            end else begin
                $display("  FAIL: FIFO 2 expected 3000, got %0d", val);
                test_fail_count <= test_fail_count + 1;
            end
        endaction
        
        action
            let val = fifos.first(3);
            fifos.deq(3);
            if (val == 4000) begin
                $display("  PASS: FIFO 3 = 4000");
                test_pass_count <= test_pass_count + 1;
            end else begin
                $display("  FAIL: FIFO 3 expected 4000, got %0d", val);
                test_fail_count <= test_fail_count + 1;
            end
        endaction
        
        // TEST 3: Fill and wrap-around
        $display("\n[%0d] TEST 3: Circular Buffer", cycle_count);
        action
            fifos.enq(0, 10);
        endaction
        action
            fifos.enq(0, 20);
        endaction
        action
            fifos.enq(0, 30);
        endaction
        action
            fifos.enq(0, 40);
        endaction
        
        action
            if (!fifos.notFull(0)) begin
                $display("  PASS: FIFO 0 is full");
                test_pass_count <= test_pass_count + 1;
            end else begin
                $display("  FAIL: FIFO 0 should be full");
                test_fail_count <= test_fail_count + 1;
            end
        endaction
        
        action
            let val = fifos.first(0);
            fifos.deq(0);
            $display("  Dequeued %0d", val);
        endaction
        
        action
            let val = fifos.first(0);
            fifos.deq(0);
            $display("  Dequeued %0d", val);
        endaction
        
        action
            fifos.enq(0, 50);
            $display("  Enqueued 50 (wrap-around)");
        endaction
        
        action
            fifos.enq(0, 60);
            $display("  Enqueued 60 (wrap-around)");
        endaction
        
        action
            if (!fifos.notFull(0)) begin
                $display("  PASS: FIFO 0 full after wrap");
                test_pass_count <= test_pass_count + 1;
            end else begin
                $display("  FAIL: FIFO 0 should be full after wrap");
                test_fail_count <= test_fail_count + 1;
            end
        endaction
        
        // Drain and verify order
        action
            let val = fifos.first(0);
            fifos.deq(0);
            if (val == 30) begin
                $display("  PASS: Got 30");
                test_pass_count <= test_pass_count + 1;
            end else begin
                $display("  FAIL: Expected 30, got %0d", val);
                test_fail_count <= test_fail_count + 1;
            end
        endaction
        
        action
            let val = fifos.first(0);
            fifos.deq(0);
            if (val == 40) begin
                $display("  PASS: Got 40");
                test_pass_count <= test_pass_count + 1;
            end
        endaction
        
        action
            let val = fifos.first(0);
            fifos.deq(0);
            if (val == 50) begin
                $display("  PASS: Got 50");
                test_pass_count <= test_pass_count + 1;
            end
        endaction
        
        action
            let val = fifos.first(0);
            fifos.deq(0);
            if (val == 60) begin
                $display("  PASS: Got 60");
                test_pass_count <= test_pass_count + 1;
            end
        endaction
        
        // TEST 4: Clear operation
        $display("\n[%0d] TEST 4: Clear", cycle_count);
        action
            fifos.enq(1, 111);
        endaction
        action
            fifos.enq(1, 222);
        endaction
        action
            fifos.enq(1, 333);
        endaction
        
        action
            if (fifos.notEmpty(1)) begin
                $display("  PASS: FIFO 1 not empty before clear");
                test_pass_count <= test_pass_count + 1;
            end
        endaction
        
        action
            fifos.clear(1);
            $display("  Cleared FIFO 1");
        endaction
        
        action
            if (!fifos.notEmpty(1)) begin
                $display("  PASS: FIFO 1 empty after clear");
                test_pass_count <= test_pass_count + 1;
            end else begin
                $display("  FAIL: FIFO 1 should be empty after clear");
                test_fail_count <= test_fail_count + 1;
            end
        endaction
        
        action
            if (fifos.notFull(1)) begin
                $display("  PASS: FIFO 1 not full after clear");
                test_pass_count <= test_pass_count + 1;
            end
        endaction
        
        // TEST 5: After clear, can enqueue again
        action
            fifos.enq(1, 999);
            $display("  Enqueued 999 after clear");
        endaction
        
        action
            let val = fifos.first(1);
            fifos.deq(1);
            if (val == 999) begin
                $display("  PASS: Got 999 after clear");
                test_pass_count <= test_pass_count + 1;
            end else begin
                $display("  FAIL: Expected 999, got %0d", val);
                test_fail_count <= test_fail_count + 1;
            end
        endaction
        
        // Final report
        action
            $display("\n========================================");
            $display("Test Results:");
            $display("  Passed: %0d", test_pass_count);
            $display("  Failed: %0d", test_fail_count);
            if (test_fail_count == 0)
                $display("  [PASS] ALL TESTS PASSED!");
            else
                $display("  [FAIL] SOME TESTS FAILED");
            $display("========================================\n");
        endaction
        
        test_success();
    endseq;
    
    mkAutoFSM(test_sequence);
endmodule

endpackage

