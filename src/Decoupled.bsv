package Decoupled;

import FIFO::*;
import StmtFSM::*;
import GetPut::*;
import StmtFSM::*;
import Types::*;
import SpecialFIFOs::*;

typedef 164 PIPE_DATA_WIDTH; // TODO: Make this sizeof(channelmessage)

import "BDPI" function ActionValue#(Int#(32)) init_write(UInt#(32) id);
import "BDPI" function ActionValue#(Int#(32)) init_read(UInt#(32) id);
import "BDPI" function ActionValue#(Int#(32)) next_element_is_data(UInt#(32) id);
import "BDPI" function ActionValue#(Bit#(PIPE_DATA_WIDTH)) pipe_get(UInt#(32) id, UInt#(32) data_width);
import "BDPI" function ActionValue#(Bit#(8)) pipe_send_idle(UInt#(32) id);
import "BDPI" function ActionValue#(Bit#(8)) pipe_put(Bit#(PIPE_DATA_WIDTH) data, UInt#(32) id, UInt#(32) data_width);

interface Initializable;
   method Action init();
endinterface

module mkSendIntoPipe#(Get#(ChannelMessage) get, UInt#(32) pipe_id) (Initializable);
   Reg#(Bool) init_done <- mkReg(False);

   Reg#(UInt#(64)) cc <- mkReg(0);

   rule ccplus;
      cc <= cc + 1;
   endrule

   (* preempts = "writeToPipe, writeBubble" *)
   rule writeToPipe if (init_done);
      let data <- get.get();
      // Convert 512-bit to 64-bit (you may need multiple writes)
      Bit#(PIPE_DATA_WIDTH) truncData = truncate(pack(data));
      let success <- pipe_put(truncData, pipe_id, fromInteger(valueOf(PIPE_DATA_WIDTH)));
      $display("Put into pipe %d at %l", pipe_id, cc);
      if (success != 1) begin
         $display("Warning: pipe_put failed");
      end
   endrule

   rule writeBubble if (init_done);
      let res <- pipe_send_idle(pipe_id);
   endrule

   method Action init() if (!init_done);
      let init_ret <- init_write(pipe_id);
      init_done <= True;
   endmethod 
endmodule

module mkReceiveFromPipe#(Put#(ChannelMessage) put, UInt#(32) pipe_id) (Initializable);
   Reg#(Bool) init_done <- mkReg(False);
   Wire#(Bool) is_next_element_data <- mkWire;

   Reg#(UInt#(64)) cc <- mkReg(0);

   rule ccplus;
      cc <= cc + 1;
   endrule

   rule is_next_element_data_rule;
      $display("Running next_element_is_data at ", cc);
      Int#(32) ned <- next_element_is_data(pipe_id);
      let bool = ned == 1;
      if (bool) begin 
         is_next_element_data <= True;
      end 
   endrule

   // Rule to read from pipe when data is available
   rule readFromPipe if (init_done &&& is_next_element_data);
      let data <- pipe_get(pipe_id, fromInteger(valueOf(PIPE_DATA_WIDTH)));
      // Convert 64-bit to 512-bit (you may need multiple reads)
      Bit#(PIPE_DATA_WIDTH) fullData = data;
      $display("Got from pipe %d at %l", pipe_id, cc);
      put.put(unpack(fullData));
   endrule

   method Action init() if (!init_done);
      let init_ret <- init_read(pipe_id);
      init_done <= True;
      $display("init done!");
   endmethod 
endmodule

module mkEchoHost (Empty);
   let sender <- mkBypassFIFO();
   let receiver <- mkBypassFIFO();
   let sender_mod <- mkSendIntoPipe(toGet(sender), 0);
   let receiver_mod <- mkReceiveFromPipe(toPut(receiver), 1);
   let cc <- mkReg(0);

   Reg#(UInt#(32)) i <- mkReg(0);

   mkAutoFSM (
      par
         seq
            action 
               $display("initializing decoupled");
               sender_mod.init();
               receiver_mod.init();
               $display("initialized");
            endaction 
            par
               seq
                  repeat(8196)
                     action
                        sender.enq(tagged Tag_Data tuple2(tagged Tag_Tile extend(pack(i)), 0));
                        $display("enqueued token at %d", cc); 
                        i <= i + 1;
                     endaction
                  action
                     $finish();
                  endaction 
               endseq 
               while (True)
                  action
                     receiver.deq;
                     $display("Feedback: %s at %d", fshow(receiver.first), cc);
                  endaction 
               
            endpar
         endseq
         while (True)
            action 
               cc <= cc + 1;
            endaction 
      endpar
   );
endmodule

module mkEchoSlave (Empty);
   let sender <- mkBypassFIFO();
   let receiver <- mkBypassFIFO();
   let sender_mod <- mkSendIntoPipe(toGet(sender), 1);
   let receiver_mod <- mkReceiveFromPipe(toPut(receiver), 0);
   Reg#(UInt#(64)) cc <- mkReg(0);

   mkAutoFSM (
      par 
         seq
            action 
               sender_mod.init();
               receiver_mod.init();
            endaction 
            par
               seq
                  while (True)
                     action
                        sender.enq(receiver.first);
                        $display("Looped at %d", cc);
                        receiver.deq;
                     endaction
               endseq 
            endpar
         endseq 
         while (True)
            action 
               cc <= cc + 1;
            endaction 
      endpar
   );
endmodule

endpackage