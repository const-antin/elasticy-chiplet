import Parameters::*;
import Types::*;
import FShow::*;
import List::*;
import FIFO::*;
import Types::*;
import Randomizable::*;
import StmtFSM::*;
import Vector::*;
import Operation::*;
import RegFile::*;
import GetPut::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_RANDOMLOAD
    `define DEBUG_RANDOMLOAD_DISPLAY(args) $display args
`else
    `define DEBUG_RANDOMLOAD_DISPLAY(args) if (False) $display args
`endif

module mkRandomOffChipLoad#(UInt#(32) id, List#(Int#(32)) shape, Vector#(0, GetS#(ChannelMessage)) input_fifos, Vector#(1, Put#(ChannelMessage)) output_fifos) (Empty);
    let randomizer <- mkGenericRandomizer;
    Reg#(Int#(32)) ctr <- mkReg(1);
    Reg#(Bool) init <- mkReg(False);
    Reg#(Bool) sent_end <- mkReg(False);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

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
            `DEBUG_RANDOMLOAD_DISPLAY(("Index: %d", ctr));
            `DEBUG_RANDOMLOAD_DISPLAY(("Size: ", fshow(size)));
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
        enq(output_fifos[0], data, "mkRandomOffChipLoad", id, cc, 0);
    endrule
endmodule 

typedef union tagged {
    void Tag_DLS_Uninitialized;
    void Tag_DLS_Waiting;
    StopToken Tag_DLS_Running;
    void Tag_DLS_Finished;
    void Tag_DLS_Finished_And_Sent;
} DynamicLoadState deriving (Bits, Eq, FShow);

module mkDynamicRandomLoad#(UInt#(32) id, List#(Int#(32)) shape, Vector#(1, GetS#(ChannelMessage)) input_fifos, Vector#(1, Put#(ChannelMessage)) output_fifos, StopToken trigger_rank) (Empty);
    GetS#(ChannelMessage) input_fifo = input_fifos[0];
    Put#(ChannelMessage) output_fifo = output_fifos[0];

    let randomizer <- mkGenericRandomizer;
    Reg#(Int#(32)) ctr <- mkReg(1);
    Reg#(DynamicLoadState) state <- mkReg(Tag_DLS_Uninitialized);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    function mul(x, y) = x * y;
    let size = List::sscanl(mul, 1, shape);

    rule disp_state;
        // $display("Current state: %s", fshow(state));
    endrule

    rule init if (state matches tagged Tag_DLS_Uninitialized);
        `DEBUG_RANDOMLOAD_DISPLAY(("Dynamic Random Load initialized"));
        randomizer.cntrl.init();
        state <= Tag_DLS_Waiting;
    endrule

    // rule peek_load;
    //     $display("Dynamic load peek: %s", fshow(input_fifo.first));
    // endrule

    rule kickoff if (state matches tagged Tag_DLS_Waiting);
        print_debug(cc, "mkDynamicRandomLoad", id);

        if (input_fifo.first matches tagged Tag_EndToken) begin
            state <= Tag_DLS_Finished;
        end else if (input_fifo.first matches tagged Tag_Data .data) begin
            if (tpl_2(data) >= trigger_rank) begin
                ctr <= 1;
                state <= Tag_DLS_Running (tpl_2(input_fifo.first.Tag_Data));
            end 
            input_fifo.deq;
        end
    endrule

    rule run if (state matches tagged Tag_DLS_Running .input_st);
        print_debug(cc, "mkDynamicRandomLoad", id);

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
                st = st + input_st - trigger_rank;
            end
            let payload <- randomizer.next();
            let data = Tag_Data(tuple2(Tag_Tile(payload), st));
            enq(output_fifo, data, "mkDynamicRandomLoad", id, cc, 0);
        end
    endrule

    rule finish if (state == Tag_DLS_Finished);
        print_debug(cc, "mkDynamicRandomLoad", id);

        enq(output_fifo, tagged Tag_EndToken, "mkDynamicRandomLoad", id, cc, 0);
        state <= Tag_DLS_Finished_And_Sent;
    endrule
endmodule

// TODO: Move into its own file
interface FileSelectGen_IFC#(numeric type num_experts);
endinterface

module mkFileSelectGen#(UInt#(32) id, UInt#(32) num_experts, UInt#(32) num_entries, String filename, Vector#(0, GetS#(ChannelMessage)) inputs, Vector#(1, Put#(ChannelMessage)) outputs) (FileSelectGen_IFC#(num_experts));
    Reg#(UInt#(32)) ctr <- mkReg(0);
    Reg#(UInt#(64)) cc <- mkReg(0);
    Reg#(Bool) init <- mkReg(False);

    // Idea: Each now has a bitmap for the experts and a stop token in 8 bit format
    RegFile#(UInt#(32), Bit#(TAdd#(num_experts, 8))) expert_selection <- mkRegFileLoad(filename, 0, num_entries);

    let fsm <- mkFSM (
        par
            seq
                while (ctr < num_entries)
                    action
                            ctr <= ctr + 1;
                            let expert_and_st = expert_selection.sub(ctr);
                            Bit#(num_experts) expert = expert_and_st[num_experts+7:8];
                            let st_packed = expert_and_st[7:0];
                            StopToken st = unpack(extend(st_packed));
                            enq(outputs[0], tagged Tag_Data tuple2(tagged Tag_Selector(resize(expert)), st), "mkFileSelectGen", id, cc, 0);
                    endaction
                action
                    enq(outputs[0], tagged Tag_EndToken, "mkFileSelectGen", id, cc, 0);
                endaction 
            endseq 
            action
                cc <= cc + 1;
            endaction
        endpar
    );

    Reg#(Bool) going <- mkReg(False);
    rule start (!going);
        going <= True;
        fsm.start;
    endrule
endmodule

module mkRandomSelectGen#(UInt#(32) id, Int#(32) num_experts, Vector#(0, GetS#(ChannelMessage)) inputs, Vector#(1, Put#(ChannelMessage)) outputs) (Empty);
    let randomizer <- mkConstrainedRandomizer(0, (2 << num_experts) - 1);
    Reg#(Bool) init <- mkReg(False);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule go if (!init);
        randomizer.cntrl.init();
    endrule

    rule next;
        Selector next <- randomizer.next();
        enq(outputs[0], tagged Tag_Data tuple2(tagged Tag_Selector(next), 0), "mkRandomSelectGen", id, cc, 0);
    endrule
endmodule

module mkRandomOffChipLoadTest (Empty);
    List#(Int#(32)) l = Cons(4, Cons(2, Cons(3, Nil)));
    FIFO#(ChannelMessage) fifo <- mkFIFO;
    let offchipload <- mkRandomOffChipLoad(1, l, nil, cons(toPut(fifo), nil));

    rule drain;
        fifo.deq;
        `DEBUG_RANDOMLOAD_DISPLAY(("Received tile: ", fshow(tpl_2(fifo.first.Tag_Data))));
    endrule
endmodule

module mkDynamicRandomLoadTest (Empty);
    List#(Int#(32)) l = Cons(1, Cons(2, Cons(1, Nil)));
    let in <- mkFIFO;
    let out <- mkFIFO;
    let dload <- mkDynamicRandomLoad(2, l, cons(fifoToGetS(in), nil), cons(toPut(out), nil), 0);
    
    Reg#(Int#(32)) i <- mkReg(0);

    let fsm <- mkAutoFSM (
        par
            seq 
                action
                    in.enq(tagged Tag_Data tuple2(Tag_Ref (unpack(0)), 0));
                    `DEBUG_RANDOMLOAD_DISPLAY(("Put tile with ref 0"));
                endaction
                action
                    in.enq(tagged Tag_Data tuple2(Tag_Ref (unpack(1)), 1));
                    `DEBUG_RANDOMLOAD_DISPLAY(("Put tile with ref 1"));
                endaction
                action
                    in.enq(tagged Tag_EndToken);
                    `DEBUG_RANDOMLOAD_DISPLAY(("Put end token"));
                endaction
            endseq
            seq
                action
                    let t = in.first;
                    in.deq;
                    if (t matches tagged Tag_Data .td &&& tpl_2(td) == 1) begin
                        // nothing 
                    end else begin
                        `DEBUG_RANDOMLOAD_DISPLAY(("Error: Expected tile with ref 1, got", fshow(t)));
                        $finish(-1);
                    end 
                endaction
                action
                    let t = in.first;
                    in.deq;
                    if (t matches tagged Tag_Data .td &&& tpl_2(td) == 3) begin
                        // nothing 
                    end else begin
                        `DEBUG_RANDOMLOAD_DISPLAY(("Error: Expected tile with ref 3, got", fshow(t)));
                        $finish(-1);
                    end 
                endaction
                action
                    let t = in.first;
                    in.deq;
                    if (t matches tagged Tag_Data .td &&& tpl_2(td) == 1) begin
                        // nothing 
                    end else begin
                        `DEBUG_RANDOMLOAD_DISPLAY(("Error: Expected tile with ref 1, got", fshow(t)));
                        $finish(-1);
                    end 
                endaction
                action
                    let t = in.first;
                    in.deq;
                    if (t matches tagged Tag_Data .td &&& tpl_2(td) == 4) begin
                        // nothing 
                    end else begin
                        `DEBUG_RANDOMLOAD_DISPLAY(("Error: Expected tile with ref 4, got", fshow(t)));
                        $finish(-1);
                    end 
                endaction
                action
                    let t = in.first;
                    in.deq;
                    if (t matches tagged Tag_EndToken) begin
                        `DEBUG_RANDOMLOAD_DISPLAY(("Received end token"));
                    end else begin
                        `DEBUG_RANDOMLOAD_DISPLAY(("Error: Expected end token, got", fshow(t)));
                        $finish(-1);
                    end
                endaction
                
            endseq 
        endpar
    );
endmodule

module mkLongDynamicRandomLoadTest (Empty);
    let in <- mkFIFO;
    let out <- mkFIFO;
    Empty l <- mkDynamicRandomLoad(125, Cons(2, Cons(1, Cons(4, Cons(8, Nil)))), cons(fifoToGetS(in), nil), cons(toPut(out), nil), 2);

    
    Reg#(Int#(32)) i <- mkReg(0);

    let fsm <- mkAutoFSM (
        par
            seq 
                action
                    in.enq(tagged Tag_Data tuple2(Tag_Ref (unpack(0)), 0));
                    `DEBUG_RANDOMLOAD_DISPLAY(("Put tile with ref 0 / Should be discarded"));
                endaction
                action
                    in.enq(tagged Tag_Data tuple2(Tag_Ref (unpack(0)), 2));
                    `DEBUG_RANDOMLOAD_DISPLAY(("Put tile with ref 2"));
                endaction
            endseq
            seq
                while (True)
                    action
                            out.deq;
                            `DEBUG_RANDOMLOAD_DISPLAY((fshow(out.first)));
                    endaction  
            endseq 
        endpar
    );
endmodule


module mkFileSelectGenTest (Empty);
    let num_elements = 128;

    let fifo <- mkFIFO;
    FileSelectGen_IFC#(8) fsgen <- mkFileSelectGen(1, 8, num_elements, "expert_selection_onehot.hex", nil, cons(toPut(fifo), nil));

    let fsm <- mkAutoFSM(
        seq
            repeat (num_elements)
                action
                    `DEBUG_RANDOMLOAD_DISPLAY(("Got %b", tpl_1(fifo.first.Tag_Data).Tag_Selector));
                    fifo.deq;
                endaction 
            action
                `DEBUG_RANDOMLOAD_DISPLAY(("Got ", fshow(fifo.first)));
                fifo.deq;
            endaction 
        endseq 
    );
endmodule