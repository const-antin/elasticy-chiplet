import ReconfigurableIOUnit::*;
import Types::*;
import Parameters::*;
import Vector::*;
import FIFOF::*;
import GetPut::*;

// Elaboration harness: all stream lanes and the memory request/response
// endpoint remain observable. Compile with -D SYNTHESIS to check that the
// normal IO constructor does not instantiate the simulation file backend.
interface UnifiedIOHardware;
    interface ReconfigurableIOUnit_IFC control;
    interface Vector#(NUM_PORTS, Put#(ChannelMessageBits)) inputs;
    interface Vector#(NUM_PORTS, Get#(ChannelMessageBits)) outputs;
endinterface

(* synthesize *)
module mkUnifiedIOHardwareTest(UnifiedIOHardware);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) inputFifos <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) outputFifos <- replicateM(mkFIFOF);
    Reg#(Maybe#(GlobalPortID)) myId <- mkReg(tagged Valid GlobalPortID {
        sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0});
    let unit <- mkReconfigurableIOUnit(inputFifos, outputFifos, myId, 0);
    interface control = unit;
    interface inputs = map(toPut, inputFifos);
    interface outputs = map(toGet, outputFifos);
endmodule
