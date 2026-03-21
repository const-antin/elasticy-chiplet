package AllocationTracker;

import Vector::*;
import RegFile::*;
import Types::*;
import Parameters::*;

interface AllocationTracker#(numeric type num_resources, numeric type num_slots);
    method Maybe#(UInt#(TLog#(num_resources))) lookup(GlobalPortID id);
    method Maybe#(UInt#(TLog#(num_resources))) lookup2(GlobalPortID id);
    method Maybe#(UInt#(TLog#(num_resources))) lookup3(GlobalPortID id);
    method Maybe#(UInt#(TLog#(num_resources))) lookup4(GlobalPortID id);
    method Vector#(num_resources, Bool) allMappedValid();
    method Maybe#(GlobalPortID) getMapping(UInt#(TLog#(num_resources)) idx);
    method Action setMapping(UInt#(TLog#(num_resources)) idx, Maybe#(GlobalPortID) val);
    method Action updateStreamToResource(UInt#(TLog#(num_slots)) slot, Maybe#(UInt#(TLog#(num_resources))) val);
    method Bool isAllocated(StreamID sid);
endinterface

module mkAllocationTracker(AllocationTracker#(num_resources, num_slots))
    provisos (Add#(1, a__, num_resources),
              Add#(1, b__, num_slots),
              Add#(c__, TLog#(num_slots), 16));

    Vector#(num_resources, Reg#(Maybe#(GlobalPortID))) presently_mapped <- replicateM(mkReg(tagged Invalid));
    RegFile#(UInt#(TLog#(num_slots)), Maybe#(UInt#(TLog#(num_resources)))) stream_to_resource <- mkRegFileFull;

    function Maybe#(UInt#(TLog#(num_resources))) do_lookup(GlobalPortID id);
        let raw = stream_to_resource.sub(truncate(id.sid.id));
        if (raw matches tagged Valid .ri) begin
            Maybe#(GlobalPortID) pm = tagged Invalid;
            for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
                if (ri == fromInteger(i)) pm = presently_mapped[i];
            if (pm matches tagged Valid .mapped &&& mapped.sid == id.sid)
                return tagged Valid ri;
            else
                return tagged Invalid;
        end else
            return tagged Invalid;
    endfunction

    method Maybe#(UInt#(TLog#(num_resources))) lookup(GlobalPortID id) = do_lookup(id);
    method Maybe#(UInt#(TLog#(num_resources))) lookup2(GlobalPortID id) = do_lookup(id);
    method Maybe#(UInt#(TLog#(num_resources))) lookup3(GlobalPortID id) = do_lookup(id);
    method Maybe#(UInt#(TLog#(num_resources))) lookup4(GlobalPortID id) = do_lookup(id);

    method Vector#(num_resources, Bool) allMappedValid();
        Vector#(num_resources, Bool) result = ?;
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
            result[i] = isValid(presently_mapped[i]);
        return result;
    endmethod

    method Maybe#(GlobalPortID) getMapping(UInt#(TLog#(num_resources)) idx);
        Maybe#(GlobalPortID) result = tagged Invalid;
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
            if (idx == fromInteger(i)) result = presently_mapped[i];
        return result;
    endmethod

    method Action setMapping(UInt#(TLog#(num_resources)) idx, Maybe#(GlobalPortID) val);
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
            if (idx == fromInteger(i)) presently_mapped[i] <= val;
    endmethod

    method Action updateStreamToResource(UInt#(TLog#(num_slots)) slot, Maybe#(UInt#(TLog#(num_resources))) val);
        stream_to_resource.upd(slot, val);
    endmethod

    method Bool isAllocated(StreamID sid);
        let raw = stream_to_resource.sub(truncate(sid.id));
        if (raw matches tagged Valid .ri) begin
            Maybe#(GlobalPortID) pm = tagged Invalid;
            for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
                if (ri == fromInteger(i)) pm = presently_mapped[i];
            if (pm matches tagged Valid .mapped &&& mapped.sid == sid)
                return True;
            else
                return False;
        end else
            return False;
    endmethod
endmodule

endpackage
