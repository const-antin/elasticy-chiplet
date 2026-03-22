package AllocateFIFOs;

import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;

interface AllocateFIFOs#(numeric type num_resources, type elem_type);
    method Bool allNotFull();
    method Action enq(UInt#(TLog#(num_resources)) idx, elem_type data);
    interface Vector#(num_resources, FIFOF#(elem_type)) fifos;
endinterface

module mkAllocateFIFOs(AllocateFIFOs#(num_resources, elem_type))
    provisos (Add#(1, a__, num_resources), Bits#(elem_type, b__));

    Vector#(num_resources, FIFOF#(elem_type)) internal_fifos <- replicateM(mkPipelineFIFOF);

    method Bool allNotFull();
        function Bool isTrue(Bool x) = x;
        return all(isTrue, map(notFull, internal_fifos));
    endmethod

    method Action enq(UInt#(TLog#(num_resources)) idx, elem_type data);
        select(internal_fifos, idx).enq(data);
    endmethod

    interface fifos = internal_fifos;
endmodule

endpackage
