package ConcurrentRegFileOfFIFOs;

import Vector::*;
import RegFile::*;

// ============================================================================
// ConcurrentRegFileOfFIFOs
//
// Drop-in replacement for RegFileOfFIFOs that supports concurrent enq() and
// deq() in the same cycle.  The conflicting metadata in the original
// design was `counts` (RegFile) and `not_empty` (Reg), both written by enq
// and deq.  We replace them with CRegs.
//
// Scheduling:  deq fires at CReg port 0 (logically earlier),
//              enq fires at CReg port 1 (logically later).
//
// Hardware cost delta vs. RegFileOfFIFOs:
//   - `counts`: RegFile -> Vector of 2-port CRegs (~2x FFs for count bits)
//   - `not_empty`: Reg -> 2-port CReg (negligible)
//   - `storage`, `read_ptrs`, `write_ptrs` unchanged (single-writer each)
// ============================================================================

import RegFileOfFIFOs::*;

module mkConcurrentRegFileOfFIFOs(RegFileOfFIFOs#(num_fifos, fifo_depth, fifo_type))
    provisos (
        Bits#(fifo_type, fifo_type_sz),
        Add#(a__, 1, num_fifos),
        Add#(b__, 1, fifo_depth),
        Add#(c__, TLog#(num_fifos), TLog#(TMul#(num_fifos, fifo_depth))),
        Add#(d__, TLog#(TAdd#(fifo_depth, 1)), TLog#(TMul#(num_fifos, fifo_depth)))
    );

    // ------------------------------------------------------------------
    // Bulk data storage (unchanged — enq writes, first reads)
    // ------------------------------------------------------------------
    RegFile#(UInt#(TLog#(TMul#(num_fifos, fifo_depth))), fifo_type) storage <- mkRegFileFull();

    // ------------------------------------------------------------------
    // Pointers (unchanged — single writer each)
    //   read_ptrs:  only deq calls .upd()
    //   write_ptrs: only enq calls .upd()
    // ------------------------------------------------------------------
    RegFile#(UInt#(TLog#(num_fifos)), UInt#(TLog#(TAdd#(fifo_depth, 1)))) read_ptrs  <- mkRegFileFull();
    RegFile#(UInt#(TLog#(num_fifos)), UInt#(TLog#(TAdd#(fifo_depth, 1)))) write_ptrs <- mkRegFileFull();

    // ------------------------------------------------------------------
    // Shared metadata — CRegs for concurrent access
    //   Port 0 = deq  (logically earlier)
    //   Port 1 = enq  (logically later, sees deq's changes)
    // ------------------------------------------------------------------
    Vector#(num_fifos, Array#(Reg#(UInt#(TLog#(TAdd#(fifo_depth, 1)))))) counts <- replicateM(mkCReg(2, 0));
    Array#(Reg#(Vector#(num_fifos, Bool))) not_empty <- mkCReg(2, replicate(False));

    // ------------------------------------------------------------------
    // Helper
    // ------------------------------------------------------------------
    function UInt#(TLog#(TMul#(num_fifos, fifo_depth))) computeAddr(
        UInt#(TLog#(num_fifos)) fifo_sel,
        UInt#(TLog#(TAdd#(fifo_depth, 1))) offset);
        UInt#(TLog#(TMul#(num_fifos, fifo_depth))) base = extend(fifo_sel) * fromInteger(valueOf(fifo_depth));
        return base + extend(offset);
    endfunction

    // ==================================================================
    // enq — CReg port 1 (later scheduling)
    // ==================================================================
    method Action enq(UInt#(TLog#(num_fifos)) fifo_sel, fifo_type token);
        let write_ptr = write_ptrs.sub(fifo_sel);
        let count     = counts[fifo_sel][1];

        storage.upd(computeAddr(fifo_sel, truncate(write_ptr)), token);

        UInt#(TLog#(TAdd#(fifo_depth, 1))) next_write = write_ptr + 1;
        if (next_write == fromInteger(valueOf(fifo_depth)))
            next_write = 0;
        write_ptrs.upd(fifo_sel, next_write);

        counts[fifo_sel][1] <= count + 1;

        let new_ne = not_empty[1];
        new_ne[fifo_sel] = True;
        not_empty[1] <= new_ne;
    endmethod

    // ==================================================================
    // deq — CReg port 0 (earlier scheduling)
    // ==================================================================
    method Action deq(UInt#(TLog#(num_fifos)) fifo_sel);
        let read_ptr = read_ptrs.sub(fifo_sel);
        let count    = counts[fifo_sel][0];

        UInt#(TLog#(TAdd#(fifo_depth, 1))) next_read = read_ptr + 1;
        if (next_read == fromInteger(valueOf(fifo_depth)))
            next_read = 0;
        read_ptrs.upd(fifo_sel, next_read);

        let next_count = count - 1;
        counts[fifo_sel][0] <= next_count;

        let new_ne = not_empty[0];
        new_ne[fifo_sel] = (next_count > 0);
        not_empty[0] <= new_ne;
    endmethod

    // ==================================================================
    // first — pure read, scheduling-neutral
    // ==================================================================
    method fifo_type first(UInt#(TLog#(num_fifos)) fifo_sel);
        let read_ptr = read_ptrs.sub(fifo_sel);
        return storage.sub(computeAddr(fifo_sel, truncate(read_ptr)));
    endmethod

    // ==================================================================
    // notEmpty / notEmptyVector — read at port 0 (deq's view)
    // ==================================================================
    method Bool notEmpty(UInt#(TLog#(num_fifos)) fifo_sel);
        return not_empty[0][fifo_sel];
    endmethod

    method Bit#(num_fifos) notEmptyVector();
        return pack(not_empty[0]);
    endmethod

    // ==================================================================
    // notFull — read at port 1 (sees deq's freed slots)
    // ==================================================================
    method Bool notFull(UInt#(TLog#(num_fifos)) fifo_sel);
        return counts[fifo_sel][1] < fromInteger(valueOf(fifo_depth));
    endmethod

    // ==================================================================
    // clear — port 1 (same as enq; fires only during reconfiguration)
    // ==================================================================
    method Action clear(UInt#(TLog#(num_fifos)) fifo_sel);
        read_ptrs.upd(fifo_sel, 0);
        write_ptrs.upd(fifo_sel, 0);
        counts[fifo_sel][1] <= 0;
        let new_ne = not_empty[1];
        new_ne[fifo_sel] = False;
        not_empty[1] <= new_ne;
    endmethod
endmodule

endpackage
