`ifdef RTL_FREEZE
import Vector::*;
import FIFOF::*;
import GetPut::*;
import Types::*;
import Parameters::*;
import Configs::*;
import CommitIfc::*;
import AddressStream::*;
import AddressStreamFile::*;
typedef NUM_PORTS NUM_INPUTS;
typedef NUM_PORTS NUM_OUTPUTS;


// Legacy constructors contain only configuration/interface adaptation.
module mkFileAddressStream(AddressStream);
 let engine <- mkAddressStream;
 let memory <- mkAddressStreamFile(engine.request, engine.response);
 method Action set_config(Maybe#(AddressStreamCfg) cfg, StreamID sid);
  engine.set_config(cfg, sid); memory.configure(cfg);
 endmethod
 interface recv_control0 = engine.recv_control0;
 interface recv_control1 = engine.recv_control1;
 interface recv_data = engine.recv_data;
 interface send_data = engine.send_data;
 method Bool done = engine.done && memory.idle;
 method Bool error = engine.error;
 method Bool request_ready = engine.request_ready && memory.idle;
 interface request = engine.request;
 interface response = engine.response;
endmodule

interface AR_Linear;
 interface SendCommit#(Maybe#(ChannelMessageBits)) send_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
 method Bool all_outputs_end_token_dequeued();
endinterface
module mkAR_Linear#(Bit#(4) stage_position)(AR_Linear);
 let engine <- mkFileAddressStream;
 interface send_data = engine.send_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
  Maybe#(AddressStreamCfg) c = tagged Invalid;
  if (cfg matches tagged Valid .v &&& v matches tagged Tag_AR_Linear .*) c <- resolveAddressStreamConfig(v);
  engine.set_config(c, sid);
 endmethod
 method Bool all_outputs_end_token_dequeued = engine.done;
endmodule

interface AR_Dynamic;
 interface RecvCommit#(ChannelMessageBits) recv_pulse;
 interface SendCommit#(Maybe#(ChannelMessageBits)) send_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
 method Bool all_outputs_end_token_dequeued();
endinterface
module mkAR_Dynamic#(Bit#(4) stage_position)(AR_Dynamic);
 let engine <- mkFileAddressStream;
 interface recv_pulse = engine.recv_control0;
 interface send_data = engine.send_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
  Maybe#(AddressStreamCfg) c = tagged Invalid;
  if (cfg matches tagged Valid .v &&& v matches tagged Tag_AR_Dynamic .*) c <- resolveAddressStreamConfig(v);
  engine.set_config(c, sid);
 endmethod
 method Bool all_outputs_end_token_dequeued = engine.done;
endmodule

interface AR_Random;
 interface RecvCommit#(ChannelMessageBits) recv_addr;
 interface SendCommit#(Maybe#(ChannelMessageBits)) send_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
 method Bool all_outputs_end_token_dequeued();
endinterface
module mkAR_Random#(Bit#(4) stage_position)(AR_Random);
 let engine <- mkFileAddressStream;
 interface recv_addr = engine.recv_control0;
 interface send_data = engine.send_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
  Maybe#(AddressStreamCfg) c = tagged Invalid;
  if (cfg matches tagged Valid .v &&& v matches tagged Tag_AR_Random .*) c <- resolveAddressStreamConfig(v);
  engine.set_config(c, sid);
 endmethod
 method Bool all_outputs_end_token_dequeued = engine.done;
endmodule

interface IndexedRangeReaderUnit;
 interface RecvCommit#(ChannelMessageBits) recv_idx;
 interface RecvCommit#(ChannelMessageBits) recv_seq_len;
 interface SendCommit#(Maybe#(ChannelMessageBits)) send_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
 method Bool all_outputs_end_token_dequeued();
endinterface
module mkIndexedRangeReader#(Bit#(4) stage_position)(IndexedRangeReaderUnit);
 let engine <- mkFileAddressStream;
 interface recv_idx = engine.recv_control0;
 interface recv_seq_len = engine.recv_control1;
 interface send_data = engine.send_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
  Maybe#(AddressStreamCfg) c = tagged Invalid;
  if (cfg matches tagged Valid .v &&& v matches tagged Tag_IndexedRangeRead .*) c <- resolveAddressStreamConfig(v);
  engine.set_config(c, sid);
 endmethod
 method Bool all_outputs_end_token_dequeued = engine.done;
endmodule

interface AW_Linear;
 interface RecvCommit#(ChannelMessageBits) recv_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg);
 method Bool all_outputs_end_token_dequeued();
endinterface
module mkAW_Linear#(Bit#(4) stage_position)(AW_Linear);
 let engine <- mkFileAddressStream;
 interface recv_data = engine.recv_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg);
  Maybe#(AddressStreamCfg) c = tagged Invalid;
  if (cfg matches tagged Valid .v &&& v matches tagged Tag_AW_Linear .*) c <- resolveAddressStreamConfig(v);
  engine.set_config(c, StreamID {id: 0, compute_type: ComputeType_IO});
 endmethod
 method Bool all_outputs_end_token_dequeued = engine.done;
endmodule

interface AW_Random;
 interface RecvCommit#(ChannelMessageBits) recv_addr;
 interface RecvCommit#(ChannelMessageBits) recv_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg);
 method Bool all_outputs_end_token_dequeued();
endinterface
module mkAW_Random#(Bit#(4) stage_position)(AW_Random);
 let engine <- mkFileAddressStream;
 interface recv_addr = engine.recv_control0;
 interface recv_data = engine.recv_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg);
  Maybe#(AddressStreamCfg) c = tagged Invalid;
  if (cfg matches tagged Valid .v &&& v matches tagged Tag_AW_Random .*) c <- resolveAddressStreamConfig(v);
  engine.set_config(c, StreamID {id: 0, compute_type: ComputeType_IO});
 endmethod
 method Bool all_outputs_end_token_dequeued = engine.done;
endmodule

interface IndexedRangeWriterUnit;
 interface RecvCommit#(ChannelMessageBits) recv_idx;
 interface RecvCommit#(ChannelMessageBits) recv_seq_len;
 interface RecvCommit#(ChannelMessageBits) recv_wdata;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg);
 method Bool all_outputs_end_token_dequeued();
endinterface
module mkIndexedRangeWriter#(Bit#(4) stage_position)(IndexedRangeWriterUnit);
 let engine <- mkFileAddressStream;
 interface recv_idx = engine.recv_control0;
 interface recv_seq_len = engine.recv_control1;
 interface recv_wdata = engine.recv_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg);
  Maybe#(AddressStreamCfg) c = tagged Invalid;
  if (cfg matches tagged Valid .v &&& v matches tagged Tag_IndexedRangeWrite .*) c <- resolveAddressStreamConfig(v);
  engine.set_config(c, StreamID {id: 0, compute_type: ComputeType_IO});
 endmethod
 method Bool all_outputs_end_token_dequeued = engine.done;
endmodule

interface SelectGen;
 interface SendCommit#(Maybe#(ChannelMessageBits)) send;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
 method Bool all_outputs_end_token_dequeued();
endinterface
module mkSelectGen#(Bit#(4) stage_position)(SelectGen);
 let engine <- mkFileAddressStream;
 interface send = engine.send_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
  Maybe#(AddressStreamCfg) c = tagged Invalid;
  if (cfg matches tagged Valid .v &&& v matches tagged Tag_SelectGen .*) c <- resolveAddressStreamConfig(v);
  engine.set_config(c, sid);
 endmethod
 method Bool all_outputs_end_token_dequeued = engine.done;
endmodule

interface MetaDataGen;
 interface SendCommit#(Maybe#(ChannelMessageBits)) send;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
 method Bool all_outputs_end_token_dequeued();
endinterface
module mkMetaDataGen#(Bit#(4) stage_position)(MetaDataGen);
 let engine <- mkFileAddressStream;
 interface send = engine.send_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
  Maybe#(AddressStreamCfg) c = tagged Invalid;
  if (cfg matches tagged Valid .v &&& v matches tagged Tag_MetaDataGen .*) c <- resolveAddressStreamConfig(v);
  engine.set_config(c, sid);
 endmethod
 method Bool all_outputs_end_token_dequeued = engine.done;
endmodule

interface ReconfigurableIOUnit_IFC;
 interface Get#(AddressRequest) request;
 interface Put#(Tile) response;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
 method Bool all_outputs_end_token_dequeued();
 method Bool error;
 method Bool offchip_read_credit_wanted();
 method Bool offchip_write_credit_wanted();
 method Action offchip_read_credit_grant(Bool grant);
 method Action offchip_write_credit_grant(Bool grant);
endinterface
interface ReconfigurableIOUnitRDA;
 interface ReconfigurableIOUnit_IFC control;
 interface Get#(AddressRequest) request;
 interface Put#(Tile) response;
endinterface

module mkReconfigurableIOUnitRDA#(
 Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) inputs,
 Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outputs,
 Reg#(Maybe#(GlobalPortID)) my_id, Bit#(4) id)(ReconfigurableIOUnitRDA);
 let engine <- mkAddressStream;
 Reg#(Bool) reading <- mkReg(False);
 Reg#(Bool) configError <- mkReg(False);
 Vector#(17,PulseWire) configFaultPulse <- replicateM(mkPulseWireOR);
 rule latch_config_error;
  Bool fault=False;
  for(Integer i=0;i<17;i=i+1) fault=fault || configFaultPulse[i];
  if(fault) configError<=True;
 endrule
 function Action configFault(Integer site, String reason);
  action
`ifdef RTL_FREEZE
   configFaultPulse[site].send;
`else
   $fatal(1, "%s", reason);
`endif
  endaction
 endfunction
 Reg#(Bool) writing <- mkReg(False);
 Reg#(Vector#(NUM_PORTS, Maybe#(PortID))) inputSelector <- mkReg(replicate(tagged Invalid));
 Reg#(Maybe#(PortID)) outputSelector <- mkReg(tagged Invalid);
 Wire#(Bool) readGrant <- mkDWire(False);
 Wire#(Bool) writeGrant <- mkDWire(False);
 Reg#(UInt#(32)) readCredits <- mkReg(0);
 Reg#(UInt#(32)) writeCredits <- mkReg(0);
 // Refill ahead of depletion: the group and system sample demand before the
 // hub returns a registered grant. Waiting for request_ready and zero credits
 // serializes this round trip with the next memory request. Four prepaid
 // requests cover that pipeline without requesting an unbounded balance while
 // memory or the output is stalled. Late grants may exceed this low watermark;
 // account_credits retains them, including across stream reconfiguration.
 UInt#(32) creditLowWatermark = 4;
 PulseWire readSpent <- mkPulseWire;
 PulseWire writeSpent <- mkPulseWire;
 PulseWire reconfiguring <- mkPulseWire;
 Vector#(NUM_PORTS, PulseWire) bypass <- replicateM(mkPulseWire);

 // Registered arbitration may deliver additional grants after demand falls.
 // Preserve every grant, including one arriving on the consumption cycle.
 // Credits belong to this physical port and survive stream reconfiguration.
`ifndef RTL_FREEZE
 rule account_credits;
  UInt#(33) r = zeroExtend(readCredits) + (readGrant ? 1 : 0) - (readSpent ? 1 : 0);
  UInt#(33) w = zeroExtend(writeCredits) + (writeGrant ? 1 : 0) - (writeSpent ? 1 : 0);
  if (r > zeroExtend(UInt#(32)'(maxBound)) || w > zeroExtend(UInt#(32)'(maxBound)))
   $fatal(1, "IO credit accounting overflow/underflow");
  readCredits <= truncate(r); writeCredits <= truncate(w);
 endrule

`endif
 function Bool claimed(Integer p, ChannelMessage m);
  Bool claimable = case (m.body) matches
   tagged Tag_Data .*: True;
   tagged Tag_EndToken: True;
   default: False;
  endcase;
  Bool selected = False;
  for (Integer l=0; l<valueOf(NUM_PORTS); l=l+1)
   if (inputSelector[l] matches tagged Valid .i &&& i == fromInteger(p)) selected = True;
  return selected && claimable && isValid(my_id) && m.id.sid == fromMaybe(?, my_id).sid;
 endfunction

 // Independent physical-lane rules avoid guards from empty unrelated FIFOs.
 for (Integer p=0; p<valueOf(NUM_PORTS); p=p+1) begin
  Wire#(Maybe#(ChannelMessageBits)) passInput <- mkDWire(tagged Invalid);
  rule classify (!reconfiguring && inputs[p].notEmpty);
   ChannelMessage m = unpack(inputs[p].first);
   if (!claimed(p, m)) passInput <= tagged Valid inputs[p].first;
  endrule
  rule control0 (!reconfiguring && inputSelector[0] == tagged Valid fromInteger(p) && claimed(p, unpack(inputs[p].first)));
   engine.recv_control0.datain(inputs[p].first);
  endrule
  rule control1 (!reconfiguring && inputSelector[1] == tagged Valid fromInteger(p) && claimed(p, unpack(inputs[p].first)));
   engine.recv_control1.datain(inputs[p].first);
  endrule
  rule write_data (!reconfiguring && inputSelector[2] == tagged Valid fromInteger(p) && claimed(p, unpack(inputs[p].first)));
   engine.recv_data.datain(inputs[p].first);
  endrule
  rule passthrough (!reconfiguring && isValid(passInput) && outputs[p].notFull);
   if (passInput matches tagged Valid .pass) begin
    outputs[p].enq(pass); bypass[p].send;
   end
  endrule
  rule output_lane (!reconfiguring && !isValid(passInput) && outputSelector == tagged Valid fromInteger(p) && outputs[p].notFull &&
                    isValid(engine.send_data.dataout));
    if (engine.send_data.dataout matches tagged Valid .m) begin
     outputs[p].enq(m); engine.send_data.ack;
    end
  endrule
  rule dequeue (!reconfiguring && inputs[p].notEmpty);
   Bool take = bypass[p];
   if (inputSelector[0] == tagged Valid fromInteger(p) && engine.recv_control0.accept) take = True;
   if (inputSelector[1] == tagged Valid fromInteger(p) && engine.recv_control1.accept) take = True;
   if (inputSelector[2] == tagged Valid fromInteger(p) && engine.recv_data.accept) take = True;
   if (take) inputs[p].deq;
  endrule
 end

 interface Get request;
  // Credit is charged on requests, never a second time on their responses.
  method ActionValue#(AddressRequest) get if (
`ifdef RTL_FREEZE
reading || writing
`else
(reading && readCredits != 0) || (writing && writeCredits != 0)
`endif
);
   let r <- engine.request.get;
   if (r.write) writeSpent.send; else readSpent.send;
   return r;
  endmethod
 endinterface
 interface response = engine.response;
 interface ReconfigurableIOUnit_IFC control;
  interface Get request;
   method ActionValue#(AddressRequest) get if (
`ifdef RTL_FREEZE
reading || writing
`else
(reading && readCredits != 0) || (writing && writeCredits != 0)
`endif
);
    let r <- engine.request.get;
    if (r.write) writeSpent.send; else readSpent.send;
    return r;
   endmethod
  endinterface
  interface response = engine.response;
  method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
   reconfiguring.send;
   Maybe#(AddressStreamCfg) normalized = tagged Invalid;
   Vector#(NUM_PORTS, Maybe#(PortID)) ins = replicate(tagged Invalid);
   Maybe#(PortID) out = tagged Invalid;
   if (cfg matches tagged Valid .c) begin
    normalized = normalizeAddressStreamCfg(c);
    if (normalized matches tagged Valid .n) begin
     match {.ii, .oo} = decodeIOUnitIndices(tagged Tag_AddressStream n); ins = ii; out = oo[0];
    end else configFault(0, "Unsupported address stream configuration");
   end
   for (Integer a=0; a<valueOf(NUM_PORTS); a=a+1)
    for (Integer b=a+1; b<valueOf(NUM_PORTS); b=b+1)
     if (isValid(ins[a]) && ins[a] == ins[b]) configFault(1+a*valueOf(NUM_PORTS)+b, "Address stream input ports must be distinct");
   engine.set_config(normalized, sid);
   inputSelector <= ins; outputSelector <= out;
   reading <= isValid(normalized) && addressStreamReads(fromMaybe(?, normalized));
   writing <= isValid(normalized) && !addressStreamReads(fromMaybe(?, normalized));
  endmethod
  method Bool error = engine.error || configError;
  method Bool all_outputs_end_token_dequeued = engine.done;
  method Bool offchip_read_credit_wanted = reading && !engine.done && readCredits < creditLowWatermark;
  method Bool offchip_write_credit_wanted = writing && !engine.done && writeCredits < creditLowWatermark;
  method Action offchip_read_credit_grant(Bool g); readGrant <= g; endmethod
  method Action offchip_write_credit_grant(Bool g); writeGrant <= g; endmethod
 endinterface
endmodule

// File simulation adapter. Connect the RDA constructor directly for hardware.
module mkReconfigurableIOUnit#(
 Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) inputs,
 Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outputs,
 Reg#(Maybe#(GlobalPortID)) my_id, Bit#(4) id)(ReconfigurableIOUnit_IFC);
 let unit <- mkReconfigurableIOUnitRDA(inputs, outputs, my_id, id);
 `ifdef SYNTHESIS
 `define ADDRESS_STREAM_EXTERNAL_MEMORY
 `endif
 `ifndef ADDRESS_STREAM_EXTERNAL_MEMORY
 let memory <- mkAddressStreamFile(unit.request, unit.response);
 `endif
 interface request = unit.request;
 interface response = unit.response;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
  Maybe#(AddressStreamCfg) normalized = tagged Invalid;
  `ifndef ADDRESS_STREAM_EXTERNAL_MEMORY
  if (cfg matches tagged Valid .c) normalized <- resolveAddressStreamConfig(c);
  memory.configure(normalized);
  Maybe#(ReconfigurableIOUnitConfig) resolved = cfg;
  if (normalized matches tagged Valid .n) resolved = tagged Valid tagged Tag_AddressStream n;
  unit.control.set_new_config(resolved, sid);
  `else
  unit.control.set_new_config(cfg, sid);
  `endif
 endmethod
 method Bool all_outputs_end_token_dequeued();
  `ifndef ADDRESS_STREAM_EXTERNAL_MEMORY
  return unit.control.all_outputs_end_token_dequeued && memory.idle;
  `else
  return unit.control.all_outputs_end_token_dequeued;
  `endif
 endmethod
 method Bool error = unit.control.error;
 // Do not gate credit demand on the memory being idle. The inner unit now
 // refills ahead of depletion (readCredits < creditLowWatermark), and
 // `memory.idle` is false while any request is in flight, so ANDing them
 // reimposes exactly the round-trip serialization that prefetch removed --
 // measured as a 6-cycle stall every ~5 tiles, halving store throughput.
 // The low watermark already bounds how far ahead credit runs; the RDA path
 // (mkReconfigurableIOUnitRDA) never had this gate, which is why the
 // io_credit prefetch tests pass while the file-backed wrapper stalls.
 method Bool offchip_read_credit_wanted();
  return unit.control.offchip_read_credit_wanted;
 endmethod
 method Bool offchip_write_credit_wanted();
  return unit.control.offchip_write_credit_wanted;
 endmethod
 method Action offchip_read_credit_grant(Bool g); unit.control.offchip_read_credit_grant(g); endmethod
 method Action offchip_write_credit_grant(Bool g); unit.control.offchip_write_credit_grant(g); endmethod
endmodule
`else
import Vector::*;
import FIFOF::*;
import GetPut::*;
import Types::*;
import Parameters::*;
import Configs::*;
import CommitIfc::*;
import AddressStream::*;
import AddressStreamFile::*;
typedef NUM_PORTS NUM_INPUTS;
typedef NUM_PORTS NUM_OUTPUTS;

interface AR_Const;
 interface SendCommit#(Maybe#(ChannelMessageBits)) send_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
 method Bool all_outputs_end_token_dequeued();
endinterface
module mkAR_Const#(Bit#(4) stage_position)(AR_Const);
 Reg#(Tile) value <- mkReg(0);
 Reg#(UInt#(16)) left <- mkReg(0);
 Reg#(Bool) ended <- mkReg(True);
 Reg#(GlobalPortID) id <- mkRegU;
 PulseWire reconfiguring <- mkPulseWire;
 interface SendCommit send_data;
  method Maybe#(ChannelMessageBits) dataout();
   Maybe#(ChannelMessageBits) m = tagged Invalid;
   if (!ended && !reconfiguring) m = tagged Valid pack(ChannelMessage {
    body: left == 0 ? tagged Tag_EndToken : tagged Tag_Data tuple3(tagged Tag_Tile value, 0, 0), id: id});
   return m;
  endmethod
  method Action ack();
   if (left != 0) left <= left - 1; else ended <= True;
  endmethod
 endinterface
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
  reconfiguring.send;
  if (cfg matches tagged Valid .c &&& c matches tagged Tag_AR_Const .x) begin
   value <= x.value; left <= x.count == 0 ? 1 : x.count; ended <= False;
   id <= GlobalPortID {sid: sid, pid: zeroExtend(x.output_idx)};
  end else begin left <= 0; ended <= True; end
 endmethod
 method Bool all_outputs_end_token_dequeued = ended;
endmodule

// Legacy constructors contain only configuration/interface adaptation.
module mkFileAddressStream(AddressStream);
 let engine <- mkAddressStream;
 let memory <- mkAddressStreamFile(engine.request, engine.response);
 method Action set_config(Maybe#(AddressStreamCfg) cfg, StreamID sid);
  engine.set_config(cfg, sid); memory.configure(cfg);
 endmethod
 interface recv_control0 = engine.recv_control0;
 interface recv_control1 = engine.recv_control1;
 interface recv_data = engine.recv_data;
 interface send_data = engine.send_data;
 `ifdef IO_ASYNC_DIAGNOSTICS
 method Int#(32) diagnostic_file_id = engine.diagnostic_file_id;
 `endif
 method Bool done = engine.done && memory.idle;
 method Bool request_ready = engine.request_ready && memory.idle;
 interface request = engine.request;
 interface response = engine.response;
endmodule

interface AR_Linear;
 interface SendCommit#(Maybe#(ChannelMessageBits)) send_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
 method Bool all_outputs_end_token_dequeued();
endinterface
module mkAR_Linear#(Bit#(4) stage_position)(AR_Linear);
 let engine <- mkFileAddressStream;
 interface send_data = engine.send_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
  Maybe#(AddressStreamCfg) c = tagged Invalid;
  if (cfg matches tagged Valid .v &&& v matches tagged Tag_AR_Linear .*) c <- resolveAddressStreamConfig(v);
  engine.set_config(c, sid);
 endmethod
 method Bool all_outputs_end_token_dequeued = engine.done;
endmodule

interface AR_Dynamic;
 interface RecvCommit#(ChannelMessageBits) recv_pulse;
 interface SendCommit#(Maybe#(ChannelMessageBits)) send_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
 method Bool all_outputs_end_token_dequeued();
endinterface
module mkAR_Dynamic#(Bit#(4) stage_position)(AR_Dynamic);
 let engine <- mkFileAddressStream;
 interface recv_pulse = engine.recv_control0;
 interface send_data = engine.send_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
  Maybe#(AddressStreamCfg) c = tagged Invalid;
  if (cfg matches tagged Valid .v &&& v matches tagged Tag_AR_Dynamic .*) c <- resolveAddressStreamConfig(v);
  engine.set_config(c, sid);
 endmethod
 method Bool all_outputs_end_token_dequeued = engine.done;
endmodule

interface AR_Random;
 interface RecvCommit#(ChannelMessageBits) recv_addr;
 interface SendCommit#(Maybe#(ChannelMessageBits)) send_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
 method Bool all_outputs_end_token_dequeued();
endinterface
module mkAR_Random#(Bit#(4) stage_position)(AR_Random);
 let engine <- mkFileAddressStream;
 interface recv_addr = engine.recv_control0;
 interface send_data = engine.send_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
  Maybe#(AddressStreamCfg) c = tagged Invalid;
  if (cfg matches tagged Valid .v &&& v matches tagged Tag_AR_Random .*) c <- resolveAddressStreamConfig(v);
  engine.set_config(c, sid);
 endmethod
 method Bool all_outputs_end_token_dequeued = engine.done;
endmodule

interface IndexedRangeReaderUnit;
 interface RecvCommit#(ChannelMessageBits) recv_idx;
 interface RecvCommit#(ChannelMessageBits) recv_seq_len;
 interface SendCommit#(Maybe#(ChannelMessageBits)) send_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
 method Bool all_outputs_end_token_dequeued();
endinterface
module mkIndexedRangeReader#(Bit#(4) stage_position)(IndexedRangeReaderUnit);
 let engine <- mkFileAddressStream;
 interface recv_idx = engine.recv_control0;
 interface recv_seq_len = engine.recv_control1;
 interface send_data = engine.send_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
  Maybe#(AddressStreamCfg) c = tagged Invalid;
  if (cfg matches tagged Valid .v &&& v matches tagged Tag_IndexedRangeRead .*) c <- resolveAddressStreamConfig(v);
  engine.set_config(c, sid);
 endmethod
 method Bool all_outputs_end_token_dequeued = engine.done;
endmodule

interface AW_Linear;
 interface RecvCommit#(ChannelMessageBits) recv_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg);
 method Bool all_outputs_end_token_dequeued();
endinterface
module mkAW_Linear#(Bit#(4) stage_position)(AW_Linear);
 let engine <- mkFileAddressStream;
 interface recv_data = engine.recv_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg);
  Maybe#(AddressStreamCfg) c = tagged Invalid;
  if (cfg matches tagged Valid .v &&& v matches tagged Tag_AW_Linear .*) c <- resolveAddressStreamConfig(v);
  engine.set_config(c, StreamID {id: 0, compute_type: ComputeType_IO});
 endmethod
 method Bool all_outputs_end_token_dequeued = engine.done;
endmodule

interface AW_Random;
 interface RecvCommit#(ChannelMessageBits) recv_addr;
 interface RecvCommit#(ChannelMessageBits) recv_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg);
 method Bool all_outputs_end_token_dequeued();
endinterface
module mkAW_Random#(Bit#(4) stage_position)(AW_Random);
 let engine <- mkFileAddressStream;
 interface recv_addr = engine.recv_control0;
 interface recv_data = engine.recv_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg);
  Maybe#(AddressStreamCfg) c = tagged Invalid;
  if (cfg matches tagged Valid .v &&& v matches tagged Tag_AW_Random .*) c <- resolveAddressStreamConfig(v);
  engine.set_config(c, StreamID {id: 0, compute_type: ComputeType_IO});
 endmethod
 method Bool all_outputs_end_token_dequeued = engine.done;
endmodule

interface IndexedRangeWriterUnit;
 interface RecvCommit#(ChannelMessageBits) recv_idx;
 interface RecvCommit#(ChannelMessageBits) recv_seq_len;
 interface RecvCommit#(ChannelMessageBits) recv_wdata;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg);
 method Bool all_outputs_end_token_dequeued();
endinterface
module mkIndexedRangeWriter#(Bit#(4) stage_position)(IndexedRangeWriterUnit);
 let engine <- mkFileAddressStream;
 interface recv_idx = engine.recv_control0;
 interface recv_seq_len = engine.recv_control1;
 interface recv_wdata = engine.recv_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg);
  Maybe#(AddressStreamCfg) c = tagged Invalid;
  if (cfg matches tagged Valid .v &&& v matches tagged Tag_IndexedRangeWrite .*) c <- resolveAddressStreamConfig(v);
  engine.set_config(c, StreamID {id: 0, compute_type: ComputeType_IO});
 endmethod
 method Bool all_outputs_end_token_dequeued = engine.done;
endmodule

interface SelectGen;
 interface SendCommit#(Maybe#(ChannelMessageBits)) send;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
 method Bool all_outputs_end_token_dequeued();
endinterface
module mkSelectGen#(Bit#(4) stage_position)(SelectGen);
 let engine <- mkFileAddressStream;
 interface send = engine.send_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
  Maybe#(AddressStreamCfg) c = tagged Invalid;
  if (cfg matches tagged Valid .v &&& v matches tagged Tag_SelectGen .*) c <- resolveAddressStreamConfig(v);
  engine.set_config(c, sid);
 endmethod
 method Bool all_outputs_end_token_dequeued = engine.done;
endmodule

interface MetaDataGen;
 interface SendCommit#(Maybe#(ChannelMessageBits)) send;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
 method Bool all_outputs_end_token_dequeued();
endinterface
module mkMetaDataGen#(Bit#(4) stage_position)(MetaDataGen);
 let engine <- mkFileAddressStream;
 interface send = engine.send_data;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
  Maybe#(AddressStreamCfg) c = tagged Invalid;
  if (cfg matches tagged Valid .v &&& v matches tagged Tag_MetaDataGen .*) c <- resolveAddressStreamConfig(v);
  engine.set_config(c, sid);
 endmethod
 method Bool all_outputs_end_token_dequeued = engine.done;
endmodule

interface ReconfigurableIOUnit_IFC;
 interface Get#(AddressRequest) request;
 interface Put#(Tile) response;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
 method Bool all_outputs_end_token_dequeued();
 method Bool error;
 method Bool offchip_read_credit_wanted();
`ifdef DAM_PHASED_READS
 method Bit#(8) read_credit_phase;
 method Action read_credit_grant_phase(Bit#(8) phase);
`endif
 method Bool offchip_write_credit_wanted();
 method Action offchip_read_credit_grant(Bool grant);
 method Action offchip_write_credit_grant(Bool grant);
endinterface
interface ReconfigurableIOUnitRDA;
 interface ReconfigurableIOUnit_IFC control;
 interface Get#(AddressRequest) request;
 interface Put#(Tile) response;
endinterface

module mkReconfigurableIOUnitRDAWithWindow#(
 Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) inputs,
 Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outputs,
 Reg#(Maybe#(GlobalPortID)) my_id, Bit#(4) id, Bool compact)(ReconfigurableIOUnitRDA);
 let engine <- mkAddressStreamWithWindow(compact);
 let literal <- mkAR_Const(id);
 Reg#(Bool) reading <- mkReg(False);
 Reg#(Bool) writing <- mkReg(False);
 Reg#(Bool) literalSelected <- mkReg(False);
 Reg#(Vector#(NUM_PORTS, Maybe#(LocalPortID))) inputSelector <- mkReg(replicate(tagged Invalid));
 Reg#(Maybe#(LocalPortID)) outputSelector <- mkReg(tagged Invalid);
 Wire#(Bool) readGrant <- mkDWire(False);
 Wire#(Bool) writeGrant <- mkDWire(False);
 `ifdef DAM_SPLIT_LOWER
 Reg#(Bool) issueGrant <- mkReg(False);
 Reg#(Bool) issueWanted <- mkReg(False);
`ifdef DAM_PHASED_READS
 Reg#(Bit#(8)) configuredPhase <- mkReg('1);
 Reg#(Bit#(8)) wantedPhase <- mkReg('1);
 Reg#(Bit#(8)) issuePhase <- mkReg('1);
 Wire#(Bit#(8)) grantPhase <- mkDWire('1);
`endif
 // Grant capture follows request issue. Demand sampling precedes request
 // issue because request_ready reads the engine's pre-issue state.
 // Separate rules let the scheduler honor both orderings in the same cycle.
 rule register_issue_grant;
  issueGrant <= readGrant;
`ifdef DAM_PHASED_READS
  issuePhase <= grantPhase;
`endif
 endrule
 rule register_issue_demand;
  issueWanted <= reading && engine.request_ready;
`ifdef DAM_PHASED_READS
  wantedPhase <= configuredPhase;
`endif
 endrule
 `endif
 Reg#(UInt#(32)) readCredits <- mkReg(0);
 Reg#(UInt#(32)) writeCredits <- mkReg(0);
 // Refill ahead of depletion: the group and system sample demand before the
 // hub returns a registered grant. Waiting for request_ready and zero credits
 // serializes this round trip with the next memory request. Four prepaid
 // requests cover that pipeline without requesting an unbounded balance while
 // memory or the output is stalled. Late grants may exceed this low watermark;
 // account_credits retains them, including across stream reconfiguration.
 UInt#(32) creditLowWatermark = 4;
 PulseWire readSpent <- mkPulseWire;
 PulseWire writeSpent <- mkPulseWire;
 PulseWire reconfiguring <- mkPulseWire;
 Vector#(NUM_PORTS, PulseWire) bypass <- replicateM(mkPulseWire);

 // Registered arbitration may deliver additional grants after demand falls.
 // Preserve every grant, including one arriving on the consumption cycle.
 // Credits belong to this physical port and survive stream reconfiguration.
 `ifdef IO_ASYNC_DIAGNOSTICS
 Reg#(Maybe#(Bit#(192))) diag_previous_credit <- mkReg(tagged Invalid);
 `endif
 rule account_credits;
  `ifdef DAM_SPLIT_LOWER
  UInt#(33) r = 0;
`else
  UInt#(33) r = zeroExtend(readCredits) + (readGrant ? 1 : 0) - (readSpent ? 1 : 0);
`endif
  UInt#(33) w = zeroExtend(writeCredits) + (writeGrant ? 1 : 0) - (writeSpent ? 1 : 0);
  if (r > zeroExtend(UInt#(32)'(maxBound)) || w > zeroExtend(UInt#(32)'(maxBound)))
   $fatal(1, "IO credit accounting overflow/underflow");
  readCredits <= truncate(r); writeCredits <= truncate(w);

 endrule

 `ifdef IO_ASYNC_DIAGNOSTICS
 // Observe only registered beginning-of-cycle state in a separate rule.
 // Reading configuration registers in account_credits would order that late
 // debit rule before reconfiguration and create an artificial scheduling cycle.
 // Actual requests are accounted by AR_TRACE; no spend/grant pulse is sampled here.
 rule diagnostic_credit_state;
  Bool permitted = readCredits != 0;
  `ifdef RAMULATOR_IO
  permitted = True;
  `endif
  `ifdef DAM_SPLIT_LOWER
  permitted = issueGrant;
  `ifdef DAM_PHASED_READS
  permitted = permitted && issuePhase == configuredPhase;
  `endif
  `endif
  Bit#(192) snapshot=zeroExtend(pack(tuple6(engine.diagnostic_file_id,reading,writing,
      readCredits,writeCredits,permitted)));
  if(diag_previous_credit != tagged Valid snapshot) begin
   let t <- $time;
   $display("ASYNC_CREDIT cc=%0d file=%0d reading=%0d writing=%0d read_credits=%0d write_credits=%0d permitted=%0d",
     t/10,engine.diagnostic_file_id,pack(reading),pack(writing),readCredits,writeCredits,pack(permitted));
   diag_previous_credit <= tagged Valid snapshot;
  end
 endrule
 `endif

 function Bool claimed(Integer p, ChannelMessage m);
  Bool claimable = case (m.body) matches
   tagged Tag_Data .*: True;
   tagged Tag_EndToken: True;
   default: False;
  endcase;
  Bool selected = False;
  for (Integer l=0; l<valueOf(NUM_PORTS); l=l+1)
   if (inputSelector[l] matches tagged Valid .i &&& i == fromInteger(p)) selected = True;
  return selected && claimable && isValid(my_id) && m.id.sid == fromMaybe(?, my_id).sid;
 endfunction

 // Independent physical-lane rules avoid guards from empty unrelated FIFOs.
 for (Integer p=0; p<valueOf(NUM_PORTS); p=p+1) begin
  Wire#(Maybe#(ChannelMessageBits)) passInput <- mkDWire(tagged Invalid);
  rule classify (!reconfiguring && inputs[p].notEmpty);
   ChannelMessage m = unpack(inputs[p].first);
   if (!claimed(p, m)) passInput <= tagged Valid inputs[p].first;
  endrule
  rule control0 (!reconfiguring && inputSelector[0] == tagged Valid fromInteger(p) && claimed(p, unpack(inputs[p].first)));
   engine.recv_control0.datain(inputs[p].first);
  endrule
  rule control1 (!reconfiguring && inputSelector[1] == tagged Valid fromInteger(p) && claimed(p, unpack(inputs[p].first)));
   engine.recv_control1.datain(inputs[p].first);
  endrule
  rule write_data (!reconfiguring && inputSelector[2] == tagged Valid fromInteger(p) && claimed(p, unpack(inputs[p].first)));
   engine.recv_data.datain(inputs[p].first);
  endrule
  rule passthrough (!reconfiguring && isValid(passInput) && outputs[p].notFull);
   if (passInput matches tagged Valid .pass) begin
    outputs[p].enq(pass); bypass[p].send;
   end
  endrule
  rule output_lane (!reconfiguring && !isValid(passInput) && outputSelector == tagged Valid fromInteger(p) && outputs[p].notFull &&
                    (literalSelected ? isValid(literal.send_data.dataout) : isValid(engine.send_data.dataout)));
    if (literalSelected) begin
     if (literal.send_data.dataout matches tagged Valid .m) begin
      outputs[p].enq(m); literal.send_data.ack;
     end
    end else if (engine.send_data.dataout matches tagged Valid .m) begin
     outputs[p].enq(m); engine.send_data.ack;
    end
  endrule
  rule dequeue (!reconfiguring && inputs[p].notEmpty);
   Bool take = bypass[p];
   if (inputSelector[0] == tagged Valid fromInteger(p) && engine.recv_control0.accept) take = True;
   if (inputSelector[1] == tagged Valid fromInteger(p) && engine.recv_control1.accept) take = True;
   if (inputSelector[2] == tagged Valid fromInteger(p) && engine.recv_data.accept) take = True;
   if (take) inputs[p].deq;
  endrule
 end

 interface Get request;
  // Credit is charged on requests, never a second time on their responses.
  method ActionValue#(AddressRequest) get if ((reading &&
`ifdef DAM_SPLIT_LOWER
      issueGrant
`ifdef DAM_PHASED_READS
      && issuePhase == configuredPhase
`endif
`else
`ifdef RAMULATOR_IO
      True
`else
      readCredits != 0
`endif
`endif
     ) || (writing && writeCredits != 0));
   let r <- engine.request.get;
   if (r.write) writeSpent.send;
`ifndef RAMULATOR_IO
   else readSpent.send;
`endif
   return r;
  endmethod
 endinterface
 interface response = engine.response;
 interface ReconfigurableIOUnit_IFC control;
  interface Get request;
   method ActionValue#(AddressRequest) get if ((reading &&
`ifdef DAM_SPLIT_LOWER
      issueGrant
`ifdef DAM_PHASED_READS
      && issuePhase == configuredPhase
`endif
`else
`ifdef RAMULATOR_IO
      True
`else
      readCredits != 0
`endif
`endif
     ) || (writing && writeCredits != 0));
    let r <- engine.request.get;
    if (r.write) writeSpent.send;
`ifndef RAMULATOR_IO
   else readSpent.send;
`endif
    return r;
   endmethod
  endinterface
  interface response = engine.response;
  method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
   reconfiguring.send;
`ifdef DAM_PHASED_READS
   if (cfg matches tagged Valid (tagged Tag_PhasedAddressStream .p)) configuredPhase <= p.phase;
   else configuredPhase <= '1;
`endif
   Maybe#(AddressStreamCfg) normalized = tagged Invalid;
   Bool isLiteral = False;
   Vector#(NUM_PORTS, Maybe#(LocalPortID)) ins = replicate(tagged Invalid);
   Maybe#(LocalPortID) out = tagged Invalid;
   if (cfg matches tagged Valid .c) begin
    normalized = normalizeAddressStreamCfg(c);
    case (c) matches
     tagged Tag_AR_Const .*: isLiteral = True;
     default: begin end
    endcase
    if (normalized matches tagged Valid .n) begin
     match {.ii, .oo} = decodeIOUnitIndices(tagged Tag_AddressStream n); ins = ii; out = oo[0];
    end else if (isLiteral) begin
     match {.ii, .oo} = decodeIOUnitIndices(c); out = oo[0];
    end else $fatal(1, "Unsupported address stream configuration");
   end
   for (Integer a=0; a<valueOf(NUM_PORTS); a=a+1)
    for (Integer b=a+1; b<valueOf(NUM_PORTS); b=b+1)
     if (isValid(ins[a]) && ins[a] == ins[b]) $fatal(1, "Address stream input ports must be distinct");
   engine.set_config(normalized, sid); literal.set_new_config(cfg, sid);
   inputSelector <= ins; outputSelector <= out;
   reading <= isValid(normalized) && addressStreamReads(fromMaybe(?, normalized));
   writing <= isValid(normalized) && !addressStreamReads(fromMaybe(?, normalized));
   literalSelected <= isLiteral;
  endmethod
  method Bool error = False;
  method Bool all_outputs_end_token_dequeued = engine.done && literal.all_outputs_end_token_dequeued;
`ifdef DAM_PHASED_READS
  method read_credit_phase = wantedPhase;
  method Action read_credit_grant_phase(Bit#(8) p); grantPhase <= p; endmethod
`endif
  method Bool offchip_read_credit_wanted =
`ifdef DAM_SPLIT_LOWER
      issueWanted;
`else
`ifdef RAMULATOR_IO
      False;
`else
      reading && !engine.done && readCredits < creditLowWatermark;
`endif
`endif
  method Bool offchip_write_credit_wanted = writing && !engine.done && writeCredits < creditLowWatermark;
  method Action offchip_read_credit_grant(Bool g); readGrant <= g; endmethod
  method Action offchip_write_credit_grant(Bool g); writeGrant <= g; endmethod
 endinterface
endmodule

// File simulation adapter. Connect the RDA constructor directly for hardware.
module mkReconfigurableIOUnitWithWindow#(
 Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) inputs,
 Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outputs,
 Reg#(Maybe#(GlobalPortID)) my_id, Bit#(4) id, Bool compact)(ReconfigurableIOUnit_IFC);
 let unit <- mkReconfigurableIOUnitRDAWithWindow(inputs, outputs, my_id, id, compact);
 `ifdef SYNTHESIS
 `define ADDRESS_STREAM_EXTERNAL_MEMORY
 `endif
 `ifdef RAMULATOR_IO
 // Only reads leave the chiplet IO tile. Existing file writes are unchanged.
 Reg#(Bool) readMode <- mkReg(False);
 Get#(AddressRequest) writeOnly = interface Get;
   method ActionValue#(AddressRequest) get if(!readMode);
     let r <- unit.request.get; return r;
   endmethod
 endinterface;
 let memory <- mkAddressStreamFile(writeOnly,unit.response);
 interface Get request;
   method ActionValue#(AddressRequest) get if(readMode);
     let r <- unit.request.get; return r;
   endmethod
 endinterface
 `else
 `ifdef ADDRESS_STREAM_EXTERNAL_MEMORY
 interface request = unit.request;
 `else
 let memory <- mkAddressStreamFile(unit.request, unit.response);
 // The local file adapter is the sole request consumer. The IO group's
 // asynchronous external-request mux must not steal these transactions.
 interface Get request;
  method ActionValue#(AddressRequest) get if (False);
   return ?;
  endmethod
 endinterface
 `endif
 `endif
 interface response = unit.response;
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
  Maybe#(AddressStreamCfg) normalized = tagged Invalid;
  `ifdef RAMULATOR_IO
  if (cfg matches tagged Valid .c) normalized <- resolveAddressStreamConfig(c);
  Bool rd=isValid(normalized) && addressStreamReads(fromMaybe(?,normalized));
  readMode <= rd; memory.configure(rd ? tagged Invalid : normalized);
  unit.control.set_new_config(cfg,sid);
  `elsif ADDRESS_STREAM_EXTERNAL_MEMORY
  unit.control.set_new_config(cfg,sid);
  `else
  if (cfg matches tagged Valid .c) normalized <- resolveAddressStreamConfig(c);
  memory.configure(normalized);
  Maybe#(ReconfigurableIOUnitConfig) resolved = cfg;
  if (normalized matches tagged Valid .n) resolved = tagged Valid tagged Tag_AddressStream n;
`ifdef DAM_PHASED_READS
  if (cfg matches tagged Valid (tagged Tag_PhasedAddressStream .p) &&& normalized matches tagged Valid .n)
   resolved = tagged Valid tagged Tag_PhasedAddressStream PhasedAddressStreamCfg{phase:p.phase, stream:n};
`endif
  unit.control.set_new_config(resolved, sid);
  `endif
 endmethod
 method Bool error = unit.control.error;
 method Bool all_outputs_end_token_dequeued();
  `ifndef ADDRESS_STREAM_EXTERNAL_MEMORY
  return unit.control.all_outputs_end_token_dequeued && memory.idle;
  `else
  return unit.control.all_outputs_end_token_dequeued;
  `endif
 endmethod
 // Do not gate credit demand on the memory being idle. The inner unit now
 // refills ahead of depletion (readCredits < creditLowWatermark), and
 // `memory.idle` is false while any request is in flight, so ANDing them
 // reimposes exactly the round-trip serialization that prefetch removed --
 // measured as a 6-cycle stall every ~5 tiles, halving store throughput.
 // The low watermark already bounds how far ahead credit runs; the RDA path
 // (mkReconfigurableIOUnitRDA) never had this gate, which is why the
 // io_credit prefetch tests pass while the file-backed wrapper stalls.
`ifdef DAM_PHASED_READS
 method read_credit_phase = unit.control.read_credit_phase;
 method read_credit_grant_phase = unit.control.read_credit_grant_phase;
`endif
 method Bool offchip_read_credit_wanted();
  return unit.control.offchip_read_credit_wanted;
 endmethod
 method Bool offchip_write_credit_wanted();
  return unit.control.offchip_write_credit_wanted;
 endmethod
 method Action offchip_read_credit_grant(Bool g); unit.control.offchip_read_credit_grant(g); endmethod
 method Action offchip_write_credit_grant(Bool g); unit.control.offchip_write_credit_grant(g); endmethod
endmodule

module mkReconfigurableIOUnitRDA#(
 Vector#(NUM_INPUTS,FIFOF#(ChannelMessageBits)) inputs,
 Vector#(NUM_OUTPUTS,FIFOF#(ChannelMessageBits)) outputs,
 Reg#(Maybe#(GlobalPortID)) my_id, Bit#(4) id)(ReconfigurableIOUnitRDA);
 let unit <- mkReconfigurableIOUnitRDAWithWindow(inputs,outputs,my_id,id,False);
 return unit;
endmodule
module mkReconfigurableIOUnit#(
 Vector#(NUM_INPUTS,FIFOF#(ChannelMessageBits)) inputs,
 Vector#(NUM_OUTPUTS,FIFOF#(ChannelMessageBits)) outputs,
 Reg#(Maybe#(GlobalPortID)) my_id, Bit#(4) id)(ReconfigurableIOUnit_IFC);
 let unit <- mkReconfigurableIOUnitWithWindow(inputs,outputs,my_id,id,False);
 return unit;
endmodule
`endif
