package StandaloneOperators;

import Vector::*;
import FIFOF::*;
import GetPut::*;
import Types::*;
import Parameters::*;
import Configs::*;
import ReconfigurableIOUnit::*;
import ReconfigurableMetaUnit::*;

// A cycle-level view of the FIFOs shared by adjacent stages in a PSG.
// No payload storage is added here: the caller holds a head until consumed,
// and captures each produced value in a cycle for which output_space is True.
interface OperatorLane;
    (* always_ready, always_enabled *)
    method Action drive(Maybe#(ChannelMessageBits) head, Bool output_space);
    (* always_ready *)
    method Bool consumed;
    (* always_ready *)
    method Maybe#(ChannelMessageBits) produced;
endinterface

interface OperatorBoundary;
    interface Vector#(NUM_PORTS, OperatorLane) lanes;
    interface Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) inputs;
    interface Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) outputs;
endinterface

module mkOperatorBoundary(OperatorBoundary);
    Vector#(NUM_PORTS, Wire#(Maybe#(ChannelMessageBits))) heads <- replicateM(mkDWire(tagged Invalid));
    Vector#(NUM_PORTS, Wire#(Bool)) spaces <- replicateM(mkDWire(False));
    Vector#(NUM_PORTS, PulseWire) taken <- replicateM(mkPulseWire);
    Vector#(NUM_PORTS, RWire#(ChannelMessageBits)) emitted <- replicateM(mkRWire);
    Vector#(NUM_PORTS, OperatorLane) laneIfc = newVector;
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) inputIfc = newVector;
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) outputIfc = newVector;
    for (Integer p = 0; p < valueOf(NUM_PORTS); p = p + 1) begin
        laneIfc[p] = interface OperatorLane;
            method Action drive(Maybe#(ChannelMessageBits) head, Bool output_space);
                heads[p] <= head;
                spaces[p] <= output_space;
            endmethod
            method Bool consumed = taken[p];
            method Maybe#(ChannelMessageBits) produced = emitted[p].wget;
        endinterface;
        inputIfc[p] = interface FIFOF;
            method ChannelMessageBits first if (isValid(heads[p]));
                return fromMaybe(?, heads[p]);
            endmethod
            method Action deq if (isValid(heads[p])); taken[p].send; endmethod
            method Bool notEmpty = isValid(heads[p]);
            // The operator only reads this side of the boundary.
            method Action enq(ChannelMessageBits x) if (False); noAction; endmethod
            method Bool notFull = False;
            method Action clear; noAction; endmethod
        endinterface;
        outputIfc[p] = interface FIFOF;
            method Action enq(ChannelMessageBits x) if (spaces[p]); emitted[p].wset(x); endmethod
            method Bool notFull = spaces[p];
            // The operator only writes this side of the boundary.
            method ChannelMessageBits first if (False); return ?; endmethod
            method Action deq if (False); noAction; endmethod
            method Bool notEmpty = False;
            method Action clear; noAction; endmethod
        endinterface;
    end
    interface lanes = laneIfc;
    interface inputs = inputIfc;
    interface outputs = outputIfc;
endmodule

interface StandaloneIO;
    interface Vector#(NUM_PORTS, OperatorLane) lanes;
    // The identity register is owned by the PSG in the full system. Present
    // its value every cycle rather than counting a duplicate register here.
    (* always_ready, always_enabled *)
    method Action identity(Maybe#(GlobalPortID) value);
    interface ReconfigurableIOUnit_IFC control;
endinterface

interface StandaloneMO;
    interface Vector#(NUM_PORTS, OperatorLane) lanes;
    (* always_ready, always_enabled *)
    method Action identity(Maybe#(GlobalPortID) value);
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) cfg, StreamID sid);
    method Bool all_outputs_end_token_dequeued;
endinterface

(* synthesize *)
module mkStandaloneIO(StandaloneIO);
    let boundary <- mkOperatorBoundary;
    Wire#(Maybe#(GlobalPortID)) gid <- mkDWire(tagged Invalid);
    Reg#(Maybe#(GlobalPortID)) sharedIdentity = interface Reg;
        method Maybe#(GlobalPortID) _read = gid;
        method Action _write(Maybe#(GlobalPortID) value); noAction; endmethod
    endinterface;
    let unit <- mkReconfigurableIOUnit(boundary.inputs, boundary.outputs, sharedIdentity, 0);
    interface lanes = boundary.lanes;
    method Action identity(Maybe#(GlobalPortID) value); gid <= value; endmethod
    interface control = unit;
endmodule

(* synthesize *)
module mkStandaloneMO(StandaloneMO);
    let boundary <- mkOperatorBoundary;
    Wire#(Maybe#(GlobalPortID)) gid <- mkDWire(tagged Invalid);
    Reg#(Maybe#(GlobalPortID)) sharedIdentity = interface Reg;
        method Maybe#(GlobalPortID) _read = gid;
        method Action _write(Maybe#(GlobalPortID) value); noAction; endmethod
    endinterface;
    let unit <- mkReconfigurableMetaUnit(boundary.inputs, boundary.outputs, sharedIdentity, 1);
    interface lanes = boundary.lanes;
    method Action identity(Maybe#(GlobalPortID) value); gid <= value; endmethod
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) cfg, StreamID sid);
        unit.set_new_config(cfg, sid);
    endmethod
    method Bool all_outputs_end_token_dequeued = unit.all_outputs_end_token_dequeued;
endmodule
endpackage
