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
            let pm = select(readVReg(presently_mapped), ri);
            if (pm matches tagged Valid .mapped &&& mapped.sid == id.sid)
                return tagged Valid ri;
            else
                return tagged Invalid;
        end else
            return tagged Invalid;
    endfunction

    rule display_mapping;
        $display("Allocation Tracker Mapping:");
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1) begin
            $display("Resource %0d: %s", i, fshow(presently_mapped[i]));
        end
    endrule 

    method Maybe#(UInt#(TLog#(num_resources))) lookup(GlobalPortID id) = do_lookup(id);
    method Maybe#(UInt#(TLog#(num_resources))) lookup2(GlobalPortID id) = do_lookup(id);
    method Maybe#(UInt#(TLog#(num_resources))) lookup3(GlobalPortID id) = do_lookup(id);
    method Maybe#(UInt#(TLog#(num_resources))) lookup4(GlobalPortID id) = do_lookup(id);

    method Vector#(num_resources, Bool) allMappedValid();
        return map(isValid, readVReg(presently_mapped));
    endmethod

    method Maybe#(GlobalPortID) getMapping(UInt#(TLog#(num_resources)) idx);
        return select(readVReg(presently_mapped), idx);
    endmethod

    method Action setMapping(UInt#(TLog#(num_resources)) idx, Maybe#(GlobalPortID) val);
        select(presently_mapped, idx) <= val;
    endmethod

    method Action updateStreamToResource(UInt#(TLog#(num_slots)) slot, Maybe#(UInt#(TLog#(num_resources))) val);
        stream_to_resource.upd(slot, val);
    endmethod

    method Bool isAllocated(StreamID sid);
        let raw = stream_to_resource.sub(truncate(sid.id));
        if (raw matches tagged Valid .ri) begin
            let pm = select(readVReg(presently_mapped), ri);
            if (pm matches tagged Valid .mapped &&& mapped.sid == sid)
                return True;
            else
                return False;
        end else
            return False;
    endmethod
endmodule

endpackage
