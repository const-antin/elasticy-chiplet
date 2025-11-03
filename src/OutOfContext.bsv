import Vector::*;
import FIFO::*;
import FIFOF::*;
import GetPut::*;
import Parameters::*;
import Types::*;
import Configs::*;
import ReconfigurableScalarUnit::*;
import ReconfigurableMetaUnit::*;
import SpecialFIFOs::*;
// import ReconfigurableMemoryUnit::*;
import ReconfigurableMatmulUnit::*;

interface OutOfContextCU;
    interface Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) inputs;
    interface Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outputs;
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) allocate(ReconfigurableComputeUnitSnapshot snapshot);
endinterface

(* synthesize *)
module mkOutOfContextCU(OutOfContextCU);
    let in<- replicateM(mkPipelineFIFOF);
    let out <- replicateM(mkPipelineFIFOF);
    let cu <- mkReconfigurableComputeUnit(in, out, 0);
    
    interface inputs = in;
    interface outputs = out;
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) allocate(ReconfigurableComputeUnitSnapshot snapshot) = cu.configure(snapshot);
endmodule

interface OutOfContextMMU;
    interface Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) inputs;
    interface Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outputs;
    method ActionValue#(Maybe#(ReconfigurableMatmulUnitState)) allocate(ReconfigurableMatmulUnitSnapshot snapshot);
endinterface

(* synthesize *)
module mkOutOfContextMMU(OutOfContextMMU);
    let in<- replicateM(mkPipelineFIFOF);
    let out <- replicateM(mkPipelineFIFOF);
    let mmu <- mkReconfigurableMatmulUnit(in, out, 0);

    interface inputs = in;
    interface outputs = out;
    method ActionValue#(Maybe#(ReconfigurableMatmulUnitState)) allocate(ReconfigurableMatmulUnitSnapshot snapshot) = mmu.configure(snapshot);
endmodule

interface OutOfContextPMU;
    interface Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) inputs;
    interface Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outputs;
    method ActionValue#(Maybe#(ReconfigurableMemoryUnitState)) allocate(ReconfigurableMemoryUnitSnapshot snapshot);
endinterface

// (* synthesize *)
// module mkOutOfContextPMU(OutOfContextPMU);
//     let in<- replicateM(mkPipelineFIFOF);
//     let out <- replicateM(mkPipelineFIFOF);
//     let pmu <- mkReconfigurableMemoryUnit(in, out);
//     
//     interface inputs = in;
//     interface outputs = out;
//     method ActionValue#(Maybe#(ReconfigurableMemoryUnitState)) allocate(ReconfigurableMemoryUnitSnapshot snapshot) = pmu.allocate(snapshot);
// endmodule

// interface OutOfContextIOU;
//     interface Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) inputs;
//     interface Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outputs;
//     method ActionValue#(Maybe#(ReconfigurableIOUnitState)) allocate(ReconfigurableIOUnitSnapshot snapshot);
// endinterface
// 
// (* synthesize *)
// module mkOutOfContextIOU(OutOfContextIOU);
//     let in<- replicateM(mkPipelineFIFOF);
//     let out <- replicateM(mkPipelineFIFOF);
//     let iou <- mkReconfigurableIOUnit(in, out);
//     
//     interface inputs = in;
//     interface outputs = out;
//     method ActionValue#(Maybe#(ReconfigurableIOUnitState)) allocate(ReconfigurableIOUnitSnapshot snapshot) = iou.allocate(snapshot);
// endmodule