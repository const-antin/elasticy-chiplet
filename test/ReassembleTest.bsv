import ReconfigurableMetaUnit::*;
import Parameters::*;
import Types::*;
import FIFOF::*;
import Vector::*;
import StmtFSM::*;
import Configs::*;
import SpecialFIFOs::*;

module mkReassembleTest (Empty);

    // Top-left reassemble
    Vector#(REASSEMBLE_MAX_NUM_INPUTS, FIFOF#(ChannelMessage)) topL_in_fifos <- replicateM(mkPipelineFIFOF());
    Vector#(REASSEMBLE_MAX_NUM_OUTPUTS, FIFOF#(ChannelMessage)) topL_out_fifos <- replicateM(mkPipelineFIFOF());
    Reg#(SelectedMU) sel_mu_topL <- mkReg(Reassemble_Selected);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID{
        sid: StreamID { id: 0, compute_type: ComputeType_MU },
        pid: 0
    });
    let topL <- mkReassemble(topL_in_fifos, topL_out_fifos, sel_mu_topL, my_id, 0);

    // Top-right reassemble
    Vector#(REASSEMBLE_MAX_NUM_INPUTS, FIFOF#(ChannelMessage)) topR_in_fifos <- replicateM(mkPipelineFIFOF());
    Vector#(REASSEMBLE_MAX_NUM_OUTPUTS, FIFOF#(ChannelMessage)) topR_out_fifos <- replicateM(mkPipelineFIFOF());
    Reg#(SelectedMU) sel_mu_topR <- mkReg(Reassemble_Selected);
    let topR <- mkReassemble(topR_in_fifos, topR_out_fifos, sel_mu_topR, my_id, 0);

    // Bottom reassemble (will collect from top outputs)
    Vector#(REASSEMBLE_MAX_NUM_INPUTS, FIFOF#(ChannelMessage)) bot_in_fifos <- replicateM(mkPipelineFIFOF());
    Vector#(REASSEMBLE_MAX_NUM_OUTPUTS, FIFOF#(ChannelMessage)) bot_out_fifos <- replicateM(mkPipelineFIFOF());
    Reg#(SelectedMU) sel_mu_bot <- mkReg(Reassemble_Selected);
    let bot <- mkReassemble(bot_in_fifos, bot_out_fifos, sel_mu_bot, my_id, 1);

    mkAutoFSM (
        par
        seq
            action
                // Configure top-left: handles indices 0..2, sel_fifo at index 3
                Vector#(REASSEMBLE_MAX_NUM_INPUTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) inL = replicate(tagged Invalid);
                inL[0] = tagged Valid 0;
                inL[1] = tagged Valid 1;
                inL[2] = tagged Valid 2;

                Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION))) pL = replicate(0);
                pL[0] = 1; pL[1] = 2;

                ReconfigurableMetaUnitSnapshot sL = tuple2(
                    tagged Valid tagged Tag_Reassemble ReassembleConfig {
                        input_idx: inL,
                        output_idx: fromInteger(0),
                        num_inputs: fromInteger(3),
                        sel_fifo_idx: fromInteger(3),
                        idx_lo: fromInteger(0),
                        idx_hi: fromInteger(2),
                        partition_indices: pL
                    },
                    tagged Invalid
                );
                let _ <- topL.allocate(sL);
                $display("Configured Top-Left Reassemble");
            endaction

            action
                // Configure top-right: handles indices 3..5, sel_fifo at index 3
                Vector#(REASSEMBLE_MAX_NUM_INPUTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) inR = replicate(tagged Invalid);
                inR[0] = tagged Valid 0;
                inR[1] = tagged Valid 1;
                inR[2] = tagged Valid 2;

                Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION))) pR = replicate(0);
                pR[0] = 4; pR[1] = 5;

                ReconfigurableMetaUnitSnapshot sR = tuple2(
                    tagged Valid tagged Tag_Reassemble ReassembleConfig {
                        input_idx: inR,
                        output_idx: fromInteger(0),
                        num_inputs: fromInteger(3),
                        sel_fifo_idx: fromInteger(3),
                        idx_lo: fromInteger(3),
                        idx_hi: fromInteger(5),
                        partition_indices: pR
                    },
                    tagged Invalid
                );
                let _ <- topR.allocate(sR);
                $display("Configured Top-Right Reassemble");
            endaction

            action
                // Configure bottom: collects from two top outputs; sel_fifo at index 3
                Vector#(REASSEMBLE_MAX_NUM_INPUTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) inB = replicate(tagged Invalid);
                inB[0] = tagged Valid 0; // will feed from topL output
                inB[1] = tagged Valid 1; // will feed from topR output

                Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION))) pB = replicate(0);
                pB[0] = 3; pB[1] = 6;

                ReconfigurableMetaUnitSnapshot sB = tuple2(
                    tagged Valid tagged Tag_Reassemble ReassembleConfig {
                        input_idx: inB,
                        output_idx: fromInteger(0),
                        num_inputs: fromInteger(2),
                        sel_fifo_idx: fromInteger(3),
                        idx_lo: fromInteger(0),
                        idx_hi: fromInteger(5),
                        partition_indices: pB
                    },
                    tagged Invalid
                );
                let _ <- bot.allocate(sB);
                $display("Configured Bottom Reassemble");
            endaction

            // Enqueue selector (broadcast) to top reassembles' sel FIFO and to bottom sel FIFO
            action
                // Create a selector mask that selects global index 0 (one-hot)
                Selector sel_mask_left = 0;
                sel_mask_left[0] = 1'b1;
                ChannelMessage sel_msg = ChannelMessage { body: tagged Tag_Data tuple2(tagged Tag_Selector sel_mask_left, 0), id: my_id.Valid, ctr: 0 };

                // Send the selector to top-left, top-right and bottom (their sel_fifo index is 3)
                topL_in_fifos[3].enq(sel_msg);
                topR_in_fifos[3].enq(sel_msg);
                bot_in_fifos[3].enq(sel_msg);
                $display("Broadcasted selector for left to top and bottom");
            endaction

            // Enqueue data: one piece to left and one to right
            action
                ChannelMessage dataL = ChannelMessage { body: tagged Tag_Data tuple2(tagged Tag_Tile 111, 0), id: my_id.Valid, ctr: 0 };

                // Enqueue into input 0 of each top reassemble
                topL_in_fifos[0].enq(dataL);
                $display("Enqueued data to top-left and top-right");
            endaction

            while (!(topL_out_fifos[0].notEmpty || topR_out_fifos[0].notEmpty)) noAction;

            action
                $display("Top outputs available, transferring to bottom inputs");
                if (topL_out_fifos[0].notEmpty) begin
                    let t = topL_out_fifos[0].first;
                    topL_out_fifos[0].deq;
                    $display("TopL Out: %s", fshow(t));
                    // enqueue to bottom input 0
                    bot_in_fifos[0].enq(t);
                end
                if (topR_out_fifos[0].notEmpty) begin
                    let t = topR_out_fifos[0].first;
                    topR_out_fifos[0].deq;
                    $display("TopR Out: %s", fshow(t));
                    // enqueue to bottom input 1
                    bot_in_fifos[1].enq(t);
                end
            endaction


            // Wait for bottom output
            while (!(bot_out_fifos[0].notEmpty)) noAction;

            action
                $display("Bottom outputs:");
                if (bot_out_fifos[0].notEmpty) begin
                    let r = bot_out_fifos[0].first;
                    bot_out_fifos[0].deq;
                    $display("Bot Out[0]: %s", fshow(r));
                end
            endaction

            action
                // Create a selector mask that selects global index 4 (one-hot)
                Selector sel_mask_right = 0;
                sel_mask_right[4] = 1'b1;
                ChannelMessage sel_msg = ChannelMessage { body: tagged Tag_Data tuple2(tagged Tag_Selector sel_mask_right, 0), id: my_id.Valid, ctr: 0 };

                // Send the selector to top-left, top-right and bottom (their sel_fifo index is 3)
                topL_in_fifos[3].enq(sel_msg);
                topR_in_fifos[3].enq(sel_msg);
                bot_in_fifos[3].enq(sel_msg);
                $display("Broadcasted selector for right to top and bottom");
            endaction

            action
                ChannelMessage dataR = ChannelMessage { body: tagged Tag_Data tuple2(tagged Tag_Tile 444, 0), id: my_id.Valid, ctr: 0 };

                // Enqueue into input 0 of each top reassemble
                topR_in_fifos[1].enq(dataR);
                $display("Enqueued second bit of data to top-right");
            endaction

            while (!(topL_out_fifos[0].notEmpty || topR_out_fifos[0].notEmpty)) noAction;

            action
                $display("Top outputs available, transferring to bottom inputs");
                if (topL_out_fifos[0].notEmpty) begin
                    let t = topL_out_fifos[0].first;
                    topL_out_fifos[0].deq;
                    $display("TopL Out: %s", fshow(t));
                    // enqueue to bottom input 0
                    bot_in_fifos[0].enq(t);
                end
                if (topR_out_fifos[0].notEmpty) begin
                    let t = topR_out_fifos[0].first;
                    topR_out_fifos[0].deq;
                    $display("TopR Out: %s", fshow(t));
                    // enqueue to bottom input 1
                    bot_in_fifos[1].enq(t);
                end
            endaction

            // Wait for bottom output
            while (!(bot_out_fifos[0].notEmpty)) noAction;

            action
                $display("Bottom outputs:");
                if (bot_out_fifos[0].notEmpty) begin
                    let r = bot_out_fifos[0].first;
                    bot_out_fifos[0].deq;
                    $display("Bot Out[0]: %s", fshow(r));
                end
            endaction
        endseq

        endpar
    );
endmodule
