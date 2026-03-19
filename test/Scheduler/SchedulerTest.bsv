import Scheduler::*;
import Stack::*;
import Vector::*;
import BuildVector::*;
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

module mkSchedulerTest (Test); 

    Vector#(NUM_ENTRIES, Tuple2#(XLoc, YLoc)) test_coords = newVector;
    for (Integer i = 0; i < valueOf(NUM_ENTRIES); i = i + 1)
        test_coords[i] = tuple2(0, fromInteger(i));

    Scheduler#(NUM_ENTRIES, NUM_ENTRIES, ReconfigurableMETA_CHAIN_3_Config) scheduler <- mkScheduler(
        test_coords,
        ComputeType_MU
    );

    // Drain allocation, startreading, invalidation, and requests_to_preemption FIFOs
    for (Integer i = 0; i < valueOf(NUM_ENTRIES); i = i + 1) begin
        rule drain_alloc;
            scheduler.requests_to_allocate_fifos[i].deq;
        endrule
    end
    for (Integer p = 0; p < valueOf(NUM_PORTS); p = p + 1) begin
        rule drain_sr;
            scheduler.startreading_to_preemption_table_fifos[p].deq;
        endrule
        rule drain_stp;
            scheduler.requests_to_preemption_table_fifos[p].deq;
        endrule
    end
    rule drain_inv;
        scheduler.invalidate_target_fifo.deq;
    endrule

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
