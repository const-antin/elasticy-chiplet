import FIFO::*;
import Operation::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import PMU::*;
import Vector::*;

module mkRetileTest (Empty);
    FIFO#(ChannelMessage) in_to_pmu <- mkFIFO;
    FIFO#(ChannelMessage) pmu_tok_to_rpt <- mkFIFO;
    FIFO#(ChannelMessage) rpt_tok_to_pmu <- mkFIFO;
    FIFO#(ChannelMessage) pmu_out_to_tiler <- mkFIFO;
    FIFO#(ChannelMessage) tiler_to_out <- mkFIFO;

    let pmu <- mkPMU(
        1, 
        cons(in_to_pmu, cons(rpt_tok_to_pmu, nil)), 
        cons(pmu_tok_to_rpt, cons(pmu_out_to_tiler, nil))
    );

    let rpt <- mkRepeatStatic(
        fromInteger(valueOf(TILE_SIZE)), 
        cons(pmu_tok_to_rpt, nil), 
        cons(rpt_tok_to_pmu, nil)
    );

    let tiler <- mkTiledRetileStreamify(
        4,
        False,
        True,
        cons(pmu_out_to_tiler, nil),
        cons(tiler_to_out, nil)
    );

    let big_tile = cons(tagged Tag_Data tuple2(Tag_Tile(unpack(0)), 0), cons(tagged Tag_Data tuple2(Tag_Tile(unpack(1)), 0), cons(tagged Tag_Data tuple2(Tag_Tile(unpack(2)), 0), cons(tagged Tag_Data tuple2(Tag_Tile(unpack(3)), 1), nil))));

    mkAutoFSM (
        par
            repeat(2)
                seq
                    action
                        in_to_pmu.enq(big_tile[0]);
                    endaction
                    action
                        in_to_pmu.enq(big_tile[1]);
                    endaction
                    action
                        in_to_pmu.enq(big_tile[2]);
                    endaction
                    action
                        in_to_pmu.enq(big_tile[3]);
                    endaction
                endseq 
            repeat (1000)
                action
                    let a = tiler_to_out.first;
                    tiler_to_out.deq;
                    $display("Tiler to out: ", fshow(a));
                endaction
            // while (True)
            //     action
            //         let a = rpt_tok_to_pmu.first;
            //         $display("PMU tok to rpt: ", fshow(a));
            //     endaction
            // while (True)
            //     action
            //         let a = pmu_tok_to_rpt.first;
            //         $display("PMU tok to rpt: ", fshow(a));
            //     endaction
            // while (True)
            //     action
            //         let a = in_to_pmu.first;
            //         $display("in to pmu: ", fshow(a));
            //     endaction
            // while (True)
            //     action
            //         let a = pmu_tok_to_rpt.first;
            //         $display("PMU tok to rpt: ", fshow(a));
            //     endaction
            // while (True)
            //     action
            //         let a = tiler_to_out.first;
            //         $display("tiler to out: ", fshow(a));
            //     endaction
        endpar
    );

endmodule