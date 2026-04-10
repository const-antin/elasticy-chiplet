package SynthWrappers;

import Vector::*;
import GetPut::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Types::*;
import Parameters::*;
import Configs::*;
import ReconfigurableMetaUnit::*;
import ReconfigurableScalarUnit::*;
import ReconfigurableIOUnit::*;
import ReconfigurableMatmulUnit::*;

(* synthesize *)
module mkSynthPipelineFIFOF(FIFOF#(ChannelMessageBits));                                                                                                                           
    let _f <- mkPipelineFIFOF;                                                                                                                                                    
    return _f;                                                                                                                                                                     
endmodule  

// ============================================================
// Synth wrapper for ReconfigurableMetaUnit
// ============================================================
interface SynthMetaUnit_IFC;
    interface Vector#(NUM_PORTS, Put#(ChannelMessageBits)) ch_in;
    interface Vector#(NUM_PORTS, Get#(ChannelMessageBits)) ch_out;
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config, StreamID sid);
    method Action set_id(Maybe#(GlobalPortID) new_id);
    (* always_ready *)
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkSynthMetaUnit(SynthMetaUnit_IFC);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) fifos_in  <- replicateM(mkSynthPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) fifos_out <- replicateM(mkSynthPipelineFIFOF);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);

    let unit <- mkReconfigurableMetaUnit(fifos_in, fifos_out, my_id, 0);

    interface ch_in  = map(toPut, fifos_in);
    interface ch_out = map(toGet, fifos_out);
    method set_new_config = unit.set_new_config;
    method Action set_id(Maybe#(GlobalPortID) new_id);
        my_id <= new_id;
    endmethod
    method all_outputs_end_token_dequeued = unit.all_outputs_end_token_dequeued;
endmodule

// ============================================================
// Synth wrapper for ReconfigurableComputeUnit (element-wise)
// ============================================================
interface SynthComputeUnit_IFC;
    interface Vector#(NUM_PORTS, Put#(ChannelMessageBits)) ch_in;
    interface Vector#(NUM_PORTS, Get#(ChannelMessageBits)) ch_out;
    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
    method Action set_id(Maybe#(GlobalPortID) new_id);
    (* always_ready *)
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkSynthComputeUnit(SynthComputeUnit_IFC);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) fifos_in  <- replicateM(mkSynthPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) fifos_out <- replicateM(mkSynthPipelineFIFOF);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);

    let unit <- mkReconfigurableComputeUnit(fifos_in, fifos_out, my_id, 0);

    interface ch_in  = map(toPut, fifos_in);
    interface ch_out = map(toGet, fifos_out);
    method set_new_config = unit.set_new_config;
    method Action set_id(Maybe#(GlobalPortID) new_id);
        my_id <= new_id;
    endmethod
    method all_outputs_end_token_dequeued = unit.all_outputs_end_token_dequeued;
endmodule

// ============================================================
// Synth wrapper for ReconfigurableIOUnit
// ============================================================
interface SynthIOUnit_IFC;
    interface Vector#(NUM_PORTS, Put#(ChannelMessageBits)) ch_in;
    interface Vector#(NUM_PORTS, Get#(ChannelMessageBits)) ch_out;
    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
    method Action set_id(Maybe#(GlobalPortID) new_id);
    (* always_ready *)
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkSynthIOUnit(SynthIOUnit_IFC);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) fifos_in  <- replicateM(mkSynthPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) fifos_out <- replicateM(mkSynthPipelineFIFOF);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);

    let unit <- mkReconfigurableIOUnit(fifos_in, fifos_out, my_id, 0);

    interface ch_in  = map(toPut, fifos_in);
    interface ch_out = map(toGet, fifos_out);
    method set_new_config = unit.set_new_config;
    method Action set_id(Maybe#(GlobalPortID) new_id);
        my_id <= new_id;
    endmethod
    method all_outputs_end_token_dequeued = unit.all_outputs_end_token_dequeued;
endmodule

// ============================================================
// Synth wrapper for ReconfigurableMatmulUnit
// ============================================================
interface SynthMatmulUnit_IFC;
    interface Vector#(NUM_PORTS, Put#(ChannelMessageBits)) ch_in;
    interface Vector#(NUM_PORTS, Get#(ChannelMessageBits)) ch_out;
    method Action set_new_config(Maybe#(ReconfigurableMatmulUnitConfig) cfg);
    method Action set_id(Maybe#(GlobalPortID) new_id);
    (* always_ready *)
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkSynthMatmulUnit(SynthMatmulUnit_IFC);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) fifos_in  <- replicateM(mkSynthPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) fifos_out <- replicateM(mkSynthPipelineFIFOF);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);

    let unit <- mkReconfigurableMatmulUnit(fifos_in, fifos_out, my_id, 0);

    interface ch_in  = map(toPut, fifos_in);
    interface ch_out = map(toGet, fifos_out);
    method set_new_config = unit.set_new_config;
    method Action set_id(Maybe#(GlobalPortID) new_id);
        my_id <= new_id;
    endmethod
    method all_outputs_end_token_dequeued = unit.all_outputs_end_token_dequeued;
endmodule

endpackage
