package Reconfigurable_MATMUL_1PRE_0POST;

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

// Configuration for MATMUL_1PRE_0POST
typedef struct {
    Maybe#(ReconfigurableMMUConfig) mmu1;
    Maybe#(ReconfigurableMetaUnitConfig) mu1;
    Maybe#(ReconfigurableComputeUnitConfig) cu1;
    StreamID id;
    Vector#(NUM_PORTS, GlobalPortID) targets;
} ReconfigurableMATMUL_1PRE_0POST_Config deriving (Bits, FShow);

typedef struct {
    Maybe#(ReconfigurableMMUState) mmu1;
    Maybe#(ReconfigurableMetaUnitState) mu1;
    Maybe#(ReconfigurableComputeUnitState) cu1;
    Vector#(NUM_STAGES, Vector#(NUM_PORTS, Maybe#(ChannelMessage))) fifo_state;
    Vector#(NUM_PORTS, MessageCtr) input_counters;
    Vector#(NUM_PORTS, MessageCtr) output_counters;
} ReconfigurableMATMUL_1PRE_0POST_State deriving (Bits, FShow);


typedef 3 NUM_STAGES;
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;

interface MATMUL_1PRE_0POST_IFC;
  method ActionValue#(ReconfigurableMATMUL_1PRE_0POST_State)
    reconfigure(Tuple2#(ReconfigurableMATMUL_1PRE_0POST_Config, ReconfigurableMATMUL_1PRE_0POST_State) ns);
endinterface

module mkMATMUL_1PRE_0POST#(
  Vector#(NUM_PORTS,  InputAdapter_IFC) inputs,
  Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outputs
) (MATMUL_1PRE_0POST_IFC);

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
  let mmu1 <- mkReconfigurableMMUUnit(map(qGet,  stage_in[0]), map(qPut,  stage_out[0]));
  let mu1 <- mkReconfigurableMetaUnit(map(qGet,  stage_in[1]), map(qPut,  stage_out[1]));
  let cu1 <- mkReconfigurableComputeUnit(map(qGet,  stage_in[2]), map(qPut,  stage_out[2]));

  function get_reconfigure(x) = tpl_1(x).get_reconfigure(tpl_2(x));
  function ActionValue#(MessageCtr) configure_input(StreamID id, Tuple2#(MessageCtr, InputAdapter_IFC) x) = tpl_2(x).configure(id, tpl_1(x));
  function ActionValue#(MessageCtr) configure_output(StreamID id, Tuple3#(MessageCtr, GlobalPortID, OutputUnit_IFC) x) = tpl_3(x).configure(id, tpl_1(x), tpl_2(x));

  function isFull(FIFOF#(ChannelMessage) c) = !c.notFull;

  let active = mmu1.active && mu1.active && cu1.active; // something like cu1.active && mu2.active && mu3.active && cu4.active && mu5.active && mu6.active;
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
    ReconfigurableMATMUL_1PRE_0POSTState st = unpack(0);
    if (!isValid(tpl_1(ns).mmu1)) $fatal(1, "mmu1 must be Valid");
    use_stage[0] <= True;
    use_stage[1] <= isValid(tpl_1(ns).mu1);
    use_stage[2] <= isValid(tpl_1(ns).cu1);

    // configure stages (state + cfg)
    st.mmu1 <- mmu1.configure(tuple2(tpl_1(ns).mmu1, tpl_2(ns).mmu1));
    st.mu1 <- mu1.configure(tuple2(tpl_1(ns).mu1, tpl_2(ns).mu1));
    st.cu1 <- cu1.configure(tuple2(tpl_1(ns).cu1, tpl_2(ns).cu1));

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
