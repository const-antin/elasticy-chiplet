import Scheduler::*;
import Vector::*;
import FIFO::*;
import ActivityTypes::*;
import Types::*;
import Parameters::*;
import SerDesInstruction::*;
import GetPut::*;
import FIFOF::*;
import DReg::*;
import StmtFSM::*;
import TestBase::*;
import Configs::*;
import Reconfigurable_Any::*;
import SchedulerToPreemptionTypes::*;
import HandshakeTypes::*;

typedef 10 NUM_ENTRIES;

module mkEncode(Test);
    InstructionEncoder#(ReconfigurableMETA_CHAIN_3_Config) encoder <- mkInstructionEncoder;

    let instr_1 = createEmptyReconfigurableMETA_CHAIN_3_Config(StreamID {id: 0, compute_type: ComputeType_MU});
    instr_1.mu2 = tagged Valid tagged Tag_Counter CounterConfig {output_idx: 0, max: 5};
    instr_1.mu3 = tagged Valid tagged Tag_Printer PrinterConfig {input_idx: 0};
    instr_1.ready = True;

    mkAutoFSM( 
        seq
            encoder.writeInstruction(instr_1);
            encoder.close();
            test_success();
        endseq
    );
endmodule

interface SchedulerTestHelper;
    method ActionValue#(Bit#(NUM_PORTS)) configure(ReconfigurableMETA_CHAIN_3_Config s, Bit#(NUM_PORTS) blocked);
endinterface 

module mkSchedulerTestHelper(SchedulerTestHelper);
    method ActionValue#(Bit#(NUM_PORTS)) configure(ReconfigurableMETA_CHAIN_3_Config s, Bit#(NUM_PORTS) blocked);
        return 0;
    endmethod
endmodule

module mkSchedulerTest (Test); 

    FIFOF#(GlobalPortID) unblock_token_in <- mkFIFOF;
    Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) block_token_out <- replicateM(mkFIFOF);

    Vector#(NUM_ENTRIES, Reg#(NodeState)) activity_in <- replicateM(mkDReg(Tag_Idle));
    
    FIFOF#(Tuple2#(Location, RequestChannel)) request_from_ic <- mkFIFOF;
    Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) invalidate_target <- replicateM(mkFIFOF);

    function ActionValue#(Bit#(NUM_PORTS)) m_configure(SchedulerTestHelper x, ReconfigurableMETA_CHAIN_3_Config y, Bit#(NUM_PORTS) blocked) = x.configure(y, blocked);
    Vector#(NUM_ENTRIES, SchedulerTestHelper) allocate <- replicateM(mkSchedulerTestHelper);

    // mkScheduler expects 12 parameters; adding dummies/defaults for unused ones
    // Note: You may want to replace the dummy integer and ComputeType values based on your actual test intent
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemptionWithDest)) dummy_requests_to_preemption_table <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) dummy_startreading_to_preemption_table <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) dummy_invalidate_target <- replicateM(mkFIFOF);

    Integer dummy_unit_base_offset = 0;
    Integer dummy_num_resource_types = 1;
    Integer dummy_num_x_resources_total = 1;
    Integer dummy_num_x_for_this_type = 1;
    Integer dummy_unit_y_offset = 0;
    ComputeType dummy_compute_type = ComputeType_MU;

    Scheduler#(NUM_ENTRIES, NUM_ENTRIES, ReconfigurableMETA_CHAIN_3_Config) scheduler <- mkScheduler(
        unblock_token_in,                    // FIFOF#(GlobalPortID)
        activity_in,                         // Vector#(num_resources, Reg#(NodeState))
        map(m_configure, allocate),          // Vector#(num_resources, (config_type, Bit#(NUM_PORTS)) -> ActionValue#(Bit#(NUM_PORTS)))
        request_from_ic,                     // FIFOF#(Tuple2#(Location, RequestChannel))
        dummy_requests_to_preemption_table,  // Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemptionWithDest))
        dummy_startreading_to_preemption_table,  // Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption))
        dummy_invalidate_target,             // Vector#(NUM_PORTS, FIFOF#(GlobalPortID))
        dummy_unit_base_offset,              // Integer
        dummy_num_resource_types,            // Integer
        dummy_num_x_resources_total,         // Integer
        dummy_num_x_for_this_type,           // Integer
        dummy_unit_y_offset,                 // Integer
        dummy_compute_type                   // ComputeType
    );

    InstructionDecoder#(ReconfigurableMETA_CHAIN_3_Config, 512) decoder <- mkInstructionDecoder;
    mkAutoFSM( 
        seq
            $display("[WARNING: ] THIS TEST ONLY WORKS IF mkEncode RUNS BEFORE");

            while (decoder.hasMore) action 
                let instr <- decoder.readInstruction();
                scheduler.write_config(instr, False);
                $display("Programmed instruction: ", fshow(instr));
            endaction 
            scheduler.start();
            repeat(1000000) noAction;
        endseq
    );
endmodule 