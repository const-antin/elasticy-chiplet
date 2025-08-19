import Parameters::*;
import Types::*;
import FShow::*;
import List::*;
import FIFO::*;
import Types::*;
import Randomizable::*;
import StmtFSM::*;
import Vector::*;

module mkRandomOffChipLoad#(List#(Int#(32)) shape, Vector#(0, FIFO#(ChannelMessage)) input_fifos, Vector#(1, FIFO#(ChannelMessage)) output_fifos) (Empty);
    let randomizer <- mkGenericRandomizer;
    Reg#(Int#(32)) ctr <- mkReg(1);
    Reg#(Bool) init <- mkReg(False);
    Reg#(Bool) sent_end <- mkReg(False);

    function mul(x, y) = x * y;
    let size = List::sscanl(mul, 1, shape);

    rule go if (!init);
        randomizer.cntrl.init();
        init <= True;
    endrule

    rule enqueue if (init &&& (ctr <= List::last(size) || !sent_end));
        ChannelMessage data;
        if (ctr > List::last(size)) begin
            data = Tag_EndToken;
            sent_end <= True;
        end else begin
            $display("Index: %d", ctr);
            $display("Size: ", fshow(size));
            StopToken st = 0;
            for (Int#(32) i = 0; i < fromInteger(List::length(shape)); i = i + 1) begin
                if (ctr % size[i] == 0) begin
                    st = st + 1;
                end
            end
            ctr <= ctr + 1;
            let payload <- randomizer.next();
            data = Tag_Data(tuple2(Tag_Tile(payload), st));
        end
        output_fifos[0].enq(data);
    endrule
endmodule 

typedef union tagged {
    void Tag_DLS_Uninitialized;
    void Tag_DLS_Waiting;
    StopToken Tag_DLS_Running;
    void Tag_DLS_Finished;
    void Tag_DLS_Finished_And_Sent;
} DynamicLoadState deriving (Bits, Eq, FShow);

module mkDynamicRandomLoad#(List#(Int#(32)) shape, Vector#(1, FIFO#(ChannelMessage)) input_fifos, Vector#(1, FIFO#(ChannelMessage)) output_fifos) (Empty);
    FIFO#(ChannelMessage) input_fifo = input_fifos[0];
    FIFO#(ChannelMessage) output_fifo = output_fifos[0];

    let randomizer <- mkGenericRandomizer;
    Reg#(Int#(32)) ctr <- mkReg(1);
    Reg#(DynamicLoadState) state <- mkReg(Tag_DLS_Uninitialized);

    function mul(x, y) = x * y;
    let size = List::sscanl(mul, 1, shape);

    rule disp_state;
        // $display("Current state: %s", fshow(state));
    endrule

    rule init if (state matches tagged Tag_DLS_Uninitialized);
        randomizer.cntrl.init();
        state <= Tag_DLS_Waiting;
    endrule

    rule kickoff if (state matches tagged Tag_DLS_Waiting);
        if (input_fifo.first matches tagged Tag_EndToken) begin
            state <= Tag_DLS_Finished;
        end else begin
            input_fifo.deq;
            ctr <= 1;
            state <= Tag_DLS_Running (tpl_2(input_fifo.first.Tag_Data));
        end
    endrule

    rule run if (state matches tagged Tag_DLS_Running .input_st);
        ctr <= ctr + 1;
        if (ctr > List::last(size)) begin
            state <= Tag_DLS_Waiting;
        end else begin
            StopToken st = 0;
            for (Int#(32) i = 0; i < fromInteger(List::length(shape)); i = i + 1) begin
                if (ctr % size[i] == 0) begin
                    st = st + 1;
                end
            end
            if (ctr == List::last(size)) begin // Take rank of input into account.
                st = st + input_st;
            end
            let payload <- randomizer.next();
            let data = Tag_Data(tuple2(Tag_Tile(payload), st));
            output_fifo.enq(data);
        end
    endrule

    rule finish if (state == Tag_DLS_Finished);
        output_fifo.enq(tagged Tag_EndToken);
        state <= Tag_DLS_Finished_And_Sent;
    endrule
endmodule


module mkRandomSelectGen#(Int#(32) num_experts, Vector#(0, FIFO#(ChannelMessage)) inputs, Vector#(1, FIFO#(ChannelMessage)) outputs) (Empty);
    let randomizer <- mkConstrainedRandomizer(0, (2 << num_experts) - 1);
    Reg#(Bool) init <- mkReg(False);

    rule go if (!init);
        randomizer.cntrl.init();
    endrule

    rule next;
        Selector next <- randomizer.next();
        outputs[0].enq(tagged Tag_Data tuple2(tagged Tag_Selector(next), 0));
    endrule
endmodule

module mkRandomOffChipLoadTest (Empty);
    List#(Int#(32)) l = Cons(4, Cons(2, Cons(3, Nil)));
    FIFO#(ChannelMessage) fifo <- mkFIFO;
    let offchipload <- mkRandomOffChipLoad(l, nil, cons(fifo, nil));

    rule drain;
        fifo.deq;
        $display("Received tile: ", fshow(tpl_2(fifo.first.Tag_Data)));
    endrule
endmodule

module mkDynamicRandomLoadTest (Empty);
    List#(Int#(32)) l = Cons(1, Cons(2, Cons(1, Nil)));
    let in <- mkFIFO;
    let out <- mkFIFO;
    let dload <- mkDynamicRandomLoad(l, cons(in, nil), cons(out, nil));
    
    Reg#(Int#(32)) i <- mkReg(0);

    let fsm <- mkAutoFSM (
        par
            seq 
                action
                    in.enq(tagged Tag_Data tuple2(Tag_Ref (unpack(0)), 0));
                    $display("Put tile with ref 0");
                endaction
                action
                    in.enq(tagged Tag_Data tuple2(Tag_Ref (unpack(1)), 1));
                    $display("Put tile with ref 1");
                endaction
                action
                    in.enq(tagged Tag_EndToken);
                    $display("Put end token");
                endaction
            endseq
            seq
                action
                    let t = in.first;
                    in.deq;
                    if (t matches tagged Tag_Data .td &&& tpl_2(td) == 1) begin
                        // nothing 
                    end else begin
                        $display("Error: Expected tile with ref 1, got", fshow(t));
                        $finish(-1);
                    end 
                endaction
                action
                    let t = in.first;
                    in.deq;
                    if (t matches tagged Tag_Data .td &&& tpl_2(td) == 3) begin
                        // nothing 
                    end else begin
                        $display("Error: Expected tile with ref 3, got", fshow(t));
                        $finish(-1);
                    end 
                endaction
                action
                    let t = in.first;
                    in.deq;
                    if (t matches tagged Tag_Data .td &&& tpl_2(td) == 1) begin
                        // nothing 
                    end else begin
                        $display("Error: Expected tile with ref 1, got", fshow(t));
                        $finish(-1);
                    end 
                endaction
                action
                    let t = in.first;
                    in.deq;
                    if (t matches tagged Tag_Data .td &&& tpl_2(td) == 4) begin
                        // nothing 
                    end else begin
                        $display("Error: Expected tile with ref 4, got", fshow(t));
                        $finish(-1);
                    end 
                endaction
                action
                    let t = in.first;
                    in.deq;
                    if (t matches tagged Tag_EndToken) begin
                        $display("Received end token");
                    end else begin
                        $display("Error: Expected end token, got", fshow(t));
                        $finish(-1);
                    end
                endaction
                
            endseq 
        endpar
    );
endmodule