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
        Bool ok = True;
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
            ok = ok && internal_fifos[i].notFull;
        return ok;
    endmethod

    method Action enq(UInt#(TLog#(num_resources)) idx, elem_type data);
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
            if (idx == fromInteger(i))
                internal_fifos[i].enq(data);
    endmethod

    interface fifos = internal_fifos;
endmodule

endpackage
