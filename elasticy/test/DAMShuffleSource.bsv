// Simulation-only replacement for mkAR_Const, installed in a private source
// snapshot by run_dam_shuffle.py. Production PMU, scheduling and transport are
// unchanged. Two IO stages replay independent data/mask streams through the
// ordinary IO output FIFOs and the fabric's real handshake/interconnect.
module mkAR_Const#(Bit#(4) stage_position)(AR_Const);
 RegFile#(Bit#(16), Bit#(136)) data <- mkRegFileLoad("shuffle_input.hex", 0, 65535);
 // Index records match run_shuffle_tests.py: mask in [511:0], st in [515:512],
 // t_st in [519:516]. The index stream carries its own stop levels because the
 // operator requires index_st == data_st - (rank - 1) at each item close
 // (shuffle_spec.txt).
 RegFile#(Bit#(16), Bit#(520)) masks <- mkRegFileLoad("shuffle_masks.hex", 0, 65535);
 RegFile#(Bit#(1), Bit#(256)) cfgFile <- mkRegFileLoad("shuffle_config.hex", 0, 0);
 Reg#(UInt#(16)) cursor <- mkReg(0);
 Reg#(UInt#(16)) count <- mkReg(0);
 Reg#(Bool) isMask <- mkReg(False);
 Reg#(Bool) ended <- mkReg(True);
 Reg#(UInt#(32)) cycle <- mkReg(0);
 Reg#(GlobalPortID) id <- mkRegU;
 PulseWire reconfiguring <- mkPulseWire;
 rule fixture_tick; cycle <= cycle + 1; endrule
 interface SendCommit send_data;
  method Maybe#(ChannelMessageBits) dataout();
   Bit#(32) gap = cfgFile.sub(0)[159:128];
   Bool offer = isMask || gap == 0 || pack(cycle) % gap != 0;
   Maybe#(ChannelMessageBits) m = tagged Invalid;
   Bit#(136) record = data.sub(pack(cursor));
   Bit#(520) index = masks.sub(pack(cursor));
   ChannelMessageBody body = tagged Tag_EndToken;
   if (cursor < count) body = isMask
     ? tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(index[511:0]),
                             unpack(index[515:512]), unpack(index[519:516]))
     : tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(record[127:0]),
                             unpack(record[131:128]), unpack(record[135:132]));
   if (!ended && !reconfiguring && offer) m = tagged Valid pack(ChannelMessage {body: body, id: id});
   return m;
  endmethod
  method Action ack();
   if (cursor < count) cursor <= cursor + 1; else ended <= True;
  endmethod
 endinterface
 method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
  reconfiguring.send;
  cursor <= 0;
  if (cfg matches tagged Valid .c &&& c matches tagged Tag_AR_Const .x) begin
   isMask <= x.value == 1; count <= x.count; ended <= False;
   id <= GlobalPortID {sid: sid, pid: x.output_idx};
  end else begin count <= 0; ended <= True; end
 endmethod
 method Bool all_outputs_end_token_dequeued = ended;
endmodule
