package RandomReaders;

import Types::*;
import Vector::*;
import List::*;
import GetPut::*;    // for Get#/Put#
import FIFO::*;      // only for types
import Randomizable::*;
// No Randomizable: use a simple LFSR to avoid type headaches

`include "DebugFlags.bsv"
`ifdef DEBUG_RANDOMREADERS
    `define DEBUG_RANDOMREADERS_DISPLAY(args) $display args
`else
    `define DEBUG_RANDOMREADERS_DISPLAY(args) if (False) $display args
`endif

module mkRandomOffChipLoad#(UInt#(32) id, List#(Int#(32)) shape, Vector#(0, GetS#(ChannelMessage)) input_fifos, Vector#(1, Put#(ChannelMessage)) output_fifos) (Empty);
    // let randomizer <- mkGenericRandomizer;
    Reg#(Int#(32)) ctr <- mkReg(1);
    Reg#(Bool) init <- mkReg(False);
    Reg#(Bool) sent_end <- mkReg(False);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    function mul(x, y) = x * y;
    let size = List::sscanl(mul, 1, shape);

    rule go if (!init);
        // randomizer.cntrl.init();
        init <= True;
    endrule

    rule enqueue if (init &&& (ctr <= List::last(size) || !sent_end));
        ChannelMessage data;
        if (ctr > List::last(size)) begin
            data = tagged Tag_EndToken (?);
            sent_end <= True;
            `DEBUG_RANDOMREADERS_DISPLAY(("RandomOffChipLoad %0d sent end token at cycle %0d", id, cc));
        end else begin
            `DEBUG_RANDOMREADERS_DISPLAY(("Index: %d", ctr));
            `DEBUG_RANDOMREADERS_DISPLAY(("Size: ", fshow(size)));
            StopToken st = 0;
            for (Int#(32) i = 0; i < fromInteger(List::length(shape)); i = i + 1) begin
                if (ctr % size[i] == 0) begin
                    st = st + 1;
                end
            end
            ctr <= ctr + 1;
            Tile payload = pack(replicate(ctr));
            data = Tag_Data(tuple2(Tag_Tile(payload), st));
        end
        output_fifos[0].put(data);
    endrule
endmodule

endpackage
