import Types::*;
import FIFOF::*;
import FIFO::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Connectable::*;
import CommitToFIFO::*;
import CommitIfc::*;

module mkPipelineCU# (
    FIFOF#(ChannelMessage) input_fifo,
    FIFOF#(ChannelMessage) output_fifo,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Integer position
) (Empty); 

    rule compute_or_passthrough if (input_fifo.notEmpty);
        if (isValid(my_id) &&& my_id.Valid == input_fifo.first.id &&& 
            input_fifo.first.body matches tagged Tag_Inner .data &&& tpl_3(data) == fromInteger(position)
        ) begin

            $display("Computing at position ", fromInteger(position));
            let msg = input_fifo.first;
            let tile = tpl_1(msg.body.Tag_Inner).Tag_Tile;
            $display("Original tile: ", fshow(tile));
            tile = tile + 1;
            $display("Resulting tile: ", fshow(tile));
            msg.body = tagged Tag_Inner tuple3(tagged Tag_Tile tile, tpl_2(data), tpl_3(data) + 1);
            input_fifo.deq;
            output_fifo.enq(msg);
        end else begin

            $display("Passthrough at position ", fromInteger(position));
            let msg = input_fifo.first;
            input_fifo.deq;
            output_fifo.enq(msg);
        end
    endrule
endmodule

interface ModernSCUIfc; 
    interface RecvCommit#(ChannelMessage) rcv;
    interface SendCommit#(ChannelMessage) snd;
    method Action reconfigure(GlobalPortID new_id);
endinterface

module mkModernSCU(ModernSCUIfc);
    RecvCommitToFIFOF#(ChannelMessage) recv <- mkRecvCommitToFIFOF;
    FIFOFToSendCommit#(ChannelMessage) send <- mkFIFOFToSendCommit;
    
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);

    FIFOF#(GlobalPortID) pre_buffer <- mkPipelineFIFOF;
    FIFOF#(ChannelMessage) inner_fifo <- mkPipelineFIFOF;
    FIFOF#(ChannelMessage) inner_fifo_2 <- mkPipelineFIFOF;
    FIFOF#(ChannelMessage) output_fifo <- mkPipelineFIFOF;

    PulseWire send_pulse <- mkPulseWire;
    let pipeline_cu <- mkPipelineCU(inner_fifo, inner_fifo_2, id, 0);
    let pipeline_cu_2 <- mkPipelineCU(inner_fifo_2, output_fifo, id, 1);
    
    rule forward if (!send_pulse);
        if (pre_buffer.notEmpty) begin 
            inner_fifo.enq(ChannelMessage {body: tagged Tag_Divider, id: pre_buffer.first});
            pre_buffer.deq;
        end else if (recv.fifof.notEmpty) begin 

            if (recv.fifof.first.body matches tagged Tag_Config) begin 
                // display
                $display("Got config back: ");
                recv.fifof.deq;
            end else if (recv.fifof.first.body matches tagged Tag_Divider) begin 
                $display("Got divider back: ");
                recv.fifof.deq;
            end else begin 
                let msg = recv.fifof.first;
                recv.fifof.deq;
                msg.body = tagged Tag_Inner tuple3(tpl_1(msg.body.Tag_Data), tpl_2(msg.body.Tag_Data), 0);
                inner_fifo.enq(msg);
            end 
        end
    endrule 

    rule send_out if (!send_pulse && isValid(id)); 
        // Message is a divider -> must be forwarded to preemption table
        if (output_fifo.first.body matches tagged Tag_Divider) begin 
            send.fifof.enq(output_fifo.first);
            output_fifo.deq;
        end
        // Message has wrong ID -> must be forwarded to preemption table
        else if (output_fifo.first.id != id.Valid) begin 
            let element = output_fifo.first;
            send.fifof.enq(element);
            output_fifo.deq;
        end
        // Message has node ID -> is an actual output
        else if (output_fifo.first.body matches tagged Tag_Inner .data &&& output_fifo.first.id == id.Valid) begin 
            let element = output_fifo.first;
            element.body = tagged Tag_Data tuple2(tpl_1(data), tpl_2(data));
            send.fifof.enq(element);
            output_fifo.deq;
        end
    endrule 

    method Action reconfigure(GlobalPortID new_id);
        id <= tagged Valid new_id;
        if (isValid(id)) begin 
            pre_buffer.enq(id.Valid);
            send.fifof.enq(ChannelMessage {body: tagged Tag_Config, id: id.Valid});
        end
    endmethod

    interface SendCommit snd = send.send;
    interface RecvCommit rcv = recv.recv;
endmodule

module mkModernSCUTest (Empty); 

    FIFOFToSendCommit#(ChannelMessage) input_to_scu <- mkFIFOFToSendCommit;
    RecvCommitToFIFOF#(ChannelMessage) output_from_scu <- mkRecvCommitToFIFOF;

    FIFOF#(ChannelMessage) loopback <- mkSizedFIFOF(3);

    let scu <- mkModernSCU;
    mkAutoFSM(
        par 
            seq
                $display("Starting test");
                scu.reconfigure(unpack(0));
                input_to_scu.fifof.enq(ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 0), id: unpack(0)});
                scu.reconfigure(unpack(1));
                input_to_scu.fifof.enq(ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile 1, 0), id: unpack(1)});
                noAction();
                noAction();
                scu.reconfigure(unpack(0));
                noAction();
                while (True) action 
                    let msg = loopback.first;
                    loopback.deq;
                    input_to_scu.fifof.enq(msg);
                endaction
                $display("Done with sending inputs");
            endseq
            seq 
                while (True) seq action 
                    let msg = output_from_scu.fifof.first;
                    output_from_scu.fifof.deq;
                    let id = pack(msg.id);
                    if (id == 0) begin
                        if (msg.body matches tagged Tag_Data .d) begin 

                        end else begin 
                            loopback.enq(msg);
                            $display("Sent into loopback");
                        end 
                    end
                    $display("Output: ", fshow(msg));
                endaction endseq
            endseq
        endpar 
    );

    mkConnection(input_to_scu.send, scu.rcv);
    mkConnection(scu.snd, output_from_scu.recv);
endmodule