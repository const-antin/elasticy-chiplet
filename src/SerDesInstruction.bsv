package SerDesInstruction;
import StmtFSM::*;
import RegFile::*;

// Module to encode and write instructions to a hex file
// Parametric over bit vector width to support arbitrary length

interface InstructionEncoder#(numeric type n);
    // Write a bit vector instruction to the file
    method Action writeInstruction(Bit#(n) instruction);
    // Close the file (no-op in this implementation, but kept for interface compatibility)
    method Action close();
endinterface

interface InstructionDecoder#(type t, numeric type maxInstructions);
    // Read the next instruction from the file
    method ActionValue#(t) readInstruction();
    // Check if there are more instructions to read
    method Bool hasMore();
    // Close the file (no-op, kept for compatibility)
    method Action close();
endinterface

module mkInstructionEncoder(InstructionEncoder#(n));
    Reg#(Bool) initialized <- mkReg(False);
    
    // Initialize by creating an empty file
    rule initialize (!initialized);
        File fh <- $fopen("instructions.hex", "w");
        if (fh == InvalidFile) begin
            $display("ERROR: Could not create instructions.hex");
            $finish(1);
        end
        $fclose(fh);
        initialized <= True;
        $display("InstructionEncoder: Initialized instructions.hex");
    endrule
    
    // Write an instruction by opening in append mode
    method Action writeInstruction(Bit#(n) instruction) if (initialized);
        File fh <- $fopen("instructions.hex", "a");
        if (fh == InvalidFile) begin
            $display("ERROR: Could not open instructions.hex for appending");
        end else begin
            $display("Writing instruction: %h", instruction);
            $fwrite(fh, "%h\n", instruction);
            $fclose(fh);
        end
    endmethod
    
    // Close method (no-op since we open/close on each write)
    method Action close() if (initialized);
        $display("InstructionEncoder: Close called (no-op)");
    endmethod
endmodule

module mkInstructionDecoder(InstructionDecoder#(t, maxInstructions))
    provisos(Add#(a__, TLog#(maxInstructions), 32),
             Bits#(t, tSize));
    
    // Use RegFile to load instructions from hex file
    RegFile#(Bit#(TLog#(maxInstructions)), Bit#(tSize)) instructions <- mkRegFileLoad("instructions.hex", 0, fromInteger(valueOf(maxInstructions) - 1));
    
    Reg#(Bit#(32)) readIndex <- mkReg(0);
    Reg#(Bit#(32)) totalInstructions <- mkReg(fromInteger(valueOf(maxInstructions)));
    Reg#(Bool) initialized <- mkReg(False);
    
    rule initialize (!initialized);
        initialized <= True;
        $display("InstructionDecoder: Loaded instructions from instructions.hex");
    endrule
    
    // Read an instruction
    method ActionValue#(t) readInstruction() if (initialized && readIndex < totalInstructions);
        let instruction = instructions.sub(truncate(readIndex));
        $display("Read instruction[%d]: %h", readIndex, instruction);
        readIndex <= readIndex + 1;
        return unpack(instruction);
    endmethod
    
    // Check if more instructions are available
    method Bool hasMore() if (initialized);
        return readIndex < totalInstructions;
    endmethod
    
    // Close method (no-op)
    method Action close() if (initialized);
        $display("InstructionDecoder: Close called (no-op)");
    endmethod
endmodule

module mkInstructionEncoderTest(Empty);
    InstructionEncoder#(55) encoder <- mkInstructionEncoder;
    InstructionDecoder#(UInt#(55), 16) decoder <- mkInstructionDecoder;
    
    mkAutoFSM(
        seq
            // First, write some instructions
            $display("=== Writing Instructions ===");
            encoder.writeInstruction(55'h00000005);
            encoder.writeInstruction(55'h00000002);
            encoder.writeInstruction(55'h00000003);
            encoder.writeInstruction(55'h00000004);
            encoder.writeInstruction(55'h00000005);
            encoder.writeInstruction(55'h00000006);
            encoder.writeInstruction(55'h00000007);
            encoder.writeInstruction(55'h00000008);
            encoder.close();
            
            // Then read them back
            $display("=== Reading Instructions ===");
            action
                let instr <- decoder.readInstruction();
            endaction
            action
                let instr <- decoder.readInstruction();
            endaction
            action
                let instr <- decoder.readInstruction();
            endaction
            action
                let instr <- decoder.readInstruction();
            endaction
            action
                let instr <- decoder.readInstruction();
            endaction
            action
                let instr <- decoder.readInstruction();
            endaction
            action
                let instr <- decoder.readInstruction();
            endaction
            action
                let instr <- decoder.readInstruction();
            endaction
            decoder.close();
        endseq
    );
endmodule

endpackage

