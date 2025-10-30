import SerDesInstruction::*;
import ReconfigurableTileUnit::*;
import ReconfigurableMU::*;
import ReconfigurableCU::*;
import Types::*;
import Parameters::*;
import GetPut::*;
import FIFOF::*;
import DReg::*;
import StmtFSM::*;
import Vector::*;

module mkUnaryMapEncoder(Empty);
    InstructionEncoder#(ReconfigurableTileUnitConfig) encoder <- mkInstructionEncoder;

    let instr_1 = createEmptyReconfigurableTileUnitConfig(StreamID {id: 0, compute_type: ComputeType_CU});
    instr_1.mu2 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 5};
    instr_1.ready = True;
    instr_1.targets[0] = tagged Valid GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_CU}, pid: 0};

    let instr_2 = createEmptyReconfigurableTileUnitConfig(StreamID {id: 1, compute_type: ComputeType_CU});
    instr_2.cu1 = tagged Valid tagged Tag_UnaryMap UnaryMapConfig {opc: NEGATE_FP32, input_idx: 0, output_idx: 0};
    instr_2.targets[0] = tagged Valid GlobalPortID {sid: StreamID {id: 2, compute_type: ComputeType_CU}, pid: 0};

    let instr_3 = createEmptyReconfigurableTileUnitConfig(StreamID {id: 2, compute_type: ComputeType_CU});
    instr_3.mu2 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0};

    mkAutoFSM( 
        seq
            encoder.writeInstruction(instr_1);
            encoder.writeInstruction(instr_2);
            encoder.writeInstruction(instr_3);
            encoder.close();
        endseq
    );
endmodule

module mkSingleTileUnitEncoder(Empty);
    InstructionEncoder#(ReconfigurableTileUnitConfig) encoder <- mkInstructionEncoder;

    let instr_1 = createEmptyReconfigurableTileUnitConfig(StreamID {id: 0, compute_type: ComputeType_CU});
    instr_1.mu2 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 5};
    instr_1.mu3 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 1, max: 5};
    instr_1.cu4 = tagged Valid tagged Tag_BinaryMap BinaryMapConfig {opc: ADD_FP32, input_idx: cons(0, cons(1, nil)), output_idx: 0};
    instr_1.mu5 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0};
    instr_1.mu6 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 1};
    instr_1.ready = True;

    mkAutoFSM( 
        seq
            encoder.writeInstruction(instr_1);
            encoder.close();
        endseq
    );
endmodule