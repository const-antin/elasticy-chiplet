import SerDesInstruction::*;
import Types::*;
import Parameters::*;
import GetPut::*;
import FIFOF::*;
import DReg::*;
import StmtFSM::*;
import Vector::*;
import Configs::*;
import ReconfigurableScalarGroup::*;

module mkUnaryMapEncoder(Empty);
    InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;

    let instr_1_ = createEmptyReconfigurableScalarGroupConfig(StreamID {id: 0, compute_type: ComputeType_CU});
    instr_1_.mu2 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 5};
    instr_1_.ready = True;
    instr_1_.targets[0] = tagged Valid GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_CU}, pid: 0};
    let instr_1 = tagged Tag_ScalarGroup instr_1_;

    let instr_2_ = createEmptyReconfigurableScalarGroupConfig(StreamID {id: 1, compute_type: ComputeType_CU});
    instr_2_.cu1 = tagged Valid tagged Tag_UnaryMap UnaryMapConfig {opc: NEGATE_BF16, input_idx: 0, output_idx: 0};
    instr_2_.targets[0] = tagged Valid GlobalPortID {sid: StreamID {id: 2, compute_type: ComputeType_CU}, pid: 0};
    let instr_2 = tagged Tag_ScalarGroup instr_2_;

    let instr_3_ = createEmptyReconfigurableScalarGroupConfig(StreamID {id: 2, compute_type: ComputeType_CU});
    instr_3_.mu2 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0};
    let instr_3 = tagged Tag_ScalarGroup instr_3_;

    mkAutoFSM( 
        seq
            encoder.writeInstruction(instr_1);
            encoder.writeInstruction(instr_2);
            encoder.writeInstruction(instr_3);
            encoder.close();
        endseq
    );
endmodule

module mkScalarAndPMUTest(Empty);
    InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;

    let instr_1_cfg = createEmptyReconfigurableMetaGroupConfig(StreamID {id: 0, compute_type: ComputeType_MU});
    instr_1_cfg.mu1 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 4};
    // instr_1_cfg.mu2 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0};
    // instr_1_cfg.mu3 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 1, max: 16};
    instr_1_cfg.ready = True;
    instr_1_cfg.targets[0] = tagged Valid GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 0};
    let instr_1 = tagged Tag_MetaGroup instr_1_cfg;

    let instr_2_cfg = createEmptyReconfigurableScalarGroupConfig(StreamID {id: 0, compute_type: ComputeType_CU});
    instr_2_cfg.mu2 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0};
    let instr_2 = tagged Tag_ScalarGroup instr_2_cfg;

    mkAutoFSM( 
        seq
            encoder.writeInstruction(instr_1);
            encoder.writeInstruction(instr_2);
            // encoder.writeInstruction(instr_3);
            encoder.close();
        endseq
    );
endmodule

module mkSingleScalarGroupEncoder(Empty);
    InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;

    let instr_1_cfg = createEmptyReconfigurableScalarGroupConfig(StreamID {id: 0, compute_type: ComputeType_CU});
    instr_1_cfg.mu2 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 5};
    instr_1_cfg.mu3 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 1, max: 5};
    instr_1_cfg.cu4 = tagged Valid tagged Tag_BinaryMap BinaryMapConfig {opc: ADD_BF16, input_idx: cons(0, cons(1, nil)), output_idx: 0};
    instr_1_cfg.mu5 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0};
    instr_1_cfg.mu6 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 1};
    instr_1_cfg.ready = True;

    let instr_1 = tagged Tag_ScalarGroup instr_1_cfg;

    mkAutoFSM( 
        seq
            encoder.writeInstruction(instr_1);
            encoder.close();
        endseq
    );
endmodule

module mkScalarAndMetaAndPMUEncoder(Empty);
    InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;

    let instr_1_cfg = createEmptyReconfigurableMetaGroupConfig(StreamID {id: 0, compute_type: ComputeType_MU});
    instr_1_cfg.mu2 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 3};
    instr_1_cfg.ready = True;
    instr_1_cfg.targets[0] = tagged Valid GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0};
    let instr_1 = tagged Tag_MetaGroup instr_1_cfg;

    let instr_2_cfg = createEmptyReconfigurableMemoryGroupConfig(StreamID {id: 0, compute_type: ComputeType_PMU});
    instr_2_cfg.memu1 = tagged Valid tagged Tag_Bufferize BufferizeConfig {rank: 1, data_input_idx: 0, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, prevLocation: tagged Invalid};
    instr_2_cfg.targets[0] = tagged Valid GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 0};
    instr_2_cfg.targets[1] = tagged Valid GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 1};
    let instr_2 = tagged Tag_MemoryGroup instr_2_cfg;

    let instr_3_cfg = createEmptyReconfigurableMetaGroupConfig(StreamID {id: 1, compute_type: ComputeType_MU});
    instr_3_cfg.mu1 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0};
    instr_3_cfg.mu2 = tagged Valid tagged Tag_RepeatStatic RepeatStaticConfig {input_idx: 1, output_idx: 1, num_repeats: 2};
    instr_3_cfg.mu3 = tagged Valid tagged Tag_Broadcast BroadcastConfig {input_idx: 0, output_idx: cons(tagged Valid 2, cons(tagged Valid 3, cons(tagged Invalid, cons(tagged Invalid, nil))))};
    instr_3_cfg.mu4 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 2};
    instr_3_cfg.targets[1] = tagged Valid GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 1};
    let instr_3 = tagged Tag_MetaGroup instr_3_cfg;

    mkAutoFSM( 
        seq
            encoder.writeInstruction(instr_1);
            encoder.writeInstruction(instr_2);
            encoder.writeInstruction(instr_3);
            encoder.close();
        endseq
    );
endmodule