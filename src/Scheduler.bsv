import Vector::*;
import ReconfigurableScalarGroup::*;
import FIFO::*;
import FIFOF::*;
import GetPut::*;
import RegFile::*;
import Types::*;
import StmtFSM::*;
import Parameters::*;
import Routing::*;
import InterconnectTypes::*;
import ActivityTypes::*;
import DReg::*;
import Stack::*;
import Configs::*;

typedef 16 NO_CYCLES_IS_INACTIVE; // A node is marked as inactive if it does not indicate activity for this many cycles

interface Scheduler#(numeric type num_resources, numeric type num_slots, type config_type, type state_type);
    method Action write_config(config_type cfg, Bool ready);
    method Action start();
    method Bool is_allocated(StreamID sid); 
endinterface

module mkScheduler#(
    FIFOF#(StreamID) unblock_token_in, // This comes from compute units that received unblock tokens

    Vector#(num_resources, Reg#(NodeState)) activity_in, // Is a compute unit active rn? If no, why not?
    Vector#(num_resources, function ActionValue#(Tuple2#(state_type, Bool)) configure(Tuple2#(config_type, state_type) s)) allocate, // Methods to change allocation on the compute units
    
    FIFOF#(StreamID) request_from_ic, // Interconnect enqueues lookup requests here
    Reg#(Maybe#(Entry)) response_to_ic, // This is where to route the packages to. This one has to be combinational on the other side!
    Reg#(Maybe#(StreamID)) invalidate_target, // This is where to route the packages to. This one has to be combinational on the other side!

    Integer unit_base_offset, // Global unit index offset for this compute type
    Integer num_resource_types, // Global interconnect width
    Integer num_x_resources_total, // Global interconnect width
    Integer num_x_for_this_type, // X dimension (count) of units for THIS compute type

    ComputeType my_compute_type
) (Scheduler#(num_resources, num_slots, config_type, state_type)) provisos 
    (Add#(a__, TLog#(num_slots), 16), 
    Add#(b__, TLog#(num_resources), 32), 
    FShow#(config_type), 
    FShow#(state_type), 
    Bits#(config_type, c__), 
    Bits#(state_type, d__),
    HasStreamID#(config_type));

    function Entry idxToGlobalEntry(StreamID sid, UInt#(TLog#(num_resources)) local_idx); 
        // Map linear local_idx across this compute type's grid using its per-type X dimension,
        // then embed into global coords using the compute-type stride and base offset.
        UInt#(32) li = extend(local_idx);
        UInt#(32) lx = li % fromInteger(num_x_for_this_type);
        UInt#(32) ly = li / fromInteger(num_x_for_this_type);
        UInt#(32) x_val = fromInteger(unit_base_offset) + fromInteger(num_resource_types) * lx;
        UInt#(32) y_val = ly;
        return Entry { 
            sid: sid, 
            x: unpack(resize(pack(x_val))), 
            y: unpack(resize(pack(y_val)))
        };
    endfunction
    function UInt#(TLog#(num_resources)) entryToLinear(Entry entry);
        UInt#(32) xw = unpack(zeroExtend(pack(entry.x)));
        UInt#(32) yw = unpack(zeroExtend(pack(entry.y)));
        UInt#(32) nr = fromInteger(valueOf(num_resources));
        return unpack(resize(pack(xw * nr + yw)));
    endfunction

    Reg#(Bool) started <- mkReg(False);

    RegFile#(UInt#(TLog#(num_slots)), config_type) configs <- mkRegFile(0, fromInteger(valueOf(num_slots)));
    RegFile#(UInt#(TLog#(num_slots)), state_type) states  <- mkRegFile(0, fromInteger(valueOf(num_slots)));
    RegFile#(UInt#(TLog#(num_slots)), Bool) blocked <- mkRegFile(0, fromInteger(valueOf(num_slots)));

    Stack#(num_slots, Tuple2#(StreamID, Bool)) ready <- mkStack(valueOf(num_slots)); // Ready | Needs response on interconnect bus

    Reg#(Vector#(num_resources, Bool)) last_blocked <- mkReg(replicate(False));
    Reg#(Vector#(num_resources, Maybe#(StreamID))) presently_mapped <- mkReg(replicate(tagged Invalid));
    Reg#(Vector#(num_resources, UInt#(NO_CYCLES_IS_INACTIVE))) activity <- mkReg(replicate(0));

    Wire#(Maybe#(UInt#(TLog#(num_resources)))) w_new <- mkDWire(tagged Invalid);

    function is_zero(x) = x == 0; 
    function find_inactive(x) = findIndex(is_zero, activity);

    // (* fire_when_enabled *)  // Commented out due to scheduling conflicts
    rule schedule_it if (started &&& find_inactive(activity) matches tagged Valid .idx); 
        $display("chose %d as the inactive node", idx);
        $display("All nodes: ", fshow(activity));

        let {next_node, needs_response} = ready.top; // Get next configuration to map
        $display("Allocating the new node %s", fshow(next_node));
        ready.pop;

        presently_mapped[idx] <= tagged Valid next_node;
        let next_config = configs.sub(truncate(next_node.id));
        let next_state = states.sub(truncate(next_node.id));
        $display("Next config: %s", fshow(next_config));
        $display("Next state: %s", fshow(next_state));
        let {old_state, old_is_blocked} <- allocate[idx](tuple2(next_config, next_state));
        let reason = activity_in[idx];

        if (old_is_blocked != last_blocked[idx]) begin 
            $display("BLOCKED DOES NOT MATCH!");
            $display("Old is blocked: %d", old_is_blocked);
            $display("Last blocked: %d", last_blocked[idx]);
        end 
        if (presently_mapped[idx] matches tagged Valid .v) begin 
            $display("Old state: %s", fshow(old_state));
            invalidate_target <= tagged Valid v;
            states.upd(truncate(v.id), old_state); // Put config back into list, its not ready
            blocked.upd(truncate(v.id), old_is_blocked);
            if (old_is_blocked) begin 
                $display("Prior node %d is seen as blocked", v.id);
            end else begin 
                $display("Prior node %d is seen as idling", v.id);
            end 
        end 

        if (needs_response) begin 
            response_to_ic <= tagged Valid idxToGlobalEntry(next_node, idx);
        end 

        w_new <= tagged Valid idx;
    endrule

    (* descending_urgency = "handle_unblock, schedule_it" *)
    rule handle_unblock if (started &&& unblock_token_in.notEmpty &&& ready.notFull &&& unblock_token_in.first.compute_type == my_compute_type);
        $display("Got unblock token from interconnect %s for unit of type %s", fshow(unblock_token_in.first), fshow(my_compute_type));
        $display("Moving node into ready");
        let x = unblock_token_in.first;
        unblock_token_in.deq;
        ready.push(tuple2(x, False));
        $display("Node %d is now ready", x.id);
    endrule 

    function already_allocated(StreamID sid, Maybe#(StreamID) mapped) = isValid(mapped) &&& mapped.Valid == sid;

    (* descending_urgency = "handle_unblock, handle_request" *)
    rule handle_request if (started &&& request_from_ic.notEmpty &&& request_from_ic.first.compute_type == my_compute_type);
        $display("Got new address request from interconnect %s for unit of type %s", fshow(request_from_ic.first), fshow(my_compute_type));
        let sid = request_from_ic.first;
        let allocated = findIndex(already_allocated(sid), presently_mapped);
        if (allocated matches tagged Valid .v) begin 
            $display("Node %d is already allocated", sid.id);
            request_from_ic.deq;
            response_to_ic <= tagged Valid idxToGlobalEntry(sid, v);
        end else if (!blocked.sub(truncate(sid.id)) &&& ready.notFull) begin // TODO: This node should also not be allocated
            $display("We moved the node %s into ready because there is a request and its not blocked", fshow(sid.id));
            request_from_ic.deq;
            ready.push(tuple2(sid, True));
        end else begin 
            if (!ready.notFull) begin 
                $display("We did not move the node %s into ready because there is no space", fshow(sid.id));
                $finish(-1);
            end else begin
                $display("Tossing this one because there node is blocked from its output anyways ");
            end 
            request_from_ic.deq;
        end 
    endrule

    rule accept_active if (started);
        Vector#(num_resources, UInt#(NO_CYCLES_IS_INACTIVE)) new_activity = activity;
        Vector#(num_resources, Bool) new_blocked = replicate(False);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(num_resources)); i = i + 1) begin 
            if (activity_in[i] == Active) begin 
                // $display("Node %d is active", i);
                new_activity[i] = activity[i] << 1 | 1;
            end else if (w_new matches tagged Valid .v &&& extend(v) == i) begin 
                // $display("Node %d is being reallocated", i);
                new_activity[i] = activity[i] << 1 | 1;
            end  
            else begin 
                // $display("Node %d is inactive", i);
                new_activity[i] = activity[i] << 1 | 0;
                if (activity_in[i] == Blocked) begin 
                    new_blocked[i] = True;
                end 
            end
        end 
        // $display("Ready: ", fshow(ready.notEmpty));
        activity <= new_activity;
        last_blocked <= new_blocked;
    endrule

    method Action write_config(config_type cfg, Bool is_ready) if (!started);
        UInt#(TLog#(num_slots)) id = truncate(getStreamID(cfg).id);
        $display("Writing to id %d: Instruction", id, fshow(cfg));
        configs.upd(id, cfg);
        states.upd(id, unpack(0));
        blocked.upd(id, False);
        if (is_ready)
            ready.push(tuple2(getStreamID(cfg), False));
    endmethod

    method Action start();
        started <= True;
    endmethod 

    method Bool is_allocated(StreamID sid); 
        function eq(x, y);
            Bool p = False;
            if (y matches tagged Valid .v) begin 
                p = x == v;
            end 
            return p;
        endfunction 

        return pack(map(eq(sid), presently_mapped)) > 0;
    endmethod 

endmodule

typedef 2 NUM_RESOURCES_TEST;
typedef 10 NUM_SLOTS_TEST;

interface TestHelper;
    method ActionValue#(Tuple2#(ReconfigurableScalarGroupState, Bool)) configure(ReconfigurableScalarGroupSnapshot s);
endinterface 

module mkTestHelper#(
    Wire#(NodeState) active,
    Bool state_then, 
    Integer id
) (TestHelper); 
    Reg#(ReconfigurableScalarGroupState) r <- mkReg(createEmptyReconfigurableScalarGroupState);
    Reg#(Bool) blocked <- mkReg(False);
    Reg#(int) active_r <- mkReg(0);
    Reg#(StreamID) my_id <- mkRegU;

    rule active_m if (active_r > 0);
        $display("Helper %d active for SID ", id, fshow(my_id));
        active_r <= active_r - 1;
        active <= Active;
    endrule 

    rule inactive if (active_r == 0); 
        if (state_then) begin 
            active <= Blocked;
        end else begin 
            active <= Idle;
        end 
    endrule 

    method ActionValue#(Tuple2#(ReconfigurableScalarGroupState, Bool)) configure(ReconfigurableScalarGroupSnapshot s);
        $display("Configured node %d", id);
        my_id <= tpl_1(s).id;
        r <= tpl_2(s);
        active_r <= 10;
        return tuple2(r, blocked);
    endmethod 
endmodule 

typedef 10 NUM_ENTRIES;
typedef 2 TEST_NUM_PCUS;

module mkSchedulerTest (Empty); 

    FIFOF#(StreamID) unblock_token_in <- mkFIFOF;

    Vector#(TEST_NUM_PCUS, Reg#(NodeState)) activity_in <- replicateM(mkDReg(Idle));

    function testHelperHelper(i) = mkTestHelper(activity_in[i], i % 2 == 0, i);

    Vector#(TEST_NUM_PCUS, TestHelper) allocate <- genWithM(testHelperHelper);
    
    FIFOF#(StreamID) request_from_ic <- mkFIFOF;
    let response_to_ic <- mkReg(tagged Invalid);
    let invalidate_target <- mkDReg(tagged Invalid);

    function m_configure(x, y) = x.configure(y);

    Scheduler#(TEST_NUM_PCUS, NUM_ENTRIES, ReconfigurableScalarGroupConfig, ReconfigurableScalarGroupState) scheduler <- mkScheduler(
        unblock_token_in, activity_in, map(m_configure, allocate), request_from_ic, response_to_ic, invalidate_target, 0, 1, valueOf(NUM_ENTRIES), valueOf(TEST_NUM_PCUS), ComputeType_CU
    );
    
    mkAutoFSM(
        par 
        seq 
            seq // Fill with instructions 
                scheduler.write_config(createEmptyReconfigurableScalarGroupConfig(StreamID {id: 0, compute_type: ComputeType_CU}), False);
                scheduler.write_config(createEmptyReconfigurableScalarGroupConfig(StreamID {id: 1, compute_type: ComputeType_CU}), False); 
                scheduler.write_config(createEmptyReconfigurableScalarGroupConfig(StreamID {id: 2, compute_type: ComputeType_CU}), False); 
                scheduler.write_config(createEmptyReconfigurableScalarGroupConfig(StreamID {id: 3, compute_type: ComputeType_CU}), False); 
                scheduler.write_config(createEmptyReconfigurableScalarGroupConfig(StreamID {id: 4, compute_type: ComputeType_CU}), False); 
                scheduler.write_config(createEmptyReconfigurableScalarGroupConfig(StreamID {id: 5, compute_type: ComputeType_CU}), False); 
                scheduler.write_config(createEmptyReconfigurableScalarGroupConfig(StreamID {id: 6, compute_type: ComputeType_CU}), False); 
                scheduler.start();
            endseq 
            seq // Make two nodes send the active signal
                request_from_ic.enq(StreamID {id: 0, compute_type: ComputeType_CU});
                request_from_ic.enq(StreamID {id: 1, compute_type: ComputeType_CU});
                request_from_ic.enq(StreamID {id: 2, compute_type: ComputeType_CU});
                request_from_ic.enq(StreamID {id: 3, compute_type: ComputeType_CU});
                while (scheduler.is_allocated(StreamID {id: 1, compute_type: ComputeType_CU})) noAction;
                request_from_ic.enq(StreamID {id: 1, compute_type: ComputeType_CU});
                while (scheduler.is_allocated(StreamID {id: 0, compute_type: ComputeType_CU})) noAction;
                request_from_ic.enq(StreamID {id: 0, compute_type: ComputeType_CU});
                repeat(100) noAction;
                $display("0 Should not have been reallocated until now...");
                unblock_token_in.enq(StreamID {id: 0, compute_type: ComputeType_CU});
                request_from_ic.enq(StreamID {id: 0, compute_type: ComputeType_CU});
                $display("0 should run for the second time now");
            endseq

            par // Make the other two nodes send the active signal
                while (True) noAction;
            endpar 
        endseq 
        endpar
    );

endmodule 