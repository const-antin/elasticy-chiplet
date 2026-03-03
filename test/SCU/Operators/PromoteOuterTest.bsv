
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
import PromoteOuter::*;

module mkPromoteOuterSmokeTest (Test);
    let r <- mkPromoteOuter(0);

    rule fin;
        test_success();
    endrule
endmodule

module mkPromoteOuterTest (Test);
    let r <- mkPromoteOuter(0);

    FIFOF#(ChannelMessage) fifo_in_0 <- mkPipelineFIFOF;
    FIFOF#(ChannelMessage) fifo_in_1 <- mkPipelineFIFOF;
    FIFOF#(ChannelMessage) fifo_out <- mkPipelineFIFOF;

    mkConnection(fifo_in_0, r.recv_1);
    mkConnection(fifo_in_1, r.recv_2);

    Reg#(UInt#(64)) stage <- mkReg(0);

    // FIFO dequeue logic 
    rule dequeue_output_fifo;
        if (r.send.dataout() matches tagged Valid .cmsg) begin
            fifo_out.enq(cmsg);
        end 
        r.send.ack();
    endrule 

    rule configure if (stage == 0);
        Vector#(2, UInt#(TLog#(NUM_PORTS))) input_idx = replicate(0);
        input_idx[0] = 0;
        input_idx[1] = 1;
        let x <- r.set_new_config(tagged Valid tagged Tag_PromoteOuter PromoteOuterConfig {
            input_idx: input_idx,
            output_idx: 0
        });
        stage <= stage + 1;
    endrule 

    rule set_default_config if (stage == 1);
        r.set_default_config();
        stage <= stage + 1;
    endrule 


    Reg#(UInt#(64)) sent_count <- mkReg(0);
    rule send_message if (stage == 2 && sent_count < 10);
        ChannelMessage cmsg;
        if (sent_count < 9) begin 
            cmsg = ChannelMessage {
                body: tagged Tag_Inner tuple4(tagged Tag_Tile extend(pack(sent_count)), 0, 0, 0),
                id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 },
                ctr: 0
            };
        end else begin 
            cmsg = ChannelMessage {
                body: tagged Tag_Inner tuple4(tagged Tag_EndToken, 0, 0, 1),
                id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 },
                ctr: 0
            };
        end 

        if (sent_count % 2 == 0) begin 
            fifo_in_0.enq(cmsg);
        end else begin 
            fifo_in_1.enq(cmsg);
        end 
        // $display("sent: ", fshow(cmsg));
        sent_count <= sent_count + 1;
    endrule 
    
    Reg#(UInt#(64)) recv_count <- mkReg(0);
    rule recv_message if (stage == 2);
        let cmsg = fifo_out.first;
        fifo_out.deq;
        if (recv_count < 8) begin 
            if (cmsg.body matches tagged Tag_Inner {.inner_data, .st, .inner_count, .end_token} 
            &&& inner_data matches tagged Tag_Tile .tile &&& tile == extend(pack(recv_count))
            &&& st == 0 &&& inner_count == 1 &&& end_token == 0) begin end else begin 
                // $display("ERROR: recv: ", fshow(cmsg));
                let cmsg_expected = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile extend(pack(recv_count)), 0, 1, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 },
                    ctr: 0
                };
                // $display("expected: ", fshow(cmsg_expected));
                test_failure();
            end 
        end else begin 
            if (cmsg.body matches tagged Tag_Inner {.inner_data, .st, .inner_count, .end_token} 
            &&& inner_data matches tagged Tag_Tile .tile &&& tile == extend(pack(recv_count))
            &&& st == 1 &&& inner_count == 1 &&& end_token == 1) begin end else begin 
                $display("ERROR: recv: ", fshow(cmsg));
                let cmsg_expected = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile extend(pack(recv_count)), 1, 1, 1),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 },
                    ctr: 0
                };
                $display("expected: ", fshow(cmsg_expected));
                test_failure();
            end 
            $display("SUCCESS");
            test_success();
        end 
        // $display("output: ", fshow(cmsg));
        recv_count <= recv_count + 1;
    endrule 
    
endmodule