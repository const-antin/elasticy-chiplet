import Types::*;
import FIFOF::*;
import FIFO::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Connectable::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Reconfigurable_COMPUTE_DIRECT::*;
import ActivityTypes::*;
import Parameters::*;
import Configs::*;
import Reconfigurable_Any::*;

interface PipelineCU;
    method Bool active();
endinterface 

module mkPipelineCU# (
    FIFOF#(ChannelMessage) input_fifo,
    FIFOF#(ChannelMessage) output_fifo,
    Reg#(Maybe#(GlobalPortID)) my_id,
    PulseWire reconfiguring,
    Integer position
) (PipelineCU); 

    Wire#(Bool) is_active <- mkDWire(False);

    rule compute_or_passthrough if (input_fifo.notEmpty &&! reconfiguring);
        is_active <= True;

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

    method Bool active();
        return is_active;
    endmethod
endmodule

interface ModernSCU; 
    interface RecvCommit#(ChannelMessage) rcv;
    interface SendCommit#(Tuple2#(ChannelMessage, Bool)) snd; // (message, to_preempt)
    method ActionValue#(Bool) reconfigure_me(ReconfigurableCOMPUTE_DIRECT_Config new_config);
    method ActionValue#(GlobalPortID) get_configuration();
    method NodeState get_activity();

    method StreamID unblock_token_out();
endinterface

(* synthesize *)
module mkModernSCU(ModernSCU);
    RecvCommitToFIFOF#(ChannelMessage) recv <- mkRecvCommitToFIFOF;
    FIFOFToSendCommit#(Tuple2#(ChannelMessage, Bool)) send <- mkFIFOFToSendCommit;
    
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);
    Reg#(Maybe#(GlobalPortID)) target <- mkRegU;

    FIFOF#(ChannelMessage) inner_fifo <- mkPipelineFIFOF;
    FIFOF#(ChannelMessage) inner_fifo_2 <- mkPipelineFIFOF;
    FIFOF#(ChannelMessage) output_fifo <- mkPipelineFIFOF;
    FIFOF#(StreamID) unblock_token_out_fifo <- mkPipelineFIFOF;

    PulseWire send_pulse <- mkPulseWire;
    let pipeline_cu <- mkPipelineCU(inner_fifo, inner_fifo_2, id, send_pulse, 0);
    let pipeline_cu_2 <- mkPipelineCU(inner_fifo_2, output_fifo, id, send_pulse, 1);

    FIFOF#(GlobalPortID) configuration_send <- mkPipelineFIFOF;

    rule forward if (!send_pulse);
        if (recv.fifof.notEmpty) begin 

            if (recv.fifof.first.body matches tagged Tag_State .state) begin 
                // display
                $display("Got config back: ");
                recv.fifof.deq;
            end else if (recv.fifof.first.body matches tagged Tag_Divider) begin 
                $display("Got divider back: ");
                recv.fifof.deq;
                configuration_send.enq(id.Valid);
            end else if (recv.fifof.first.body matches tagged Tag_Unblock .sid) begin 
                unblock_token_out_fifo.enq(sid);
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
            send.fifof.enq(tuple2(output_fifo.first, True));
            output_fifo.deq;
        end

        // Message has wrong ID -> must be forwarded to preemption table
        else if (output_fifo.first.id != id.Valid) begin 
            let element = output_fifo.first;
            send.fifof.enq(tuple2(element, True));
            output_fifo.deq;
        end

        // Message has node ID -> is an actual output. We want to send this into
        // a target unit.
        else if (output_fifo.first.body matches tagged Tag_Inner .data &&& output_fifo.first.id == id.Valid) begin 
            output_fifo.deq;
            if (isValid(target)) begin 
                let element = output_fifo.first;
                element.body = tagged Tag_Data tuple2(tpl_1(data), tpl_2(data));
                element.id = target.Valid;
                $display("Rewrote element target to ", fshow(element.id));
                send.fifof.enq(tuple2(element, False));
            end else begin 
                $display("Swallowing this one");
            end 
        end else begin 
            $display("I don't know what to do with output element ", fshow(output_fifo.first));
        end 
    endrule 

    method ActionValue#(Bool) reconfigure_me(ReconfigurableCOMPUTE_DIRECT_Config new_config);
        $display("Reconfiguring SCU to ", fshow(new_config));
        target <= new_config.targets[0];
        $display("Targets incoming in reconfigure_me: ", fshow(new_config.targets));
        $display("Target set to ", fshow(new_config.targets[0]));
        id <= tagged Valid GlobalPortID {sid: new_config.id, pid: 0};
        if (isValid(id)) begin 
            $display("Enqueueing into pre-buffer: ", fshow(id.Valid));
            send.fifof.enq(tuple2(ChannelMessage {body: tagged Tag_State unpack(0), id: id.Valid}, True));
        end
        send_pulse.send();
        return False;
    endmethod

    interface SendCommit snd = send.send;
    interface RecvCommit rcv = recv.recv;

    method ActionValue#(GlobalPortID) get_configuration() if (!inner_fifo.notEmpty);
        $display("Getting configuration");
        configuration_send.deq;
        return configuration_send.first;
    endmethod

    method NodeState get_activity(); 
        if (pipeline_cu.active() || pipeline_cu_2.active()) begin 
            return Active;
        end else begin 
            return Idle;
        end
    endmethod 
endmodule

module mkModernSCUTest (Empty); 

    FIFOFToSendCommit#(ChannelMessage) input_to_scu <- mkFIFOFToSendCommit;
    RecvCommitToFIFOF#(Tuple2#(ChannelMessage, Bool)) output_from_scu <- mkRecvCommitToFIFOF;

    FIFOF#(ChannelMessage) loopback <- mkSizedFIFOF(3);

    let scu <- mkModernSCU;
    mkAutoFSM(
        par 
            seq
                $display("Starting test");
                action let x <- scu.reconfigure_me(unpack(0)); endaction
                input_to_scu.fifof.enq(ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 0), id: unpack(0)});
                action let x <- scu.reconfigure_me(unpack(1)); endaction
                input_to_scu.fifof.enq(ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile 1, 0), id: unpack(1)});
                noAction();
                noAction();
                action let x <- scu.reconfigure_me(unpack(0)); endaction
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
                    let {msg, to_preempt} = output_from_scu.fifof.first;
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