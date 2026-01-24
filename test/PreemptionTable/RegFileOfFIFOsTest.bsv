package RegFileOfFIFOsTest;

import RegFileOfFIFOs::*;
import Vector::*;
import StmtFSM::*;
import TestBase::*;

// Simple test module to demonstrate usage of RegFileOfFIFOs
(* synthesize *)
module mkRegFileOfFIFOsTest (Test);
    // Create a RegFile with 4 FIFOs of depth 4, each storing UInt#(32)
    RegFileOfFIFOs#(4, 4, UInt#(32)) regfile <- mkRegFileOfFIFOs();
    
    // Create a RegFile with 8 FIFOs of depth 16, each storing Int#(16)
    RegFileOfFIFOs#(8, 16, Int#(16)) sized_regfile <- mkRegFileOfFIFOs();
    
    Reg#(UInt#(32)) cycle_count <- mkReg(0);
    
    // Increment cycle counter
    rule count_cycles;
        cycle_count <= cycle_count + 1;
    endrule
    
    // Test FSM for basic regfile operations
    Stmt test_sequence = seq
        $display("=== RegFileOfFIFOs Test Starting ===");
        
        // Test 1: Enqueue to different FIFOs
        $display("\n[Cycle %0d] Test 1: Enqueuing to FIFOs 0-3", cycle_count);
        action
            regfile.enq(0, 100);
            $display("  Enqueued 100 to FIFO 0");
        endaction
        
        action
            regfile.enq(1, 200);
            $display("  Enqueued 200 to FIFO 1");
        endaction
        
        action
            regfile.enq(2, 300);
            $display("  Enqueued 300 to FIFO 2");
        endaction
        
        action
            regfile.enq(3, 400);
            $display("  Enqueued 400 to FIFO 3");
        endaction
        
        // Test 2: Check notEmpty
        $display("\n[Cycle %0d] Test 2: Checking notEmpty status", cycle_count);
        action
            $display("  FIFO 0 notEmpty: %0d", regfile.notEmpty(0));
            $display("  FIFO 1 notEmpty: %0d", regfile.notEmpty(1));
            $display("  FIFO 2 notEmpty: %0d", regfile.notEmpty(2));
            $display("  FIFO 3 notEmpty: %0d", regfile.notEmpty(3));
        endaction
        
        // Test 3: Read and dequeue from FIFOs
        $display("\n[Cycle %0d] Test 3: Reading and dequeuing", cycle_count);
        action
            UInt#(32) val = regfile.first(0);
            regfile.deq(0);
            $display("  Dequeued %0d from FIFO 0", val);
        endaction
        
        action
            UInt#(32) val = regfile.first(2);
            regfile.deq(2);
            $display("  Dequeued %0d from FIFO 2", val);
        endaction
        
        // Test 4: Enqueue multiple values to same FIFO
        $display("\n[Cycle %0d] Test 4: Multiple enqueues to FIFO 1", cycle_count);
        action
            regfile.enq(1, 201);
            $display("  Enqueued 201 to FIFO 1");
        endaction
        
        action
            UInt#(32) val = regfile.first(1);
            regfile.deq(1);
            $display("  Dequeued %0d from FIFO 1 (should be 200)", val);
        endaction
        
        action
            UInt#(32) val = regfile.first(1);
            regfile.deq(1);
            $display("  Dequeued %0d from FIFO 1 (should be 201)", val);
        endaction
        
        // Test 5: Test sized regfile
        $display("\n[Cycle %0d] Test 5: Testing sized regfile", cycle_count);
        action
            sized_regfile.enq(0, -100);
            $display("  Enqueued -100 to sized_regfile FIFO 0");
        endaction
        
        action
            sized_regfile.enq(7, -700);
            $display("  Enqueued -700 to sized_regfile FIFO 7");
        endaction
        
        action
            Int#(16) val0 = sized_regfile.first(0);
            $display("  First of sized_regfile FIFO 0: %0d", val0);
            sized_regfile.deq(0);
        endaction
        
        action
            Int#(16) val7 = sized_regfile.first(7);
            $display("  First of sized_regfile FIFO 7: %0d", val7);
            sized_regfile.deq(7);
        endaction
        
        // Test 6: Clear operation
        $display("\n[Cycle %0d] Test 6: Testing clear", cycle_count);
        action
            regfile.enq(3, 401);
            $display("  Enqueued 401 to FIFO 3");
        endaction
        
        action
            regfile.enq(3, 402);
            $display("  Enqueued 402 to FIFO 3");
        endaction
        
        action
            $display("  FIFO 3 notEmpty before clear: %0d", regfile.notEmpty(3));
            regfile.clear(3);
            $display("  FIFO 3 notEmpty after clear: %0d", regfile.notEmpty(3));
        endaction
        
        $display("\n=== RegFileOfFIFOs Test Complete ===");
        test_success();
    endseq;
    
    mkAutoFSM(test_sequence);
endmodule

endpackage

