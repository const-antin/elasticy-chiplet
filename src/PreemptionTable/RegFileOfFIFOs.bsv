package RegFileOfFIFOs;

import Vector::*;
import RegFile::*;

// Interface for a RegFile of FIFOs
// - num_fifos: number of FIFOs in the regfile
// - fifo_type: the data type stored in each FIFO
interface RegFileOfFIFOs#(numeric type num_fifos, numeric type fifo_depth, type fifo_type);
    // Enqueue a token into the FIFO at the specified address
    // This method can only be called for one FIFO in the same cycle
    method Action enq(UInt#(TLog#(num_fifos)) fifo_sel, fifo_type token);
    
    // Dequeue from the FIFO at the specified address
    // This method can only be called for one FIFO in the same cycle
    method Action deq(UInt#(TLog#(num_fifos)) fifo_sel);
    
    // Get the first element from the FIFO at the specified address
    // This method can only be called for one FIFO in the same cycle
    method fifo_type first(UInt#(TLog#(num_fifos)) fifo_sel);
    
    // Check if the FIFO at the specified address is not empty
    // This method can be called for multiple FIFOs in the same cycle
    method Bool notEmpty(UInt#(TLog#(num_fifos)) fifo_sel);

    // Return all not empty FIFOs as a bit vector
    method Bit#(num_fifos) notEmptyVector();
    
    // Check if the FIFO at the specified address is not full
    // This method can only be called for one FIFO in the same cycle
    method Bool notFull(UInt#(TLog#(num_fifos)) fifo_sel);
    
    // Clear the FIFO at the specified address
    // This method can be called for multiple FIFOs in the same cycle
    method Action clear(UInt#(TLog#(num_fifos)) fifo_sel);
endinterface

// Module implementation using RegFile as internal storage
// Parameters:
// - num_fifos: number of FIFOs (must be > 0)
// - fifo_depth: depth of each FIFO (must be > 0)
// - fifo_type: data type stored in each FIFO
module mkRegFileOfFIFOs(RegFileOfFIFOs#(num_fifos, fifo_depth, fifo_type))
    provisos (
        Bits#(fifo_type, fifo_type_sz),
        Add#(a__, 1, num_fifos),      // Ensure num_fifos >= 1
        Add#(b__, 1, fifo_depth),     // Ensure fifo_depth >= 1
        Add#(c__, TLog#(num_fifos), TLog#(TMul#(num_fifos, fifo_depth))),
        Add#(d__, TLog#(TAdd#(fifo_depth, 1)), TLog#(TMul#(num_fifos, fifo_depth)))
    );
    
    // RegFile for storing FIFO data
    // Address space: [0..num_fifos*fifo_depth-1]
    // Each FIFO i uses addresses [i*fifo_depth .. (i+1)*fifo_depth-1]
    RegFile#(UInt#(TLog#(TMul#(num_fifos, fifo_depth))), fifo_type) storage <- mkRegFileFull();
    
    // RegFiles for pointers and counts - one entry per FIFO
    RegFile#(UInt#(TLog#(num_fifos)), UInt#(TLog#(TAdd#(fifo_depth, 1)))) read_ptrs <- mkRegFileFull();
    RegFile#(UInt#(TLog#(num_fifos)), UInt#(TLog#(TAdd#(fifo_depth, 1)))) write_ptrs <- mkRegFileFull();
    RegFile#(UInt#(TLog#(num_fifos)), UInt#(TLog#(TAdd#(fifo_depth, 1)))) counts <- mkRegFileFull();
    Reg#(Vector#(num_fifos, Bool)) not_empty <- mkReg(replicate(False));
    
    // Helper function to compute storage address
    function UInt#(TLog#(TMul#(num_fifos, fifo_depth))) computeAddr(
        UInt#(TLog#(num_fifos)) fifo_sel, 
        UInt#(TLog#(TAdd#(fifo_depth, 1))) offset);
        
        UInt#(TLog#(TMul#(num_fifos, fifo_depth))) base = extend(fifo_sel) * fromInteger(valueOf(fifo_depth));
        UInt#(TLog#(TMul#(num_fifos, fifo_depth))) addr = base + extend(offset);
        return addr;
    endfunction
    
    method Action enq(UInt#(TLog#(num_fifos)) fifo_sel, fifo_type token);
        let write_ptr = write_ptrs.sub(fifo_sel);
        let count = counts.sub(fifo_sel);
        
        UInt#(TLog#(TMul#(num_fifos, fifo_depth))) addr = computeAddr(fifo_sel, truncate(write_ptr));
        storage.upd(addr, token);
        
        UInt#(TLog#(TAdd#(fifo_depth, 1))) next_write = write_ptr + 1;
        if (next_write == fromInteger(valueOf(fifo_depth)))
            next_write = 0;
        write_ptrs.upd(fifo_sel, next_write);
        counts.upd(fifo_sel, count + 1);
        let new_not_empty = not_empty;
        new_not_empty[fifo_sel] = True;
        not_empty <= new_not_empty;
    endmethod
    
    method Action deq(UInt#(TLog#(num_fifos)) fifo_sel);
        let read_ptr = read_ptrs.sub(fifo_sel);
        let count = counts.sub(fifo_sel);
        
        UInt#(TLog#(TAdd#(fifo_depth, 1))) next_read = read_ptr + 1;
        if (next_read == fromInteger(valueOf(fifo_depth)))
            next_read = 0;
        read_ptrs.upd(fifo_sel, next_read);
        let next_count = count - 1;
        counts.upd(fifo_sel, next_count);
        let new_not_empty = not_empty;
        new_not_empty[fifo_sel] = (next_count > 0);
        not_empty <= new_not_empty;
    endmethod
    
    method fifo_type first(UInt#(TLog#(num_fifos)) fifo_sel);
        let read_ptr = read_ptrs.sub(fifo_sel);
        UInt#(TLog#(TMul#(num_fifos, fifo_depth))) addr = computeAddr(fifo_sel, truncate(read_ptr));
        return storage.sub(addr);
    endmethod
    
    method Bool notEmpty(UInt#(TLog#(num_fifos)) fifo_sel);
        return not_empty[fifo_sel];
    endmethod

    method Bit#(num_fifos) notEmptyVector();
        return pack(not_empty);
    endmethod
    
    method Bool notFull(UInt#(TLog#(num_fifos)) fifo_sel);
        return counts.sub(fifo_sel) < fromInteger(valueOf(fifo_depth));
    endmethod
    
    method Action clear(UInt#(TLog#(num_fifos)) fifo_sel);
        read_ptrs.upd(fifo_sel, 0);
        write_ptrs.upd(fifo_sel, 0);
        counts.upd(fifo_sel, 0);
        let new_not_empty = not_empty;
        new_not_empty[fifo_sel] = False;
        not_empty <= new_not_empty;
    endmethod
endmodule

endpackage

