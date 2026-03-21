package BankedSchedulerStacks;

import Vector::*;
import Stack::*;
import SchedulerStack::*;
import Types::*;
import Parameters::*;

interface BankedSchedulerStacks#(numeric type num_resources);
    // All per-resource tops in one method call (for find_candidate scan)
    method Vector#(num_resources, Maybe#(SchedulerStackEntry)) allTopMaybe();

    method Action pop(UInt#(TLog#(num_resources)) idx);
    method Action push(UInt#(TLog#(num_resources)) idx, SchedulerStackEntry item);

    // Aggregate checks (includes global stack)
    method Bool allNotFull();
    method Bool anyNotEmpty();

    method Maybe#(SchedulerStackEntry) globalTopMaybe();
    method Action globalPop();
    method Action globalPush(SchedulerStackEntry item);
endinterface

module mkBankedSchedulerStacks(BankedSchedulerStacks#(num_resources))
    provisos (Add#(1, a__, num_resources));

    Vector#(num_resources, Stack#(MAX_STREAM_IDS_PER_TYPE, SchedulerStackEntry)) stacks
        <- replicateM(mkSchedulerStack);
    Stack#(MAX_STREAM_IDS_PER_TYPE, SchedulerStackEntry) global_stack
        <- mkSchedulerStack;

    method Vector#(num_resources, Maybe#(SchedulerStackEntry)) allTopMaybe();
        Vector#(num_resources, Maybe#(SchedulerStackEntry)) result = ?;
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
            result[i] = stacks[i].topMaybe;
        return result;
    endmethod

    method Action pop(UInt#(TLog#(num_resources)) idx);
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
            if (idx == fromInteger(i))
                stacks[i].pop;
    endmethod

    method Action push(UInt#(TLog#(num_resources)) idx, SchedulerStackEntry item);
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
            if (idx == fromInteger(i))
                stacks[i].push(item);
    endmethod

    method Bool allNotFull();
        Bool ok = global_stack.notFull;
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
            ok = ok && stacks[i].notFull;
        return ok;
    endmethod

    method Bool anyNotEmpty();
        Bool ne = global_stack.notEmpty;
        for (Integer i = 0; i < valueOf(num_resources); i = i + 1)
            ne = ne || stacks[i].notEmpty;
        return ne;
    endmethod

    method Maybe#(SchedulerStackEntry) globalTopMaybe() = global_stack.topMaybe;
    method Action globalPop() = global_stack.pop;
    method Action globalPush(SchedulerStackEntry item) = global_stack.push(item);
endmodule

endpackage
