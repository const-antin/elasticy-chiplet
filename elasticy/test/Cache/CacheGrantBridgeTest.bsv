package CacheGrantBridgeTest;
import CacheGrantDecode::*;
import RWire::*;
import "BDPI" function ActionValue#(Bit#(2112)) node_begin_v8(Bit#(32) dw, Bit#(32) cw,
 Bit#(32) width, Bit#(32) height, Bit#(32) mode, Bit#(32) dbits, Bit#(32) cbits,
 Bit#(32) vcs, Bit#(32) depth, Bit#(32) cdepth, Bit#(32) skid,
 Bit#(32) gx, Bit#(32) gy, Bit#(32) sw, Bit#(32) sh, Bit#(32) extra);
import "BDPI" function Action node_end(Bit#(64) cycle, Bit#(32) flags, Bit#(1024) rx, Bit#(1024) tx);
import "BDPI" function ActionValue#(Bit#(64)) node_location();
(* synthesize *)
module mkCacheGrantBridgeTest(Empty);
 RWire#(Bit#(2112)) frame <- mkRWire;
 Reg#(Bit#(64)) cycle <- mkReg(0);
 rule begin_cycle;
  let cmd <- node_begin_v8(1,1,1,1,1,32,32,5,2,2,5,1,1,0,0,16);
  frame.wset(cmd);
 endrule
 rule end_cycle(isValid(frame.wget));
  let cmd = fromMaybe(0,frame.wget);
  if(cmd[7:0]==4) begin let xy <- node_location; end
  Bit#(32) status = cmd[7:0]==4 ? 32 : 1;
  status[15:8] = cacheReadGrants(cmd);
  status[23:16] = cacheWriteGrants(cmd);
  node_end(cycle,status,0,0);
  cycle<=cycle+1;
 endrule
endmodule
endpackage
