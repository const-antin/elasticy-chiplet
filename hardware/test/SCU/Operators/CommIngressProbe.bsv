package CommIngressProbe;
import FIFOF::*;
(* synthesize *)
module mkCommIngressProbe(Empty);
 FIFOF#(UInt#(16)) source <- mkSizedFIFOF(4);
 FIFOF#(UInt#(16)) ingress <- mkSizedFIFOF(2);
 Reg#(UInt#(16)) cycle <- mkReg(0);
 Reg#(UInt#(16)) tx <- mkReg(0);
 Reg#(UInt#(16)) rx <- mkReg(0);
 rule tick; cycle<=cycle+1; endrule
 rule feed(tx<64); source.enq(tx);tx<=tx+1;endrule
 (* descending_urgency="merge_port_input, handle_request" *)
`ifdef FIXED
 rule merge_port_input(source.notEmpty && ingress.notFull);
`else
 rule merge_port_input(source.notEmpty);
`endif
  if(ingress.notFull) begin ingress.enq(source.first);source.deq;end
 endrule
 rule handle_request;
  if(ingress.notEmpty) begin
   if(ingress.first!=rx) begin $display("FAIL order");$finish(1);end
   ingress.deq;rx<=rx+1;
  end
 endrule
 rule check;
  if(rx==64) begin $display("INGRESS_PASS cycle=%0d",cycle);$finish(0);end
  if(cycle==300) begin $display("INGRESS_TIMEOUT tx=%0d rx=%0d",tx,rx);$finish(0);end
 endrule
endmodule
endpackage
