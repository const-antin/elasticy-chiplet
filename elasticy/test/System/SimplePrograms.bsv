import SerDesInstruction::*;
import Types::*;
import Parameters::*;
import GetPut::*;
import FIFOF::*;
import DReg::*;
import StmtFSM::*;
import Vector::*;
import Configs::*;
import Reconfigurable_Any::*;
import TestBase::*;

module mkSimpleProgramEncoder(Test);
    InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;

    // Meta group 1: two counters (0-5) enqueuing into port 0 and port 1
    let meta_group_1_cfg = createEmptyReconfigurableMETA_CHAIN_3_Config(StreamID {id: 0, compute_type: ComputeType_MU});
    meta_group_1_cfg.mu1 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 5};
    meta_group_1_cfg.mu2 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 1, max: 5};
    meta_group_1_cfg.mu3 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 2, max: 5};
    meta_group_1_cfg.ready = True;
    meta_group_1_cfg.targets[0] = tagged Valid GlobalPortID { sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 0 };
    meta_group_1_cfg.targets[1] = tagged Valid GlobalPortID { sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 1 };
    meta_group_1_cfg.targets[2] = tagged Valid GlobalPortID { sid: StreamID {id: 1, compute_type: ComputeType_CU}, pid: 2 };
    AnyGroupConfig meta_group_1 = tagged Tag_META_CHAIN_3 meta_group_1_cfg;

    // let meta_group_2_cfg = createEmptyReconfigurableMETA_CHAIN_3_Config(StreamID {id: 1, compute_type: ComputeType_MU});
    // meta_group_2_cfg.ready = False;
    // meta_group_2_cfg.targets[0] = tagged Valid GlobalPortID { sid: StreamID {id: 2, compute_type: ComputeType_MU}, pid: 0 };
    // meta_group_2_cfg.targets[1] = tagged Valid GlobalPortID { sid: StreamID {id: 2, compute_type: ComputeType_MU}, pid: 1 };
    // AnyGroupConfig meta_group_2 = tagged Tag_META_CHAIN_3 meta_group_2_cfg;

    // // Compute unit: binarymap addition taking inputs from port 0 and port 1
    let compute_unit_cfg = createEmptyReconfigurableCOMPUTE_DIRECT_Config(StreamID {id: 0, compute_type: ComputeType_CU});
    Vector#(2, UInt#(TLog#(NUM_PORTS))) input_idx_vec = update(update(replicate(0), 0, 0), 1, 1);
    compute_unit_cfg.cu1 = tagged Valid tagged Tag_BinaryMap BinaryMapConfig {
        opc: ADD_BF16,
        input_idx: input_idx_vec,
        output_idx: 0
    };
    compute_unit_cfg.targets[0] = tagged Valid GlobalPortID { sid: StreamID {id: 1, compute_type: ComputeType_CU}, pid: 0 };
    AnyGroupConfig compute_unit = tagged Tag_COMPUTE_DIRECT compute_unit_cfg;

    let compute_unit_2_cfg = createEmptyReconfigurableCOMPUTE_DIRECT_Config(StreamID {id: 1, compute_type: ComputeType_CU});
    Vector#(2, UInt#(TLog#(NUM_PORTS))) input_idx_vec_2 = update(update(replicate(0), 0, 0), 1, 2);
    compute_unit_2_cfg.cu1 = tagged Valid tagged Tag_BinaryMap BinaryMapConfig {
        opc: ADD_BF16,
        input_idx: input_idx_vec_2,
        output_idx: 0
    };
    compute_unit_2_cfg.targets[0] = tagged Valid GlobalPortID { sid: StreamID {id: 2, compute_type: ComputeType_CU}, pid: 0 };
    AnyGroupConfig compute_unit_2 = tagged Tag_COMPUTE_DIRECT compute_unit_2_cfg;

    let compute_unit_3_cfg = createEmptyReconfigurableCOMPUTE_DIRECT_Config(StreamID {id: 2, compute_type: ComputeType_CU});
    compute_unit_3_cfg.cu1 = tagged Valid tagged Tag_UnaryMap UnaryMapConfig {opc: NEGATE_BF16, input_idx: 0, output_idx: 0, constant: 0 };
    compute_unit_3_cfg.targets[0] = tagged Valid GlobalPortID { sid: StreamID {id: 2, compute_type: ComputeType_MU}, pid: 0 };
    AnyGroupConfig compute_unit_3 = tagged Tag_COMPUTE_DIRECT compute_unit_3_cfg;

    // Meta group 2: printer (reads from port 0)
    let meta_group_3_cfg = createEmptyReconfigurableMETA_CHAIN_3_Config(StreamID {id: 2, compute_type: ComputeType_MU});
    meta_group_3_cfg.mu1 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0};
    meta_group_3_cfg.mu2 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 1};
    meta_group_3_cfg.mu3 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 2};
    meta_group_3_cfg.ready = False;
    AnyGroupConfig meta_group_3 = tagged Tag_META_CHAIN_3 meta_group_3_cfg;

    mkAutoFSM(
        seq
            // Program order doesn't matter; all configs are applied before start
            encoder.writeInstruction(meta_group_1);
            // encoder.writeInstruction(meta_group_2);
            encoder.writeInstruction(compute_unit);
            encoder.writeInstruction(compute_unit_2);
            encoder.writeInstruction(compute_unit_3);
            encoder.writeInstruction(meta_group_3);
            encoder.close();
            test_success();
        endseq
    );
endmodule

// module mkDoubleMatmulEncoder (Empty);
//     InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;

//     let triplegen_cfg = createEmptyReconfigurableMETA_CHAIN_3_Config(StreamID {id: 0, compute_type: ComputeType_MU});
//     triplegen_cfg.mu1 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 1};
//     triplegen_cfg.mu2 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 1, max: 1};
//     triplegen_cfg.mu3 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 2, max: 1};
//     triplegen_cfg.ready = True;
//     triplegen_cfg.targets[0] = tagged Valid GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MMU}, pid: 0};
//     triplegen_cfg.targets[1] = tagged Valid GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MMU}, pid: 1};
//     triplegen_cfg.targets[2] = tagged Valid GlobalPortID {sid: StreamID {id: 2, compute_type: ComputeType_MMU}, pid: 2};
//     let triplegen = tagged Tag_META_CHAIN_3 triplegen_cfg;

//     let mmu1_cfg = createEmptyReconfigurableMATMUL_0PRE_0POST_Config(StreamID {id: 1, compute_type: ComputeType_MMU});
//     mmu1_cfg.mmu1 = tagged Valid BinaryMapConfig {opc: MATMUL_BF16, input_idx: cons(0, cons(1, nil)), output_idx: 0};
//     mmu1_cfg.targets[0] = tagged Valid GlobalPortID {sid: StreamID {id: 2, compute_type: ComputeType_MMU}, pid: 0};
//     let mmu1 = tagged Tag_MATMUL_0PRE_0POST mmu1_cfg;

//     let mmu2_cfg = createEmptyReconfigurableMATMUL_0PRE_0POST_Config(StreamID {id: 2, compute_type: ComputeType_MMU});
//     mmu2_cfg.mmu1 = tagged Valid BinaryMapConfig {opc: MATMUL_BF16, input_idx: cons(0, cons(2, nil)), output_idx: 0};
//     mmu2_cfg.targets[0] = tagged Valid GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 0};
//     let mmu2 = tagged Tag_MATMUL_0PRE_0POST mmu2_cfg;

//     let printer_cfg = createEmptyReconfigurableMETA_CHAIN_3_Config(StreamID {id: 1, compute_type: ComputeType_MU});
//     printer_cfg.mu1 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0};
//     // printer_cfg.mu2 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 1};
//     let printer = tagged Tag_META_CHAIN_3 printer_cfg;
    
//     mkAutoFSM(
//         seq
//             encoder.writeInstruction(triplegen);
//             encoder.writeInstruction(mmu1);
//             encoder.writeInstruction(mmu2);
//             encoder.writeInstruction(printer);
//             encoder.close();
//         endseq
//     );

// endmodule 

// module mkPMUTest (Empty); 
//     InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;

//     let generator_cfg = createEmptyReconfigurableMETA_CHAIN_3_Config(StreamID {id: 0, compute_type: ComputeType_MU});
//     generator_cfg.mu1 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 2};
//     generator_cfg.ready = True;
//     generator_cfg.targets[0] = tagged Valid GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0};
//     let generator = tagged Tag_META_CHAIN_3 generator_cfg;

//     let pmu_cfg = createEmptyReconfigurablePMU_3META_COMPUTE_Config(StreamID {id: 0, compute_type: ComputeType_PMU});
//     pmu_cfg.pmu1 = tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0,passthrough: False, rank: 1, data_input_idx: 0, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, prevLocation: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False};
//     pmu_cfg.targets[0] = tagged Valid GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 0};
//     pmu_cfg.targets[1] = tagged Valid GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 1};
//     let pmu = tagged Tag_PMU_3META_COMPUTE pmu_cfg;

//     let printer_cfg = createEmptyReconfigurableMETA_CHAIN_3_Config(StreamID {id: 1, compute_type: ComputeType_MU});
//     printer_cfg.mu1 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0};
//     let printer = tagged Tag_META_CHAIN_3 printer_cfg;
    
//     mkAutoFSM(
//         seq
//             encoder.writeInstruction(generator);
//             encoder.writeInstruction(pmu);
//             encoder.writeInstruction(printer);
//             encoder.close();
//         endseq
//     );

// endmodule

// module mkUnaryMapEncoder(Empty);
//     InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
// 
//     // Instruction 1: Counter as the input (cu1), outputting to id 1
//     let instr_1_cfg = createEmptyReconfigurableCOMPUTE_DIRECT_Config(StreamID {id: 0, compute_type: ComputeType_CU});
//     instr_1_cfg.cu1 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 5};
//     instr_1_cfg.ready = True;
//     instr_1_cfg.targets[0] = tagged Valid GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_CU}, pid: 0};
//     let instr_1 = tagged Tag_COMPUTE_DIRECT instr_1_cfg;
// 
//     // Instruction 2: UnaryMap on cu1, getting input from id 0, outputting to id 2
//     let instr_2_cfg = createEmptyReconfigurableCOMPUTE_DIRECT_Config(StreamID {id: 1, compute_type: ComputeType_CU});
//     instr_2_cfg.cu1 = tagged Valid tagged Tag_UnaryMap UnaryMapConfig {opc: NEGATE_BF16, input_idx: 0, output_idx: 0, constant: 0 };
//     instr_2_cfg.targets[0] = tagged Valid GlobalPortID {sid: StreamID {id: 2, compute_type: ComputeType_CU}, pid: 0};
//     let instr_2 = tagged Tag_COMPUTE_DIRECT instr_2_cfg;
// 
//     // Instruction 3: Printer on cu1, input from id 1
//     let instr_3_cfg = createEmptyReconfigurableCOMPUTE_DIRECT_Config(StreamID {id: 2, compute_type: ComputeType_CU});
//     instr_3_cfg.cu1 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0};
//     let instr_3 = tagged Tag_COMPUTE_DIRECT instr_3_cfg;
// 
//     mkAutoFSM( 
//         seq
//             encoder.writeInstruction(instr_1);
//             encoder.writeInstruction(instr_2);
//             encoder.writeInstruction(instr_3);
//             encoder.close();
//         endseq
//     );
// endmodule
// 
// module mkScalarAndPMUTest(Empty);
//     InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
// 
//     let instr_1_cfg = createEmptyReconfigurableMetaGroupConfig(StreamID {id: 0, compute_type: ComputeType_MU});
//     instr_1_cfg.mu1 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 4};
//     // instr_1_cfg.mu2 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0};
//     // instr_1_cfg.mu3 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 1, max: 16};
//     instr_1_cfg.ready = True;
//     instr_1_cfg.targets[0] = tagged Valid GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 0};
//     let instr_1 = tagged Tag_MetaGroup instr_1_cfg;
// 
//     let instr_2_cfg = createEmptyReconfigurableScalarGroupConfig(StreamID {id: 0, compute_type: ComputeType_CU});
//     instr_2_cfg.mu2 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0};
//     let instr_2 = tagged Tag_ScalarGroup instr_2_cfg;
// 
//     mkAutoFSM( 
//         seq
//             encoder.writeInstruction(instr_1);
//             encoder.writeInstruction(instr_2);
//             // encoder.writeInstruction(instr_3);
//             encoder.close();
//         endseq
//     );
// endmodule
// 
// module mkSingleScalarGroupEncoder(Empty);
//     InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
// 
//     let instr_1_cfg = createEmptyReconfigurableScalarGroupConfig(StreamID {id: 0, compute_type: ComputeType_CU});
//     instr_1_cfg.mu2 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 5};
//     instr_1_cfg.mu3 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 1, max: 5};
//     instr_1_cfg.cu4 = tagged Valid tagged Tag_BinaryMap BinaryMapConfig {opc: ADD_BF16, input_idx: cons(0, cons(1, nil)), output_idx: 0};
//     instr_1_cfg.mu5 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0};
//     instr_1_cfg.mu6 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 1};
//     instr_1_cfg.ready = True;
// 
//     let instr_1 = tagged Tag_ScalarGroup instr_1_cfg;
// 
//     mkAutoFSM( 
//         seq
//             encoder.writeInstruction(instr_1);
//             encoder.close();
//         endseq
//     );
// endmodule
// 
// module mkScalarAndMetaAndPMUEncoder(Empty);
//     InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
// 
//     let instr_1_cfg = createEmptyReconfigurableMetaGroupConfig(StreamID {id: 0, compute_type: ComputeType_MU});
//     instr_1_cfg.mu2 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 3};
//     instr_1_cfg.ready = True;
//     instr_1_cfg.targets[0] = tagged Valid GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0};
//     let instr_1 = tagged Tag_MetaGroup instr_1_cfg;
// 
//     let instr_2_cfg = createEmptyReconfigurableMemoryGroupConfig(StreamID {id: 0, compute_type: ComputeType_PMU});
//     instr_2_cfg.memu1 = tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0,passthrough: False, rank: 1, data_input_idx: 0, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, prevLocation: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False};
//     instr_2_cfg.targets[0] = tagged Valid GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 0};
//     instr_2_cfg.targets[1] = tagged Valid GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 1};
//     let instr_2 = tagged Tag_MemoryGroup instr_2_cfg;
// 
//     let instr_3_cfg = createEmptyReconfigurableMetaGroupConfig(StreamID {id: 1, compute_type: ComputeType_MU});
//     instr_3_cfg.mu1 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0};
//     instr_3_cfg.mu2 = tagged Valid tagged Tag_RepeatStatic RepeatStaticConfig {input_idx: 1, output_idx: 1, num_repeats: 2};
//     instr_3_cfg.mu3 = tagged Valid tagged Tag_Broadcast BroadcastConfig {input_idx: 0, output_idx: cons(tagged Valid 2, cons(tagged Valid 3, cons(tagged Invalid, cons(tagged Invalid, nil))))};
//     instr_3_cfg.mu4 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 2};
//     instr_3_cfg.targets[1] = tagged Valid GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 1};
//     let instr_3 = tagged Tag_MetaGroup instr_3_cfg;
// 
//     mkAutoFSM( 
//         seq
//             encoder.writeInstruction(instr_1);
//             encoder.writeInstruction(instr_2);
//             encoder.writeInstruction(instr_3);
//             encoder.close();
//         endseq
//     );
// endmodule