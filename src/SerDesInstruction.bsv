package SerDesInstruction;
import StmtFSM::*;
import RegFile::*;
<<<<<<< HEAD
import Vector::*;
import Types::*;
import Reconfigurable_Any::*;
=======
import ReconfigurableTileUnit::*;
import ReconfigurableCU::*;
import ReconfigurableMU::*;
import Vector::*;
import Types::*;
>>>>>>> dc239425e3b7e6be73d8ff3ec6c4d8ae7d400587

// Module to encode and write instructions to a hex file
// Parametric over bit vector width to support arbitrary length

interface InstructionEncoder#(type t);
    // Write a bit vector instruction to the file
    method Action writeInstruction(t instruction);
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

module mkInstructionEncoder(InstructionEncoder#(t)) provisos(Bits#(t, tSize));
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
    method Action writeInstruction(t instruction) if (initialized);
        File fh <- $fopen("instructions.hex", "a");
        if (fh == InvalidFile) begin
            $display("ERROR: Could not open instructions.hex for appending");
        end else begin
            $display("Writing instruction: %h", pack(instruction));
<<<<<<< HEAD
            $fwrite(fh, "%h\n", pack(instruction));
=======
            $fwrite(fh, "%h\n", instruction);
>>>>>>> dc239425e3b7e6be73d8ff3ec6c4d8ae7d400587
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
<<<<<<< HEAD
    InstructionDecoder#(AnyReconfigurableConfig, 512) decoder <- mkInstructionDecoder;

    mkAutoFSM( 
        seq
=======
    InstructionEncoder#(ReconfigurableTileUnitConfig) encoder <- mkInstructionEncoder;
    InstructionDecoder#(ReconfigurableTileUnitConfig, 16) decoder <- mkInstructionDecoder;

    function make_instruction(in_sid, target_sid) = ReconfigurableTileUnitConfig {
            cu1: tagged Valid 
                tagged Tag_UnaryMap UnaryMapConfig {
                    opc: NEGATE_FP32, 
                    id: 1, 
                    input_idx: 0,
                    output_idx: 0
                },
            mu2: tagged Invalid,
            mu3: tagged Invalid,
            cu4: tagged Invalid, 
            mu5: tagged Invalid,
            mu6: tagged Invalid,
            id: in_sid,
            targets: replicate(GlobalPortID{sid: target_sid, pid: 0})
        };

    mkAutoFSM( // TODO: The reader usually reads the results from the last run -- That is fine for us
        seq
            // First, write some instructions
            $display("=== Writing Instructions ===");
            encoder.writeInstruction(make_instruction(0, 0));
            encoder.writeInstruction(make_instruction(1, 1));
            encoder.writeInstruction(make_instruction(2, 2));
            encoder.writeInstruction(make_instruction(3, 3));
            encoder.writeInstruction(make_instruction(4, 4));
            encoder.writeInstruction(make_instruction(5, 5));
            encoder.writeInstruction(make_instruction(6, 6));
            encoder.writeInstruction(make_instruction(7, 7));
            encoder.close();
            
>>>>>>> dc239425e3b7e6be73d8ff3ec6c4d8ae7d400587
            // Then read them back
            $display("=== Reading Instructions ===");
            action
                let instr <- decoder.readInstruction();
<<<<<<< HEAD
                $display("Read instruction: %0s", fshow(instr));
=======
>>>>>>> dc239425e3b7e6be73d8ff3ec6c4d8ae7d400587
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

<<<<<<< HEAD
endpackage
=======
endpackage

>>>>>>> dc239425e3b7e6be73d8ff3ec6c4d8ae7d400587
