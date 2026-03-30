package SchedulerReadyFIFOs;

import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Types::*;
import Parameters::*;

typedef Tuple2#(GlobalPortID, UInt#(16)) SchedulerReadyEntry;

interface SchedulerReadyFIFOs#(numeric type num_resources);
    method Vector#(num_resources, Maybe#(SchedulerReadyEntry)) allHeadMaybe();
    method Action deq(UInt#(TLog#(num_resources)) idx);
    method Action enq(UInt#(TLog#(num_resources)) idx, SchedulerReadyEntry item);
    method Bool allNotFull();
    method Bool anyNotEmpty();
endinterface

module mkSchedulerReadyFIFOs(SchedulerReadyFIFOs#(num_resources))
    provisos (Add#(1, a__, num_resources));

    Vector#(num_resources, FIFOF#(SchedulerReadyEntry)) fifos
        <- replicateM(mkSizedFIFOF(valueOf(MAX_STREAM_IDS_PER_TYPE)));

    method Vector#(num_resources, Maybe#(SchedulerReadyEntry)) allHeadMaybe();
        function Maybe#(SchedulerReadyEntry) getHead(FIFOF#(SchedulerReadyEntry) f);
            return f.notEmpty ? tagged Valid f.first : tagged Invalid;
        endfunction
        return map(getHead, fifos);
    endmethod

    method Action deq(UInt#(TLog#(num_resources)) idx);
        fifos[idx].deq;
    endmethod

    method Action enq(UInt#(TLog#(num_resources)) idx, SchedulerReadyEntry item);
        fifos[idx].enq(item);
    endmethod

    method Bool allNotFull();
        function Bool isFull(FIFOF#(SchedulerReadyEntry) f) = f.notFull;
        return all(id, map(isFull, fifos));
    endmethod

    method Bool anyNotEmpty();
        function Bool isNE(FIFOF#(SchedulerReadyEntry) f) = f.notEmpty;
        return any(id, map(isNE, fifos));
    endmethod
endmodule

endpackage
