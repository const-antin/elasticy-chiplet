import FIFO::*;
import FIFOF::*;

typedef union tagged {
    void Tag_Drained,
    UInt#(1) Tag_Data
} ChannelMessageBody;

typedef struct {
    ChannelMessageBody body;
    UInt#(32) id; 
} ChannelMessage;

typedef struct {
    UInt#(32) opcode;
} Configuration;

typedef 1 NUM_RESOURCES;
typedef TLog#(NUM_RESOURCES) RESOURCE_ID_T;
typedef 5 NUM_STREAMS;
typedef 4 NUM_INPUTS;
typedef 4 NUM_OUTPUTS;

module mkInterconnect#(
    Vector#(NUM_RESOURCES, Vector#(NUM_OUTPUTS, ChannelMessage)) outputs,
    Vector#(NUM_RESOURCES, Vector#(NUM_INPUTS, ChannelMessage)) inputs,
    Scheduler_IFC#(NUM_RESOURCES) scheduler
);
    rule mkAutoFSM ( 
        while (True) par 
            for (Int#(32) i = 0; i < NUM_RESOURCES; i = i + 1) begin 
                for (Int#(32) j = 0; j < NUM_INPUTS; i = i + 1) begin
                    let input = inputs[i][j].first;
                    let target = scheduler.request_node(i.id);
                    outputs[target][j].enq(input);
                    input.deq;
                end
            end 
        endpar 
    )
endmodule 

interface Scheduler_IFC#(numeric type num_resources);
    method ActionValue#(ResourceID) request_node(StreamID sid); 
endinterface 

module mkScheduler#(
) (Scheduler_IFC#(num_resources));

    Reg#(Vector#(num_resources, Maybe#(StreamID))) allocation <- replicate(mkReg(tagged Invalid));
    
    function is_empty(x) = x matches tagged Invalid; 

    function matches_sid(x, y) begin 
        Bool m = False;
        if (y matches tagged Valid .yy) begin 
            m |= x == yy;
        end 
        return m;
    end 

    method ActionValue#(ResourceID) request_node(StreamID sid); 
        Reg#(Vector#(num_resources, Maybe#(StreamID))) allocation <- replicate(mkReg(tagged Invalid));
        if (map(matches_sid(sid), allocation) matches tagged Valid .idx) begin 
            return idx;
        end else if (map(is_empty, allocation) matches tagged Valid .idx) begin 
            allocation[idx] <= tagged Valid sid;
            nodes[idx].allocate(sid);
            return idx;
        end else begin 
            // Default strategy: kill the first node.
            nodes[idx].allocate(sid);
            allocation[idx] <= tagged Valid sid;
        end 
    endmethod 
endmodule 


module mkBinaryMap#(
    FIFO#(ChannelMessage) a,
    FIFO#(ChannelMessage) b,
    FIFO#(ChannelMessage) out,
    FIFO#(ChannelMessage) topreempt,
    FIFO#(ChannelMessage) frompreempt,
    Wire#(Bool) active,
) (BinaryMap_IFC);
    Reg#(State) state <- mkReg(FIRST_IDLE);
    Reg#(Maybe#(UInt#(32))) my_id <- mkReg(tagged Invalid);
    Reg#(Bool) sent_preempt_divider <- mkReg(tagged Invalid); 

    (* preempts = "compute, idle" *)
    rule compute if (my_id matches tagged Valid .id &&& in.first.id == id && state == CONFIGURED);
        out.enq(in.first);
        in.deq;
        active <= True;
    endrule 

    rule idle;
        active <= False;
    endrule 

    rule topreempt if (state == STORE_PREEMPT);
        if (in.first.sid != my_id) begin 
            topreempt.enq(in.first);
            in.deq;
        end else begin 
            state <= CONFIGURED;
        end
    endrule 

    rule frompreempt if (state == LOAD_PREEMPT);
        if (frompreempt.first.body matches Tag_Data) begin 
            
        end 
    endrule 

    method Action allocate(UInt#(32) id);
        my_id <= tagged Valid id;
        if (my_id matches tagged Valid .v) begin 
            preempt.switch(my_id, my_config);
        end 
    endmethod
endmodule 


module Preemption_Module#(
    FIFO#(Tuple3#(SID, PID, ChannelMessage)) from_flush_input, 
    FIFO#(Tuple3#(SID, PID, ChannelMessage)) from_flush_output,
);
    Vector#(NUM_STREAMS, Vector#(NUM_INPUTS, FIFOF#(ChannelMessage))) preemption_input_buffer <- replicateM(mkFIFO);
    // Vector#(NUM_STREAMS, Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage))) preemption_output_buffer <- replicateM(mkFIFO);
    Vector#(NUM_STERAMS, Reg#(Maybe#(Configuration))) configurations <- replicateM(mkReg(tagged Invalid));

    method ActionValue#(Configuration) switch (SID streamID, Configuration cfg); 
        configurations[cfg.sid] = tagged Valid cfg;
        return configurations[streamID];
    endmethod

    rule flush_input;
        preemption_input_buffer[tpl_1(from_flush_input.first)][tpl_2(from_flush_input.first)].enq(tpl_3(from_flush_input.first))
        from_flush_input.deq;
    endrule 

    // rule flush_output;
    //     preemption_output_buffer[tpl_1(from_flush_output.first)][tpl_2(from_flush_input.first)].enq(tpl_3(from_flush_output.first))
    //     from_flush_output.deq;
    // endrule

    function isFull(x) = !x.notFull
    function anyFull(x) = fold(||, False, isFull);

    rule get_full_stream; // Returns the stream that should be rescheduled next
        let full_stream = findIndex(anyFull, from_flush_input);
    endrule 

    function isNonEmpty(x) = !x.notFull
    function anyNonempty(x) = fold(||, False, isNonEmpty);

    rule get_nonempty_stream;

    endrule 

    
endmodule 