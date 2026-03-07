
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

module mkRotateSmokeTest (Test);
    let r <- mkRotate(0);

    rule fin;
        test_success();
    endrule
endmodule

module mkRotateTest (Test);
    let r <- mkRotate(0);

    FIFOF#(ChannelMessage) fifo_in_0 <- mkPipelineFIFOF;
    FIFOF#(ChannelMessage) fifo_out_1 <- mkPipelineFIFOF;
    FIFOF#(ChannelMessage) fifo_out_2 <- mkPipelineFIFOF;

    mkConnection(fifo_in_0, r.recv);

    Reg#(UInt#(64)) stage <- mkReg(0);

    // FIFO dequeue logic 
    rule dequeue_output_fifo_1;
        if (r.send_1.dataout() matches tagged Valid .cmsg) begin
            fifo_out_1.enq(cmsg);
        end 
        r.send_1.ack();
    endrule 

    rule dequeue_output_fifo_2;
        if (r.send_2.dataout() matches tagged Valid .cmsg) begin
            fifo_out_2.enq(cmsg);
        end 
        r.send_2.ack();
    endrule 

    rule configure if (stage == 0);
        Vector#(2, UInt#(TLog#(NUM_PORTS))) output_idx = replicate(0);
        output_idx[0] = 0;
        output_idx[1] = 1;
        let x <- r.set_new_config(tagged Valid tagged Tag_Rotate RotateConfig {
            input_idx: 0,
            output_idx: output_idx
        });
        stage <= stage + 1;
    endrule

    rule set_default_config if (stage == 1);
        r.set_default_config();
        stage <= stage + 1;
    endrule 

    Reg#(UInt#(64)) sent_count <- mkReg(0);
    rule send_message if (stage == 2 && sent_count < 10);
        Bool last = sent_count == 9;

        ChannelMessage cmsg = ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile extend(pack(sent_count)), last ? 1 : 0, 0, last ? 1 : 0),
            id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 },
            ctr: 0
        };
        fifo_in_0.enq(cmsg);
        // $display("sent: ", fshow(cmsg));
        sent_count <= sent_count + 1;
    endrule 
    

    Reg#(UInt#(64)) recv_a_count <- mkReg(0);
    rule recv_a if (stage == 2 && recv_a_count < 5);
        let cmsg = fifo_out_1.first;
        fifo_out_1.deq;
        if (cmsg.body matches tagged Tag_Inner {.inner_data, .st, .inner_count, .end_token} 
        &&& inner_data matches tagged Tag_Tile .tile &&& tile == (2 * extend(pack(recv_a_count)))
        &&& st == 0 &&& inner_count == 1 &&& end_token == 0) begin 

            $display("Received correct message at a");
        end else begin 
            $display("ERROR: recv at a: ", fshow(cmsg));
            test_failure();
        end 
        recv_a_count <= recv_a_count + 1;
    endrule 

    Reg#(UInt#(64)) recv_b_count <- mkReg(0);
    rule recv_b if (stage == 2 && recv_b_count < 5);
        let cmsg = fifo_out_2.first;
        fifo_out_2.deq;
        // 5th message (recv_b_count==4) is tile 9 with st=1, end_token=1 (last message)
        let is_last = (recv_b_count == 4);
        if (!is_last) begin
            if (cmsg.body matches tagged Tag_Inner {.inner_data, .st, .inner_count, .end_token}
            &&& inner_data matches tagged Tag_Tile .tile &&& tile == (2 * extend(pack(recv_b_count)) + 1)
            &&& st == 0 &&& inner_count == 1 &&& end_token == 0) begin
                $display("Received correct message at b");
            end else begin
                $display("ERROR: recv at b: ", fshow(cmsg));
                test_failure();
            end
        end else begin
            if (cmsg.body matches tagged Tag_Inner {.inner_data, .st, .inner_count, .end_token}
            &&& inner_data matches tagged Tag_Tile .tile &&& tile == 9
            &&& st == 1 &&& inner_count == 1 &&& end_token == 1) begin
                $display("Received correct message at b");
            end else begin
                $display("ERROR: recv at b: ", fshow(cmsg));
                test_failure();
            end
        end
        recv_b_count <= recv_b_count + 1;
    endrule 

    rule fin if (stage == 2 && recv_a_count == 5 && recv_b_count == 5);
        $display("SUCCESS");
        test_success();
    endrule 
    
endmodule