package Decoupled;

import FIFO::*;
import StmtFSM::*;
import GetPut::*;
import StmtFSM::*;
import Types::*;

typedef 164 PIPE_DATA_WIDTH; // TODO: Make this sizeof(channelmessage)

import "BDPI" function Bit#(8) pipe_can_get(UInt#(32) id);
import "BDPI" function Bit#(8) pipe_can_put(UInt#(32) id); 
import "BDPI" function ActionValue#(Bit#(PIPE_DATA_WIDTH)) pipe_get(UInt#(32) id, Bit#(32) size_in_bits);
import "BDPI" function ActionValue#(Bit#(8)) pipe_put(Bit#(PIPE_DATA_WIDTH) data, UInt#(32) id, Bit#(32) size_in_bits);
import "BDPI" function Action set_component_type(String component, UInt#(32) id);

module mkSendIntoPipe#(Get#(ChannelMessage) get, UInt#(32) pipe_id) (Empty);
   rule writeToPipe if (pipe_can_put(pipe_id) == 1);
      let data <- get.get();
      // Convert 512-bit to 64-bit (you may need multiple writes)
      Bit#(PIPE_DATA_WIDTH) truncData = truncate(pack(data));
      let success <- pipe_put(truncData, pipe_id, fromInteger(valueOf(PIPE_DATA_WIDTH)));
      if (success != 1) begin
         $display("Warning: pipe_put failed");
      end
   endrule
endmodule

module mkReceiveFromPipe#(Put#(ChannelMessage) put, UInt#(32) pipe_id) (Empty);
      // Rule to read from pipe when data is available
   rule readFromPipe if (pipe_can_get(pipe_id) == 1);
      let data <- pipe_get(pipe_id, fromInteger(valueOf(PIPE_DATA_WIDTH)));
      // Convert 64-bit to 512-bit (you may need multiple reads)
      Bit#(PIPE_DATA_WIDTH) fullData = data;
      put.put(unpack(fullData));
   endrule
endmodule

endpackage