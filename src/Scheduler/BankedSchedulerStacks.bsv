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
        function Maybe#(SchedulerStackEntry) getTop(Stack#(MAX_STREAM_IDS_PER_TYPE, SchedulerStackEntry) s) = s.topMaybe;
        return map(getTop, stacks);
    endmethod

    method Action pop(UInt#(TLog#(num_resources)) idx);
        select(stacks, idx).pop;
    endmethod

    method Action push(UInt#(TLog#(num_resources)) idx, SchedulerStackEntry item);
        select(stacks, idx).push(item);
    endmethod

    method Bool allNotFull();
        function Bool getNF(Stack#(MAX_STREAM_IDS_PER_TYPE, SchedulerStackEntry) s) = s.notFull;
        function Bool isTrue(Bool x) = x;
        return all(isTrue, map(getNF, stacks)) && global_stack.notFull;
    endmethod

    method Bool anyNotEmpty();
        function Bool getNE(Stack#(MAX_STREAM_IDS_PER_TYPE, SchedulerStackEntry) s) = s.notEmpty;
        function Bool isTrue(Bool x) = x;
        return any(isTrue, map(getNE, stacks)) || global_stack.notEmpty;
    endmethod

    method Maybe#(SchedulerStackEntry) globalTopMaybe() = global_stack.topMaybe;
    method Action globalPop() = global_stack.pop;
    method Action globalPush(SchedulerStackEntry item) = global_stack.push(item);
endmodule

endpackage
