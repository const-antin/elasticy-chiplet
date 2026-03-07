import ReconfigurableMetaUnit::*;
import Parameters::*;
import Types::*;
import FIFOF::*;
import Vector::*;
import StmtFSM::*;
import Configs::*;
import SpecialFIFOs::*;

module mkPartitionTest (Empty);

    // Create input/output FIFOs for Partition (PARTITION_NUM_INPUTS inputs, PARTITION_NUM_OUTPUTS outputs)
    Vector#(PARTITION_NUM_INPUTS, FIFOF#(ChannelMessage)) input_and_sel_fifos <- replicateM(mkPipelineFIFOF());
    Vector#(PARTITION_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos <- replicateM(mkPipelineFIFOF());

    // Registers for the partition MU
    Reg#(SelectedMU) selected_mu <- mkReg(Partition_Selected);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID{
        sid: StreamID { id: 0, compute_type: ComputeType_MU },
        pid: 0
    });

    // Instantiate Partition directly
    let partition <- mkPartition(
        input_and_sel_fifos,
        output_fifos,
        selected_mu, 
        my_id,
        0
    );

    mkAutoFSM (
        par
        seq
            action
                // Build the output_idx vector and set min_sel_idx to 3 (split outputs into low/high groups)
                Vector#(PARTITION_NUM_OUTPUTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) out_vec = replicate(tagged Invalid);
                out_vec[0] = tagged Valid 0;
                out_vec[1] = tagged Valid 1;
                out_vec[2] = tagged Valid 2;
                out_vec[3] = tagged Valid 3;

                // Create a PartitionConfig and wrap it into a snapshot
                ReconfigurableMetaUnitSnapshot snapshot = tuple2(
                    tagged Valid tagged Tag_Partition PartitionConfig {
                        input_idx: fromInteger(0),
                        sel_idx: fromInteger(1),
                        output_idx: out_vec,
                        min_sel_idx: fromInteger(3),
                        hold_rank: 0
                    },
                    tagged Invalid
                );

                // Allocate the partition with this snapshot
                let _ <- partition.allocate(snapshot);
                $display("Configured Partition with min_sel_idx=3");
            endaction

            // --- Round 1: selector targets the lower partition (selector = 1) ---
            action
                $display("--- Round 1: selector=1 (lower partition) ---");
                ChannelMessage sel1 = ChannelMessage { body: tagged Tag_Data tuple2(tagged Tag_Selector 1, 0), id: my_id.Valid, ctr: 0 };
                ChannelMessage data1 = ChannelMessage { body: tagged Tag_Data tuple2(tagged Tag_Tile 111, 0), id: my_id.Valid, ctr: 0 };

                // Enqueue selector then data
                input_and_sel_fifos[1].enq(sel1);
                input_and_sel_fifos[0].enq(data1);
                $display("Enqueued selector=1 and data=111");
            endaction

            // Small pause to let FIFOs settle
            action
                noAction;
            endaction

            // --- Round 2: selector targets the higher partition (selector = 3) ---
            action
                $display("--- Round 2: selector=3, 4 (higher partition) ---");
                Selector sel_mask = 0;
                sel_mask[3] = 1'b1;
                sel_mask[4] = 1'b1;
                ChannelMessage sel2 = ChannelMessage { body: tagged Tag_Data tuple2(tagged Tag_Selector sel_mask, 0), id: my_id.Valid, ctr: 0 };
                ChannelMessage data2 = ChannelMessage { body: tagged Tag_Data tuple2(tagged Tag_Tile 222, 0), id: my_id.Valid, ctr: 0 };

                input_and_sel_fifos[1].enq(sel2);
                input_and_sel_fifos[0].enq(data2);
                $display("Enqueued selector=3,4 and data=222");
            endaction
        endseq

        // Wait and collect outputs for round 2 (separate seq so StmtFSM doesn't try to unroll the while)
        seq
            while (!(output_fifos[0].notEmpty || output_fifos[1].notEmpty || output_fifos[2].notEmpty || output_fifos[3].notEmpty)) noAction;

            action
                $display("Should have round 2 outputs on channel 0 and 1:");
                for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
                    if (output_fifos[i].notEmpty) begin
                        let r = output_fifos[i].first;
                        output_fifos[i].deq;
                        $display("Out[%0d]: %s", i, fshow(r));
                    end
                end
            endaction
        endseq
        endpar
    );
endmodule
