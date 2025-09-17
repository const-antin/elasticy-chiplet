import Operation::*;
import List::*;
import FIFO::*;
import Types::*;
import Vector::*;
import FShow::*;
import Debug::*;
import PMU::*;
import Decoupled::*;
import GetPut::*;
import RandomLoad::*;

module mkStep_0(Empty);
    FIFO#(ChannelMessage) fifo_0 <- mkFIFO;
    Initializable sender_114 <- mkSendIntoPipe(toGet(fifo_0), 0);
    Empty mod_0 <- mkRandomOffChipLoad(0, Cons(256, Cons(1, Cons(8, Cons(2, Nil)))),nil, cons(toPut(fifo_0), nil));
    rule init;
        sender_114.init();

    endrule
endmodule

module mkStep_1(Empty);
    FIFO#(ChannelMessage) fifo_0 <- mkFIFO;
    FIFO#(ChannelMessage) fifo_1 <- mkFIFO;
    FIFO#(ChannelMessage) fifo_2 <- mkFIFO;
    FIFO#(ChannelMessage) fifo_3 <- mkFIFO;
    Initializable receiver_11 <- mkReceiveFromPipe(toPut(fifo_0), 0);
    Initializable receiver_339 <- mkReceiveFromPipe(toPut(fifo_1), 1);
    Initializable sender_444 <- mkSendIntoPipe(toGet(fifo_2), 2);
    Initializable sender_13 <- mkSendIntoPipe(toGet(fifo_3), 3);
    Empty mod_167 <- mkAccumBigTile(167, retile_row_tile, 3, cons(fifoToGetS(fifo_0), cons(fifoToGetS(fifo_1), nil)), cons(toPut(fifo_2), cons(toPut(fifo_3), nil)));
    rule init;
        sender_13.init();
        sender_444.init();
        receiver_11.init();
        receiver_339.init();
    endrule
endmodule

module mkStep_2(Empty);
    FIFO#(ChannelMessage) fifo_0 <- mkFIFO;
    FIFO#(ChannelMessage) fifo_loop <- mkFIFO;
    FIFO#(ChannelMessage) fifo_1 <- mkFIFO;
    Initializable receiver_353 <- mkReceiveFromPipe(toPut(fifo_0), 2);
    Initializable sender_405 <- mkSendIntoPipe(toGet(fifo_1), 1);
    Empty mod_172_bufferize <- mkPMU(172, 2, cons(fifoToGetS(fifo_0), cons(fifoToGetS(fifo_loop), nil)), cons(toPut(fifo_loop), cons(toPut(fifo_1), nil)));
    rule init;
        sender_405.init();
        receiver_353.init();
    endrule
endmodule

module mkStep_3(Empty);
    FIFO#(ChannelMessage) fifo_print <- mkFIFO;
    Initializable receiver_121 <- mkReceiveFromPipe(toPut(fifo_print), 3);
    Empty mod_147 <- mkPrinter(147, "Output", cons(fifoToGetS(fifo_print), nil), nil);
    rule init;
        receiver_121.init();
    endrule
endmodule