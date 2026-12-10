package AddressStreamThroughput;
import AddressStream::*;
import Configs::*;
import Types::*;
import Parameters::*;
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import CommitIfc::*;

// Exercise every address-start mode in both directions. Controlled cases use
// one- or two-beat invocations so a per-command setup bubble also fails tx=1.
(* synthesize *) module mkAddressStreamThroughput(Empty);
 let dut <- mkAddressStream;
 Vector#(5, FIFOF#(Tile)) memory <- replicateM(mkPipelineFIFOF);
 for(Integer i=1;i<5;i=i+1) begin
  rule memoryStage;memory[i].enq(memory[i-1].first);memory[i-1].deq;endrule
 end
 Reg#(UInt#(5)) phase <- mkReg(0);
 Reg#(Bool) running <- mkReg(False);
 Reg#(Bool) stalled <- mkReg(False);
 Reg#(UInt#(32)) cycle <- mkReg(0);
 Reg#(UInt#(32)) requests <- mkReg(0);
 Reg#(UInt#(32)) received <- mkReg(0);
 Reg#(UInt#(32)) controls <- mkReg(0);
 Reg#(UInt#(32)) firstRequest <- mkReg(0);
 Reg#(UInt#(32)) lastRequest <- mkReg(0);
 Reg#(UInt#(32)) firstOutput <- mkReg(0);
 Reg#(UInt#(32)) lastOutput <- mkReg(0);
 Reg#(Bool) sawEnd <- mkReg(False);
 Reg#(Maybe#(ChannelMessageBits)) held <- mkReg(tagged Invalid);
 StreamID sid=StreamID{id:7,compute_type:ComputeType_IO};
 Bool writing=(phase>=6 && phase<12) || (phase==13 || phase==15 || phase==16);
 UInt#(5) mode=phase<12 ? phase%6 : (phase==16 ? 7 : phase>=14 ? 6 : 0);
 Bool transpose=phase==12 || phase==13;
 Bool controlled=(mode>=1 && mode<=4) || mode==6 || mode==7;
 UInt#(32) commandCount=(mode==3 || mode==7) ? 64 : 128;
 function UInt#(64) expectedAddress(UInt#(32) n);
  UInt#(64) i=zeroExtend(n);
  return mode==1 ? 16 : (mode==3 || mode==7) ? 16+(i/2)*64+(i%2)*8 : mode==4 ? 16+i*64+8 : 16+i*8;
 endfunction
 function Tile transposePattern(UInt#(32) n, Bool transposed);
  Vector#(TMul#(TILE_SIZE,TILE_SIZE),Scalar) values=replicate(0);
  for(Integer r=0;r<valueOf(TILE_SIZE);r=r+1)
   for(Integer c=0;c<valueOf(TILE_SIZE);c=c+1)
    values[r*valueOf(TILE_SIZE)+c]=unpack(truncate(pack(n+fromInteger(transposed ? 2*r+c : r+2*c))));
  return pack(values);
 endfunction
 function Tile payload(UInt#(32) n);
  return transpose ? transposePattern(n,False) : zeroExtend(pack(expectedAddress(n))) | ('1 << 64);
 endfunction
 function ChannelMessageBits message(Tile value, Bool ended);
  return pack(ChannelMessage{id:GlobalPortID{sid:sid,pid:0},body:ended ? tagged Tag_EndToken : tagged Tag_Data tuple3(tagged Tag_Tile value,0,0)});
 endfunction
 rule tick;cycle<=cycle+1;endrule
 rule watchdog (cycle==20000);$fatal(1,"FAIL throughput timeout phase=%0d requests=%0d outputs=%0d controls=%0d",phase,requests,received,controls);endrule
 rule configure (!running);
  Bool bp <- $test$plusargs("backpressure");stalled<=bp;
  AddressStreamCfg c=defaultAddressStreamCfg();
  c.direction=writing ? tagged Write{input_idx:2} : tagged Read{output_idx:0};
  c.base=16;c.shape[7]=controlled ? (mode==3 ? 2 : 1) : 128;c.stride[7]=8;
  c.bits_per_beat=transpose ? fromInteger(valueOf(SizeOf#(Tile))) : 64;c.transposed=transpose;c.file_path_id=-1;
  if(mode==1)c.start=tagged Pulse{input_idx:0,trigger_rank:0};
  if(mode==6)c.start=tagged IndexedPulse{input_idx:0,scale:8,trigger_rank:0};
  if(mode==7)begin c.start=tagged Address{input_idx:0,scale:64};c.write_advance_rank=tagged Valid 1;end
  if(mode==2)c.start=tagged Address{input_idx:0,scale:8};
  if(mode==3 || mode==4)c.start=tagged KV{idx_in_idx:0,seq_len_in_idx:1,row_stride:64,position_stride:8,last_only:mode==4,trigger_rank:0};
  if(mode==5)begin c.shape[6]=8;c.shape[7]=16;c.stride[6]=128;c.ragged[6]=True;c.ragged_extents=replicate(16);end
  dut.set_config(tagged Valid c,sid);running<=True;
 endrule
 rule driveControls (running && controlled && controls<=commandCount);
  ChannelMessage control=unpack(message(zeroExtend(pack(controls)),controls==commandCount));
  if(controls<commandCount)control.body=tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(controls)),truncate(controls%3),truncate(controls%2));
  dut.recv_control0.datain(pack(control));
  if(mode==3 || mode==4)dut.recv_control1.datain(message(mode==4 ? 2 : 1,controls==commandCount));
 endrule
 rule consumeControls (running && controlled && dut.recv_control0.accept);
  if((mode==3 || mode==4) && !dut.recv_control1.accept)$fatal(1,"FAIL KV control pair split");
  controls<=controls+1;
 endrule
 rule driveWrites (running && writing);
  ChannelMessage dataMessage=unpack(message(payload(requests),requests==128));
  if(mode==7 && requests<128)dataMessage.body=tagged Tag_Data tuple3(tagged Tag_Tile payload(requests),requests%2==1 ? 1 : 0,0);
  dut.recv_data.datain(pack(dataMessage));
 endrule
 rule issue (running && (!stalled || !writing || cycle%11>=4));
  let r <- dut.request.get;
  if(requests>=128 || r.write!=writing || r.address!=expectedAddress(requests))$fatal(1,"FAIL request phase=%0d n=%0d address=%0d expected=%0d",phase,requests,r.address,expectedAddress(requests));
  if(writing)begin
   Tile expected=transpose ? transposePattern(requests,True) : zeroExtend(pack(expectedAddress(requests)));
   if(r.data!=expected)$fatal(1,"FAIL write payload phase=%0d n=%0d",phase,requests);
  end else memory[0].enq(payload(requests));
  if(requests==0)firstRequest<=cycle;
  lastRequest<=cycle;requests<=requests+1;
 endrule
 rule reply (running && memory[4].notEmpty && (!stalled || cycle%11>=4));
  dut.response.put(memory[4].first);memory[4].deq;
 endrule
 rule drain (running && !writing &&& dut.send_data.dataout matches tagged Valid .bits);
  if(held matches tagged Valid .previous &&& bits!=previous)$fatal(1,"FAIL output changed under backpressure");
  if(stalled && cycle%13<5)held<=tagged Valid bits;
  else begin
   held<=tagged Invalid;
   ChannelMessage m=unpack(bits);
   if(m.id.sid!=sid)$fatal(1,"FAIL response stream id");
   if(m.body==tagged Tag_EndToken)begin
    if(received!=128 || dut.done)$fatal(1,"FAIL premature End");sawEnd<=True;
   end else if(m.body matches tagged Tag_Data {.d,.st,.lt} &&& d matches tagged Tag_Tile .tile) begin
    Tile expected=transpose ? transposePattern(received,True) : zeroExtend(pack(expectedAddress(received)));
    StopToken expectedStop=controlled ? (mode==3 ? (received%2==1 ? 2 : 0) : 1) : (mode==5 ? (received==127 ? 2 : received%16==15 ? 1 : 0) : (received==127 ? 1 : 0));
    UInt#(32) command=mode==3 ? received/2 : received;
    TileSt expectedLogical=mode==3 ? 1+truncate(command%2) : 0;
    if(mode==1 || mode==6)begin expectedStop=1+truncate(command%3);expectedLogical=truncate(command%2);end
    if(mode==3 && received%2==1)expectedStop=2+truncate(command%3);
    if(tile!=expected || st!=expectedStop || lt!=expectedLogical)$fatal(1,"FAIL response metadata/data phase=%0d n=%0d st=%0d lt=%0d",phase,received,st,lt);
    if(received==0)firstOutput<=cycle;
    lastOutput<=cycle;received<=received+1;
   end else $fatal(1,"FAIL unexpected response");
   dut.send_data.ack;
  end
 endrule
 rule finish (running && dut.done);
  if(requests!=128 || (!writing && (!sawEnd || received!=128)))$fatal(1,"FAIL incomplete phase=%0d",phase);
  if(!stalled && (lastRequest-firstRequest!=127 || (!writing && lastOutput-firstOutput!=127)))$fatal(1,"FAIL tx=1 phase=%0d request_span=%0d output_span=%0d",phase,lastRequest-firstRequest,lastOutput-firstOutput);
  $display("PASS phase=%0d write=%0d mode=%0d stalled=%0d request_span=%0d output_span=%0d",phase,writing,mode,stalled,lastRequest-firstRequest,lastOutput-firstOutput);
  if(phase==16)$finish(0);
  phase<=phase+1;running<=False;requests<=0;received<=0;controls<=0;sawEnd<=False;
 endrule
endmodule
endpackage
