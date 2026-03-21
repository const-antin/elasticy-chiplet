package ActivityTracker;

import Vector::*;
import DReg::*;
import Types::*;
import Parameters::*;
import ActivityTypes::*;

typedef 32 NO_CYCLES_IS_INACTIVE;

interface ActivityTracker#(numeric type num_resources);
    method Vector#(num_resources, Bool) allInactive();
    method Vector#(num_resources, Bool) allInactive2();
    method Action signalActivity(UInt#(TLog#(num_resources)) idx);
    method Action signalActivity2(UInt#(TLog#(num_resources)) idx);
    method Action signalActivity3(UInt#(TLog#(num_resources)) idx);
    method Action signalActivity4(UInt#(TLog#(num_resources)) idx);
    method Action signalNew(UInt#(TLog#(num_resources)) idx);
    method Bit#(NUM_PORTS) getLastBlocked(UInt#(TLog#(num_resources)) idx);
    method Action start();
    interface Vector#(num_resources, Reg#(NodeState)) activity_in_regs;
endinterface

module mkActivityTracker(ActivityTracker#(num_resources))
    provisos (Add#(1, a__, num_resources));

    Vector#(num_resources, Reg#(UInt#(NO_CYCLES_IS_INACTIVE))) activity <- replicateM(mkReg(0));
    Vector#(num_resources, Reg#(Bit#(NUM_PORTS))) last_blocked <- replicateM(mkReg(0));
    Vector#(num_resources, Reg#(NodeState)) activity_in <- replicateM(mkDReg(Tag_Idle));

    Wire#(Maybe#(UInt#(TLog#(num_resources)))) w_sa1 <- mkDWire(tagged Invalid);
    Wire#(Maybe#(UInt#(TLog#(num_resources)))) w_sa2 <- mkDWire(tagged Invalid);
    Wire#(Maybe#(UInt#(TLog#(num_resources)))) w_sa3 <- mkDWire(tagged Invalid);
    Wire#(Maybe#(UInt#(TLog#(num_resources)))) w_sa4 <- mkDWire(tagged Invalid);
    Wire#(Maybe#(UInt#(TLog#(num_resources)))) w_signal_new <- mkDWire(tagged Invalid);

    Reg#(Bool) started <- mkReg(False);

    function Bool matchesIdx(Integer i, Maybe#(UInt#(TLog#(num_resources))) w);
        if (w matches tagged Valid .v &&& v == fromInteger(i))
            return True;
        else
            return False;
    endfunction

    rule accept_active if (started);
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1) begin
            Bool got_signal = matchesIdx(i, w_sa1) || matchesIdx(i, w_sa2) ||
                              matchesIdx(i, w_sa3) || matchesIdx(i, w_sa4);
            Bool got_new = matchesIdx(i, w_signal_new);

            if (got_signal || activity_in[i] == tagged Tag_Active || got_new) begin
                activity[i] <= activity[i] << 1 | 1;
                last_blocked[i] <= 0;
            end else begin
                activity[i] <= activity[i] << 1;
                if (activity_in[i] matches tagged Tag_Blocked .b)
                    last_blocked[i] <= b;
                else
                    last_blocked[i] <= 0;
            end
        end
    endrule

    method Vector#(num_resources, Bool) allInactive();
        Vector#(num_resources, Bool) result = ?;
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
            result[i] = (activity[i] == 0);
        return result;
    endmethod

    method Vector#(num_resources, Bool) allInactive2();
        Vector#(num_resources, Bool) result = ?;
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
            result[i] = (activity[i] == 0);
        return result;
    endmethod

    method Action signalActivity(UInt#(TLog#(num_resources)) idx);
        w_sa1 <= tagged Valid idx;
    endmethod

    method Action signalActivity2(UInt#(TLog#(num_resources)) idx);
        w_sa2 <= tagged Valid idx;
    endmethod

    method Action signalActivity3(UInt#(TLog#(num_resources)) idx);
        w_sa3 <= tagged Valid idx;
    endmethod

    method Action signalActivity4(UInt#(TLog#(num_resources)) idx);
        w_sa4 <= tagged Valid idx;
    endmethod

    method Action signalNew(UInt#(TLog#(num_resources)) idx);
        w_signal_new <= tagged Valid idx;
    endmethod

    method Bit#(NUM_PORTS) getLastBlocked(UInt#(TLog#(num_resources)) idx);
        Bit#(NUM_PORTS) result = 0;
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
            if (idx == fromInteger(i)) result = last_blocked[i];
        return result;
    endmethod

    method Action start();
        started <= True;
    endmethod

    interface activity_in_regs = activity_in;
endmodule

endpackage
