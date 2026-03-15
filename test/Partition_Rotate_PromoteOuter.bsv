// Small subsystem test to check that Partition, Rotate, and PromoteOuter can be used together.

import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;
import TestBase::*;
import SpecialFIFOs::*;
import FIFOF::*;
import Connectable::*;
import Rotate::*;
import PromoteOuter::*;
import Partition::*;

// TODO: Check that the partition actually demotes stop tokens of ranks too high.

module mkPartitionRotatePromoteOuterTest (Test);
    let partition <- mkPartition(0);
    Vector#(2, Rotate_IFC) rotate <- replicateM(mkRotate(0));
    Vector#(2, PromoteOuter_IFC) promote_outer <- replicateM(mkPromoteOuter(0));


    Vector#(2, FIFOF#(ChannelMessage)) partition_input_fifos <- replicateM(mkFIFOF);
    Vector#(2, FIFOF#(ChannelMessage)) rotate_input_fifos <- replicateM(mkFIFOF);
    Vector#(4, FIFOF#(ChannelMessage)) promote_outer_input_fifos <- replicateM(mkFIFOF);
    Vector#(2, FIFOF#(ChannelMessage)) promote_outer_output_fifos <- replicateM(mkFIFOF);

    mkConnection(partition_input_fifos[0], partition.recv_inputs);
    mkConnection(partition_input_fifos[1], partition.recv_selector);

    for (Int#(32) i = 0; i < 2; i = i + 1) begin
        mkConnection(rotate_input_fifos[i], rotate[i].recv);
    end

    for (Int#(32) i = 0; i < 2; i = i + 1) begin
        mkConnection(promote_outer_input_fifos[2*i], promote_outer[i].recv_1);
        mkConnection(promote_outer_input_fifos[2*i+1], promote_outer[i].recv_2);
    end

    for (Int#(32) i = 0; i < 2; i = i + 1) begin
        rule fwd_partition if (partition.send_outputs[i].dataout() matches tagged Valid .cmsg);
            rotate_input_fifos[i].enq(cmsg);
            partition.send_outputs[i].ack();
            // $display("Forwarded message from partition to rotate: ", fshow(cmsg));
        endrule 
    end 

    for (Int#(32) i = 0; i < 2; i = i + 1) begin
        rule fwd_rotate_a if (rotate[i].send_1.dataout() matches tagged Valid .cmsg);
            promote_outer_input_fifos[2 * i].enq(cmsg);
            rotate[i].send_1.ack();
        endrule 
        rule fwd_rotate_b if (rotate[i].send_2.dataout() matches tagged Valid .cmsg);
            promote_outer_input_fifos[2 * i + 1].enq(cmsg);
            rotate[i].send_2.ack();
        endrule 
    end

    for (Int#(32) i = 0; i < 2; i = i + 1) begin
        rule fwd_promote_outer if (promote_outer[i].send.dataout() matches tagged Valid .cmsg);
            promote_outer_output_fifos[i].enq(cmsg);
            promote_outer[i].send.ack();
        endrule 
    end

    Reg#(UInt#(64)) stage <- mkReg(0);

    rule configure if (stage == 0);

        // Configure partition
        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) output_idx = replicate(tagged Invalid);
        output_idx[0] = tagged Valid 0;
        output_idx[1] = tagged Valid 1;
        let x <- partition.set_new_config(tagged Valid tagged Tag_Partition PartitionConfig {
            input_idx: 0,
            sel_idx: 0,
            min_sel_idx: 0,
            output_idx: output_idx,
            hold_rank: 0
        });


        // Configure rotate
        Vector#(2, UInt#(TLog#(NUM_PORTS))) output_idx_rotate = replicate(0);
        output_idx_rotate[0] = 0;
        output_idx_rotate[1] = 1;
        let x_1 <- rotate[0].set_new_config(tagged Valid tagged Tag_Rotate RotateConfig {
            input_idx: 0,
            output_idx: output_idx_rotate
        });
        let x_1b <- rotate[1].set_new_config(tagged Valid tagged Tag_Rotate RotateConfig {
            input_idx: 0,
            output_idx: output_idx_rotate
        });

        // Configure promote outer (both instances)
        Vector#(2, UInt#(TLog#(NUM_PORTS))) input_idx = replicate(0);
        input_idx[0] = 0;
        input_idx[1] = 1;
        let x_2 <- promote_outer[0].set_new_config(tagged Valid tagged Tag_PromoteOuter PromoteOuterConfig {
            input_idx: input_idx,
            output_idx: 0
        });
        let x_2b <- promote_outer[1].set_new_config(tagged Valid tagged Tag_PromoteOuter PromoteOuterConfig {
            input_idx: input_idx,
            output_idx: 1
        });

        stage <= stage + 1;
    endrule 

    rule set_default_config if (stage == 1);
        partition.set_default_config();
        rotate[0].set_default_config();
        rotate[1].set_default_config();
        promote_outer[0].set_default_config();
        promote_outer[1].set_default_config();
        stage <= stage + 1;
    endrule 

    Reg#(UInt#(64)) sent <- mkReg(0);
    rule put_input_messages if (stage == 2 && sent < 10);
        Bool last = sent == 9;
        partition_input_fifos[0].enq(ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile extend(pack(sent)), last ? 1 : 0, 0, last ? 1 : 0),
            id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 },
            ctr: 0
        });
        Bit#(2) selector = (sent % 2 == 0 ? 1 : 2);
        partition_input_fifos[1].enq(ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile extend(pack(selector)), last ? 1 : 0, 0, last ? 1 : 0),
            id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 },
            ctr: 0
        });
        sent <= sent + 1;
    endrule 

    Reg#(UInt#(64)) received_a <- mkReg(0);
    rule drain_output_messages_a if (stage == 2 && received_a < 5);
        promote_outer_output_fifos[0].deq;
        // $display("Received message from promote outer: ", fshow(promote_outer_output_fifos[0].first));
        received_a <= received_a + 1;
    endrule 

    Reg#(UInt#(64)) received_b <- mkReg(0);
    rule drain_output_messages_b if (stage == 2 && received_b < 5);
        Bool last = received_b == 4;
        promote_outer_output_fifos[1].deq;
        // $display("Received message from promote outer: ", fshow(promote_outer_output_fifos[1].first));
        received_b <= received_b + 1;
    endrule 

    rule fin if (stage == 2 && sent == 10 && received_a == 5 && received_b == 5);
        $display("SUCCESS");
        test_success();
    endrule 
    
    
endmodule