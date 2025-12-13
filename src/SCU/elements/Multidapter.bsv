import Vector::*;
import Types::*;
import FIFOF::*;
import CommitIfc::*;
import FShow::*;
import StmtFSM::*;

typedef UInt#(32) CT;

interface SelectablePassThrough_IFC;
    interface RecvCommit#(CT) recv;
    interface SendCommit#(Maybe#(CT)) send;

    method Action set_select(Bool select);
endinterface

module mkSelectablePassThrough (SelectablePassThrough_IFC);
    Reg#(Bool) select <- mkReg(False);
    Wire#(Maybe#(CT)) data <- mkDWire(tagged Invalid);
    PulseWire accept <- mkPulseWire;

    interface RecvCommit recv;
        method Action datain(CT msg);
            if (select) begin
                data <= tagged Valid msg;
            end
        endmethod
        method Bool accept();
            return accept;
        endmethod
    endinterface

    interface SendCommit send;
        method Maybe#(CT) dataout();
            return data;
        endmethod

        method Action ack();
            accept.send();
        endmethod
    endinterface

    method Action set_select(Bool select_);
        select <= select_;
    endmethod
endmodule

typedef 4 NUM_COMPUTE_TYPES; 
typedef 4 NUM_INPUTS;

module mkMultidapter#(
    Vector#(NUM_INPUTS, FIFOF#(CT)) input_fifos,
    FIFOF#(CT) output_fifo,
    Reg#(Vector#(4, Bool)) select,
    Reg#(Vector#(NUM_INPUTS, UInt#(TLog#(NUM_INPUTS)))) input_demux
) (Empty);

    Vector#(NUM_INPUTS, Vector#(4, SelectablePassThrough_IFC)) selectable_pass_throughs <- replicateM(replicateM(mkSelectablePassThrough));
    Reg#(Bool) passed <- mkReg(False);

    function input_fifo_qualifies_for_passthrough = True;

    function demux_fifo(fifos, index); 
        let r = tagged Invalid;
        if (fifos[index].notEmpty) begin 
            r = tagged Valid fifos[index].first;
        end
        return r;
    endfunction

    rule attach; 
        Vector#(NUM_INPUTS, Maybe#(CT)) fifos_demuxed = genWith(demux_fifo);
    
        if (input_fifo.notEmpty) begin
            for (UInt#(32) i = 0; i < NUM_INPUTS; i = i + 1) begin
                for (UInt#(32) j = 0; j < 4; j = j + 1) begin
                    if (isValid(fifos_demuxed[i][j])) begin
                        selectable_pass_throughs[i][j].recv.datain(fifos_demuxed[i].Valid);
                    end
                end
            end
        end
    endrule 

    rule detach;
        Maybe#(CT) data = tagged Invalid;
        for (UInt#(32) i = 0; i < 4; i = i + 1) begin    
            if (output_fifo.notFull &&& !isValid(data)) begin
                data = selectable_pass_throughs[i].send.dataout();
                selectable_pass_throughs[i].send.ack();
            end
        end
        if (!isValid(data) && input_fifo_qualifies_for_passthrough) begin 
            data = tagged Valid input_fifo.first;
            passed <= True;
        end 
        if (isValid(data)) begin
            output_fifo.enq(data.Valid);
        end
    endrule 

    function Bool has_accepted(SelectablePassThrough_IFC pt) = pt.recv.accept;

    rule deq; 
        if (pack(map(has_accepted, selectable_pass_throughs)) > 0 || input_fifo_qualifies_for_passthrough) begin
            input_fifo.deq();
        end 
    endrule

endmodule

module mkMultiAdapterSmokeTest(Empty);

    FIFOF#(CT) input_fifo <- mkFIFOF;
    FIFOF#(CT) output_fifo <- mkFIFOF;
    Reg#(Vector#(4, Bool)) select <- mkReg(replicate(False));

    let multidapter <- mkMultidapter(input_fifo, output_fifo, select);

    mkAutoFSM(
        seq
            input_fifo.enq(1);
            select[0] <= True;
            $display("Output: ", fshow(output_fifo.first));
            output_fifo.deq;
        endseq
    );
endmodule 