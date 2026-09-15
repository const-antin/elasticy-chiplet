package SerDesInstruction;
import StmtFSM::*;
import RegFile::*;
import Vector::*;
import Types::*;
import Configs::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_SERDESINSTRUCTION 0
`define DEBUG_SERDESINSTRUCTION_DISPLAY(args) (`DEBUG_SERDESINSTRUCTION != 0 ? $display args : noAction)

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
    Reg#(Bit#(32)) instructionCount <- mkReg(0);
    
    // Initialize by creating an empty file with a placeholder for count
    rule initialize (!initialized);
        File fh <- $fopen("instructions.hex", "w");
        if (fh == InvalidFile) begin
            `DEBUG_SERDESINSTRUCTION_DISPLAY(("ERROR: Could not create instructions.hex"));
            $finish(1);
        end
        // Write placeholder for instruction count (will be updated in close())
        $fwrite(fh, "00000000\n");
        $fclose(fh);
        initialized <= True;
        `DEBUG_SERDESINSTRUCTION_DISPLAY(("InstructionEncoder: Initialized instructions.hex"));
    endrule
    
    // Write an instruction by opening in append mode
    method Action writeInstruction(t instruction) if (initialized);
        File fh <- $fopen("instructions.hex", "a");
        if (fh == InvalidFile) begin
            `DEBUG_SERDESINSTRUCTION_DISPLAY(("ERROR: Could not open instructions.hex for appending"));
        end else begin
            `DEBUG_SERDESINSTRUCTION_DISPLAY(("Writing instruction[%d]: %h", instructionCount, pack(instruction)));
            $fwrite(fh, "%h\n", pack(instruction));
            $fclose(fh);
            instructionCount <= instructionCount + 1;
        end
    endmethod
    
    // Close method - now writes the instruction count at the beginning of the file
    method Action close() if (initialized);
        // Reopen the file in write mode to update the count
        File fh <- $fopen("instructions.hex", "r+");
        if (fh == InvalidFile) begin
            `DEBUG_SERDESINSTRUCTION_DISPLAY(("ERROR: Could not reopen instructions.hex to write count"));
        end else begin
            $fwrite(fh, "%08h", instructionCount);
            $fclose(fh);
            `DEBUG_SERDESINSTRUCTION_DISPLAY(("InstructionEncoder: Wrote instruction count %d to file", instructionCount));
        end
    endmethod
endmodule

module mkInstructionDecoder(InstructionDecoder#(t, maxInstructions))
    provisos(Add#(a__, TLog#(maxInstructions), 32),
             Bits#(t, tSize),
             Add#(b__, 32, tSize));
    
    // Use RegFile to load instructions from hex file
    // Note: index 0 contains the count, instructions start at index 1
    RegFile#(Bit#(TLog#(maxInstructions)), Bit#(tSize)) instructions <- mkRegFileLoad("instructions.hex", 0, fromInteger(valueOf(maxInstructions) - 1));
    
    Reg#(Bit#(32)) readIndex <- mkReg(0);
    Reg#(Bit#(32)) totalInstructions <- mkReg(0);
    Reg#(Bool) initialized <- mkReg(False);
    
    rule initialize (!initialized);
        // Read the instruction count from the first line (index 0)
        Bit#(tSize) countBits = instructions.sub(0);
        Bit#(32) count = truncate(countBits);
        
        // Assert that the count is smaller than maxInstructions
        if (count >= fromInteger(valueOf(maxInstructions))) begin
            `DEBUG_SERDESINSTRUCTION_DISPLAY(("ERROR: Instruction count %d exceeds maxInstructions %d", count, valueOf(maxInstructions)));
            $finish(1);
        end
        
        totalInstructions <= count;
        initialized <= True;
        `DEBUG_SERDESINSTRUCTION_DISPLAY(("InstructionDecoder: Loaded %d instructions from instructions.hex (max: %d)", count, valueOf(maxInstructions)));
    endrule
    
    // Read an instruction (starting from index 1, since index 0 is the count)
    method ActionValue#(t) readInstruction() if (initialized && readIndex < totalInstructions);
        let instruction = instructions.sub(truncate(readIndex + 1));
        `DEBUG_SERDESINSTRUCTION_DISPLAY(("Read instruction[%d]: %h", readIndex, instruction));
        readIndex <= readIndex + 1;
        return unpack(instruction);
    endmethod
    
    // Check if more instructions are available
    method Bool hasMore() if (initialized);
        return readIndex < totalInstructions;
    endmethod
    
    // Close method (no-op)
    method Action close() if (initialized);
        `DEBUG_SERDESINSTRUCTION_DISPLAY(("InstructionDecoder: Close called (no-op)"));
    endmethod
endmodule

// module mkUnaryMapEncoder(Empty);
//     InstructionEncoder#(ReconfigurableScalarGroupConfig) encoder <- mkInstructionEncoder;

//     let instr_1 = createEmptyReconfigurableScalarGroupConfig(StreamID {id: 0, compute_type: ComputeType_CU});
//     instr_1.mu2 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 5};
//     instr_1.ready = True;
//     instr_1.targets[0] = tagged Valid GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_CU}, pid: 0};

//     let instr_2 = createEmptyReconfigurableScalarGroupConfig(StreamID {id: 1, compute_type: ComputeType_CU});
//     instr_2.cu1 = tagged Valid tagged Tag_UnaryMap UnaryMapConfig {opc: NEGATE_BF16, input_idx: 0, output_idx: 0};
//     instr_2.targets[0] = tagged Valid GlobalPortID {sid: StreamID {id: 2, compute_type: ComputeType_CU}, pid: 0};

//     let instr_3 = createEmptyReconfigurableScalarGroupConfig(StreamID {id: 2, compute_type: ComputeType_CU});
//     instr_3.mu2 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0};

//     mkAutoFSM( 
//         seq
//             encoder.writeInstruction(instr_1);
//             encoder.writeInstruction(instr_2);
//             encoder.writeInstruction(instr_3);
//             encoder.close();
//         endseq
//     );
// endmodule

// module mkTmpDecoder(Empty);
//     InstructionDecoder#(ReconfigurableScalarGroupConfig, 512) decoder <- mkInstructionDecoder;
//     mkAutoFSM( 
//         seq
//             action
//                 let instr <- decoder.readInstruction();
//                 $display("Read instruction: %0s", fshow(instr));
//             endaction
//         endseq
//     );
// endmodule

// 
// module mkInstructionEncoderTest(Empty);
//     InstructionDecoder#(AnyReconfigurableConfig, 512) decoder <- mkInstructionDecoder;
// 
//     mkAutoFSM( 
//         seq
//             // Then read them back
//             $display("=== Reading Instructions ===");
//             action
//                 let instr <- decoder.readInstruction();
//                 $display("Read instruction: %0s", fshow(instr));
//             endaction
//             action
//                 let instr <- decoder.readInstruction();
//             endaction
//             action
//                 let instr <- decoder.readInstruction();
//             endaction
//             action
//                 let instr <- decoder.readInstruction();
//             endaction
//             action
//                 let instr <- decoder.readInstruction();
//             endaction
//             action
//                 let instr <- decoder.readInstruction();
//             endaction
//             action
//                 let instr <- decoder.readInstruction();
//             endaction
//             action
//                 let instr <- decoder.readInstruction();
//             endaction
//             decoder.close();
//         endseq
//     );
// endmodule

endpackage
