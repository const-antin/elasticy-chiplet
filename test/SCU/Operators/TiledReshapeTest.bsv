import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import TestBase::*;
import FIFO::*;
import Connectable::*;
import CommitIfc::*;
import SpecialFIFOs::*;
import StmtFSM::*;

`include "src/SCU/Operators/TiledReshape.bsv"

module mkTiledReshapeSmokeTest (Test);
    let tiledreshape <- mkTiledReshape(0);
    rule fin;
        test_success();
    endrule
endmodule

module mkTiledReshapeTest (Test);
    let tiledreshape <- mkTiledReshape(0);
    FIFOF#(ChannelMessage) input_fifo <- mkPipelineFIFOF;
    FIFOF#(ChannelMessage) output_fifo <- mkPipelineFIFOF;

    mkConnection(input_fifo, tiledreshape.recv);
    

    Reg#(UInt#(64)) got_messages <- mkReg(0);

    rule enq if (tiledreshape.send.dataout() matches tagged Valid .msg);
        output_fifo.enq(msg);
        tiledreshape.send.ack();
    endrule

    rule disp if (output_fifo.notEmpty);
        $display("Got message: %s", fshow(output_fifo.first));
        output_fifo.deq();
        got_messages <= got_messages + 1;
    endrule

    Reg#(UInt#(4)) runner <- mkReg(0);

    let fsm <- mkAutoFSM (
        par 
        seq 
            action 
                let q <- tiledreshape.set_new_config(tagged Valid tagged Tag_TiledReshape TiledReshapeConfig {
                    chunk_size: 4,
                    num_cols: 2,
                    num_rows: 2,
                    pad_value: tagged Valid 0
                });
            endaction 
            action 
                tiledreshape.set_default_config();
            endaction 
            while (runner < 4) action 
                let i = runner % 2;
                let j = runner / 2;

                let st1 = runner == 1 ? 1 : 0;
                let st2 = runner == 3 ? 2 : 0;
                let st = st1 + st2;

                input_fifo.enq(ChannelMessage {body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, st, 0, runner == 3 ? 1 : 0), id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0}, ctr: 0});
                $display("Enqueued message: %s", fshow(ChannelMessage {body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, st, 0, runner == 3 ? 1 : 0), id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0}, ctr: 0}));
                runner <= runner + 1;
            endaction 
        endseq 
        seq 
            await(got_messages == 16);
            repeat(64) noAction;
            action 
                if (!output_fifo.notEmpty) begin
                    test_success();
                end else begin 
                    test_failure();
                end
            endaction 
        endseq 
        endpar 
    );
endmodule