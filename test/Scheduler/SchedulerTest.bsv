import Scheduler::*;
import Vector::*;
import FIFO::*;
import ActivityTypes::*;
import ReconfigurableTileUnit::*;
import ReconfigurableMU::*;
import Types::*;
import Parameters::*;
import SerDesInstruction::*;
import GetPut::*;
import FIFOF::*;
import DReg::*;
import StmtFSM::*;
import TestBase::*;

typedef 10 NUM_ENTRIES;

module mkEncode(Test);
    InstructionEncoder#(ReconfigurableTileUnitConfig) encoder <- mkInstructionEncoder;

    let instr_1 = createEmptyReconfigurableTileUnitConfig(StreamID {id: 0, compute_type: ComputeType_CU});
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

module mkSchedulerTest (Test); 

    FIFOF#(StreamID) unblock_token_in <- mkFIFOF;
    let block_token_out <- mkFIFOF;

    Vector#(TMul#(NUM_PCUS, NUM_PCUS), Reg#(NodeState)) activity_in <- replicateM(mkDReg(Idle));

    function testHelperHelper(i) = mkTestHelper(activity_in[i], i % 2 == 0, i);

    Vector#(TMul#(NUM_PCUS, NUM_PCUS), TestHelper) allocate <- genWithM(testHelperHelper);
    
    FIFOF#(StreamID) request_from_ic <- mkFIFOF;
    let response_to_ic <- mkFIFOF;

    function ActionValue#(ReconfigurableTileUnitState) m_configure(TestHelper x, ReconfigurableTileUnitSnapshot y) = x.configure(y);

    Scheduler#(TMul#(NUM_PCUS, NUM_PCUS), NUM_ENTRIES) scheduler <- mkScheduler(
        unblock_token_in, block_token_out, activity_in, map(m_configure, allocate), request_from_ic, response_to_ic
    );

    InstructionDecoder#(ReconfigurableTileUnitConfig, 512) decoder <- mkInstructionDecoder;
    mkAutoFSM( 
        seq
            $display("[WARNING: ] THIS TEST ONLY WORKS IF mkEncode RUNS BEFORE");

            while (decoder.hasMore) action 
                let instr <- decoder.readInstruction();
                scheduler.write_config(instr);
                $display("Programmed instruction: ", fshow(instr));
            endaction 
            scheduler.start();
            repeat(1000000) noAction;
        endseq
    );
endmodule 