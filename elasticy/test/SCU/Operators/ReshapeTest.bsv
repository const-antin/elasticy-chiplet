import Operation::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import FIFO::*;
import List::*;
import Vector::*;
import GetPut::*;
import TestBase::*;
import Connectable::*;
import TiledReshape::*;

module mkTiledReshapeSmokeTest (Test);
    let in_fifos <- replicateM(mkFIFOF);
    let out_fifos <- replicateM(mkFIFOF);
    Bit#(4) stage_position = 0;
    let tiledreshape <- mkTiledReshape(stage_position);
endmodule


module mkReshapeTest (Test);
    let input_fifo <- mkFIFO;
    let output_fifo <- mkFIFO;
    TileReshape_IFC mod_7 <- mkTiledReshape(0);

    mkConnection(input_fifo, mod_7.recv);
    mkConnection(output_fifo, mod_7.send);

    mkAutoFSM (
        par
            seq 
                action 
                    input_fifo.enq(tagged Tag_Data tuple4(tagged Tag_Tile 0, 0, 0, 0));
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
                if (output_fifo.first.body matches tagged Tag_Data .data &&& tpl_2(data) == 3) begin 
                    test_success();
                end 
            endaction
        endpar 
    );
endmodule
