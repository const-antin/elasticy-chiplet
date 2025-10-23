package Reconfigurable_COMPUTE_DIRECT;

import Types::*;
import Operation::*;
import Vector::*;
import List::*;
import ReconfigurableMU::*;
import ReconfigurableCU::*;
import ReconfigurableIOUnit::*;
import ReconfigurablePMUUnit::*;
import InputAdapter::*;
import ReconfigurationFIFO::*;
import OutputUnit::*;
import FIFO::*; import FIFOF::*; import GetPut::*;

// Configuration for COMPUTE_DIRECT
typedef struct {
    Maybe#(ReconfigurableComputeUnitConfig) cu1;
    Maybe#(ReconfigurableComputeUnitConfig) cu2;
    StreamID id;
    Vector#(NUM_PORTS, GlobalPortID) targets;
} ReconfigurableCOMPUTE_DIRECT_Config deriving (Bits, FShow);

typedef struct {
    Maybe#(ReconfigurableComputeUnitState) cu1;
    Maybe#(ReconfigurableComputeUnitState) cu2;
    Vector#(NUM_STAGES, Vector#(NUM_PORTS, Maybe#(ChannelMessage))) fifo_state;
    Vector#(NUM_PORTS, MessageCtr) input_counters;
    Vector#(NUM_PORTS, MessageCtr) output_counters;
} ReconfigurableCOMPUTE_DIRECT_State deriving (Bits, FShow);


typedef 2 NUM_STAGES;
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;

interface COMPUTE_DIRECT_IFC;
  method ActionValue#(ReconfigurableCOMPUTE_DIRECT_State)
    reconfigure(Tuple2#(ReconfigurableCOMPUTE_DIRECT_Config, ReconfigurableCOMPUTE_DIRECT_State) ns);
endinterface

module mkCOMPUTE_DIRECT#(
  Vector#(NUM_PORTS,  InputAdapter_IFC) inputs,
  Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outputs
) (COMPUTE_DIRECT_IFC);

  Wire#(StreamID) set_new_state <- mkWire;

  // Banks between stages (edge outputs)
  Vector#(NUM_PIPE, Vector#(NUM_PORTS, ReconfigurationFIFO#(ChannelMessage)))
    pipe <- replicateM(replicateM(mkReconfigurationFIFO));
  Vector#(NUM_PORTS, OutputUnit_IFC) output_units <- mapM(mkOutputUnit, outputs);

  function FIFOF#(ChannelMessage) inputAdapterToFIFOF(InputAdapter_IFC x) = x.fifof;
  function FIFOF#(ChannelMessage) reconfigurationFIFOToFIFOF(ReconfigurationFIFO#(ChannelMessage) x) = x.fifof;
  function FIFOF#(ChannelMessage) outputUnitToFIFOF(OutputUnit_IFC x) = x.put();


  // Per-stage banks:
  Vector#(NUM_STAGES, Vector#(NUM_PORTS, ReconfigurationFIFO#(ChannelMessage)))
    stage_in  <- replicateM(replicateM(mkReconfigurationFIFO));

  Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) out_units <- mapM(mkOutputUnit, outputs);

  // Stages (always instantiated)
  let cu1 <- mkReconfigurableComputeUnit(map(qGet,  stage_in[0]), map(qPut,  stage_out[0]));
  let cu2 <- mkReconfigurableComputeUnit(map(qGet,  stage_in[1]), map(qPut,  stage_out[1]));

  function get_reconfigure(x) = tpl_1(x).get_reconfigure(tpl_2(x));
  function ActionValue#(MessageCtr) configure_input(StreamID id, Tuple2#(MessageCtr, InputAdapter_IFC) x) = tpl_2(x).configure(id, tpl_1(x));
  function ActionValue#(MessageCtr) configure_output(StreamID id, Tuple3#(MessageCtr, GlobalPortID, OutputUnit_IFC) x) = tpl_3(x).configure(id, tpl_1(x), tpl_2(x));

  function isFull(FIFOF#(ChannelMessage) c) = !c.notFull;

  let active = cu1.active && cu2.active; // something like cu1.active && mu2.active && mu3.active && cu4.active && mu5.active && mu6.active;
  Vector#(NUM_PORTS, Bool) full_units = map(isFull, outputs);
  Bool blocked = pack(full_units) > 0;
  Wire#(Bool) blocked_wire <- mkDWire(False);

  (* no_implicit_conditions *)
  rule get_blocked;
      blocked_wire <= blocked;
  endrule     

  (* no_implicit_conditions *)
  rule set_activity;
      activity <= blocked_wire ? Blocked : active ? Active : Idle;
  endrule 


  method ActionValue#(ReconfigurableTileUnitState) reconfigure(ReconfigurableTileUnitSnapshot new_state);
    // ReconfigurableTileUnitState state;
    ReconfigurableCOMPUTE_DIRECTState st = unpack(0);
    if (!isValid(tpl_1(ns).cu1)) $fatal(1, "cu1 must be Valid");
    use_stage[0] <= True;
    use_stage[1] <= isValid(tpl_1(ns).cu2);

    // configure stages (state + cfg)
    st.cu1 <- cu1.configure(tuple2(tpl_1(ns).cu1, tpl_2(ns).cu1));
    st.cu2 <- cu2.configure(tuple2(tpl_1(ns).cu2, tpl_2(ns).cu2));

    // snapshot main inter-stage banks (pipe)
    for (Integer i = 0; i < valueOf(NUM_PIPE); i = i + 1)
      for (Integer j = 0; j < valueOf(NUM_PORTS); j = j + 1)
        st.fifo_state[i][j] <- pipe[i][j].get_reconfigure(tpl_2(ns).fifo_state[i][j]);

    let in_counters <- mapM(configure_input(tpl_1(new_state).id), zip(tpl_2(new_state).input_counters, inputs));
    let out_counters <- mapM(configure_output(tpl_1(new_state).id), zip3(tpl_2(new_state).output_counters, tpl_1(new_state).targets, output_units));
    st.input_counters = in_counters;
    st.output_counters = out_counters;
    return st;
  endmethod
endmodule

endpackage
