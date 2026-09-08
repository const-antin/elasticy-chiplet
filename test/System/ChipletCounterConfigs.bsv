package ChipletCounterConfigs;
import Vector::*;
import StmtFSM::*;
import Parameters::*;
import Types::*;
import Configs::*;
import Reconfigurable_Any::*;
import SerDesInstruction::*;

// Diagnostic only: fixed adjacent physical locations remove placement and
// workload effects from the one-flit/cycle boundary-throughput measurement.
// Counter emits 512 numbered physical Tag_Tile messages, then one EndToken.
module mkCounterConfigEncoder#(Location source, Location destination)(Empty);
    InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
    Vector#(NUM_PORTS, Maybe#(TargetLoc)) targets = replicate(tagged Invalid);
    targets[0] = tagged Valid TargetLoc {
        gpid: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_IO }, pid: 0 },
        location: destination };
    ReconfigurablePMU_3META_COMPUTE_Config counter = ReconfigurablePMU_3META_COMPUTE_Config {
        pmu1: tagged Invalid,
        mu1: tagged Valid (tagged Tag_Counter CounterConfig {
            input_idx: tagged Invalid, output_idx: 0, max: 512 }),
        mu2: tagged Invalid, mu3: tagged Invalid, cu1: tagged Invalid,
        id: StreamID { id: 0, compute_type: ComputeType_PMU },
        ready: True, targets: targets, placement: tagged Valid source, order_index: 0 };
    ReconfigurableIO_3META_Config printer = ReconfigurableIO_3META_Config {
        io1: tagged Invalid,
        mu1: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 0 }),
        mu2: tagged Invalid, mu3: tagged Invalid,
        id: StreamID { id: 0, compute_type: ComputeType_IO },
        ready: False, targets: replicate(tagged Invalid),
        placement: tagged Valid destination, order_index: 0 };
    mkAutoFSM(seq
        encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE counter);
        encoder.writeInstruction(tagged Tag_IO_3META printer);
        encoder.close();
        $display("Counter/printer instructions written");
        $finish(0);
    endseq);
endmodule

(* synthesize *)
module mkChipletCounterConfigs(Empty);
    // GRID_N1 boundary: chip(0,0) PMU(2,1) -> chip(1,0) IO(3,1).
    let encoder <- mkCounterConfigEncoder(Location { x: 2, y: 1 }, Location { x: 3, y: 1 });
endmodule

(* synthesize *)
module mkLocalCounterConfigs(Empty);
    // Same source/sink unit types and one physical hop, within chip(0,0).
    let encoder <- mkCounterConfigEncoder(Location { x: 1, y: 2 }, Location { x: 1, y: 3 });
endmodule
endpackage
