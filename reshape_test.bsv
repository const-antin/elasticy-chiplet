import Operation::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import FIFO::*;
import List::*;
import Vector::*;
import GetPut::*;

module mkReshapeTest (Empty);
    let input_fifo <- mkFIFO;
    let output_fifo <- mkFIFO;
    Empty mod_7 <- mkTiledReshape(7, 16, 512, 1, tagged Valid 0, cons(fifoToGetS(input_fifo), nil), cons(toPut(output_fifo), nil));

    mkAutoFSM (
        par
            seq 
                action 
                    input_fifo.enq(tagged Tag_Data tuple2(tagged Tag_Tile 0, 0));
                endaction 
                action 
                    input_fifo.enq(tagged Tag_EndToken);
                endaction 
                // repeat (16) seq
                //     repeat (511) 
                //     action 
                //         input_fifo.enq(tagged Tag_Data tuple2(tagged Tag_Tile 0, 0));
                //     endaction 
                //     action 
                //         input_fifo.enq(tagged Tag_Data tuple2(tagged Tag_Tile 0, 2));
                //     endaction 
                // endseq 
                // repeat (511) action 
                //     input_fifo.enq(tagged Tag_Data tuple2(tagged Tag_Tile 0, 0));
                // endaction 
                // action
                //     input_fifo.enq(tagged Tag_Data tuple2(tagged Tag_Tile 0, 3));
                // endaction 
                // action 
                //     input_fifo.enq(tagged Tag_EndToken);
                // endaction 
            endseq 
            repeat(8196*2+1) action
                $display("output: %s", fshow(output_fifo.first));
                output_fifo.deq;
                if (output_fifo.first == tagged Tag_EndToken) begin 
                    $finish();
                end 
            endaction
        endpar 
    );
endmodule