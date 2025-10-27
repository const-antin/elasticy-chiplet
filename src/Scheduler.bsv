import Vector::*;
import ReconfigurableTileUnit::*;
import FIFO::*;
import GetPut::*;
import RegFile::*;
import Types::*;
import StmtFSM::*;
import Parameters::*;
import Routing::*;
import InterconnectTypes::*;
import ActivityTypes::*;

typedef 16 NO_CYCLES_IS_INACTIVE; // A node is marked as inactive if it does not indicate activity for this many cycles

interface Scheduler#(numeric type num_resources, numeric type num_slots);
    method Action write_config(ReconfigurableTileUnitConfig cfg);
    method Action start();
    method Bool is_allocated(StreamID sid); 
endinterface

module mkScheduler#(
    Get#(StreamID) unblock_token_in, // This comes from compute units that received unblock tokens
    Put#(Tuple2#(XLoc, YLoc)) block_token_out,

    Vector#(num_resources, Wire#(NodeState)) activity_in, // Is a compute unit active rn? If no, why not?
    Vector#(num_resources, function ActionValue#(ReconfigurableTileUnitState) configure(ReconfigurableTileUnitSnapshot s)) allocate, // Methods to change allocation on the compute units
    
    Get#(StreamID) request_from_ic, // Interconnect enqueues lookup requests here
    Put#(Entry) response_to_ic // This is where to route the packages to. This one has to be combinational on the other side!
) (Scheduler#(num_resources, num_slots)) provisos (Add#(a__, TLog#(num_slots), 16));

    function linearToEntry(sid, id) = Entry { sid: sid, 
    x: unpack(resize(pack(id / fromInteger(valueOf(NUM_PCUS))))), 
    y: unpack(resize(pack(id % fromInteger(valueOf(NUM_PCUS))))) };
    function UInt#(TLog#(num_resources)) entryToLinear(Entry entry) = unpack(resize(pack(entry.x * fromInteger(valueOf(NUM_PCUS)) + entry.y)));

    Reg#(Bool) started <- mkReg(False);

    RegFile#(UInt#(TLog#(num_slots)), ReconfigurableTileUnitConfig) configs <- mkRegFile(0, fromInteger(valueOf(num_slots)-1));
    RegFile#(UInt#(TLog#(num_slots)), ReconfigurableTileUnitState) states  <- mkRegFile(0, fromInteger(valueOf(num_slots)-1));
    RegFile#(UInt#(TLog#(num_slots)), Bool) blocked <- mkRegFile(0, fromInteger(valueOf(num_slots)-1));

    FIFO#(StreamID) ready <- mkSizedFIFO(valueOf(num_slots));

    Reg#(Vector#(num_resources, Bool)) last_blocked <- mkReg(replicate(False));
    Reg#(Vector#(num_resources, Maybe#(StreamID))) presently_mapped <- mkReg(replicate(tagged Invalid));
    Reg#(Vector#(num_resources, UInt#(NO_CYCLES_IS_INACTIVE))) activity <- mkReg(replicate(0));

    Wire#(Maybe#(UInt#(TLog#(num_resources)))) w_new <- mkDWire(tagged Invalid);

    function is_zero(x) = x == 0; 
    function find_inactive(x) = findIndex(is_zero, activity);

    rule schedule_it if (started &&& find_inactive(activity) matches tagged Valid .idx); 
        $display("chose %d as the inactive node", idx);
        $display("All nodes: ", fshow(activity));

        let next_node = ready.first; // Get next configuration to map
        ready.deq;

        presently_mapped[idx] <= tagged Valid next_node; // Save that its 
        ReconfigurableTileUnitState old_state <- allocate[idx](tuple2(configs.sub(truncate(next_node.id)), states.sub(truncate(next_node.id))));
        let reason = activity_in[idx];
        if (presently_mapped[idx] matches tagged Valid .v) begin 
            states.upd(truncate(v.id), old_state); // Put config back into list, its not ready
            if (last_blocked[v.id]) begin 
                $display("Prior node %d is seen as blocked", v.id);
                blocked.upd(truncate(v.id), True);
                block_token_out.put(unpack(resize(pack(idx))));
            end else begin 
                $display("Prior node is seen as idling");
            end 
        end 
        
        response_to_ic.put(linearToEntry(next_node, idx));
        w_new <= tagged Valid idx;
    endrule

    rule accept_unblock if (started);
        let x <- unblock_token_in.get();
        ready.enq(x);
    endrule 

    rule accept_request if (started); 
        let sid <- request_from_ic.get;
        
        if (!blocked.sub(truncate(sid.id))) begin 
            $display("We moved the node %d into ready because there is a request and its not blocked", sid);
            ready.enq(sid);
        end 
    endrule

    rule accept_active if (started);
        Vector#(num_resources, UInt#(NO_CYCLES_IS_INACTIVE)) new_activity;
        Vector#(num_resources, Bool) new_blocked = replicate(False);
        for (UInt#(TAdd#(TLog#(num_resources), 1)) i = 0; i < fromInteger(valueOf(num_resources)); i = i + 1) begin 
            if (activity_in[i] == Active) begin 
                new_activity[i] = activity[i] << 1 | 1;
            end else if (w_new matches tagged Valid .v &&& extend(v) == i) begin 
                new_activity[i] = activity[i] << 1 | 1;
            end  
            else begin 
                new_activity[i] = activity[i] << 1 | 0;
                if (activity_in[i] == Blocked) begin 
                    new_blocked[i] = True;
                end 
            end
        end 
        activity <= new_activity;
        last_blocked <= new_blocked;
    endrule

    method Action write_config(ReconfigurableTileUnitConfig cfg);
        configs.upd(truncate(cfg.id.id), cfg);
        states.upd(truncate(cfg.id.id), createEmptyReconfigurableTileUnitState);
        blocked.upd(truncate(cfg.id.id), False);
        if (cfg.ready)
            ready.enq(cfg.id);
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
    method ActionValue#(ReconfigurableTileUnitState) configure(ReconfigurableTileUnitSnapshot s);
endinterface 

module mkTestHelper#(
    Wire#(NodeState) active,
    Bool state_then, 
    Integer id
) (TestHelper); 
    Reg#(ReconfigurableTileUnitState) r <- mkReg(createEmptyReconfigurableTileUnitState);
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

    method ActionValue#(ReconfigurableTileUnitState) configure(ReconfigurableTileUnitSnapshot s);
        $display("Configured node %d", id);
        my_id <= tpl_1(s).id;
        r <= tpl_2(s);
        active_r <= 10;
        return r;
    endmethod 
endmodule 

module mkSchedulerTest (Empty); 

    Wire#(StreamID) unblock_token_in <- mkWire();
    let block_token_out <- mkRWire();

    Vector#(NUM_RESOURCES_TEST, Wire#(NodeState)) activity_in <- replicateM(mkWire);

    function testHelperHelper(i) = mkTestHelper(activity_in[i], i % 2 == 0, i);

    Vector#(NUM_RESOURCES_TEST, TestHelper) allocate <- genWithM(testHelperHelper);
    
    FIFO#(StreamID) request_from_ic <- mkFIFO;
    let response_to_ic <- mkRWire;

    function m_configure(x, y) = x.configure(y);

    Scheduler#(NUM_RESOURCES_TEST, NUM_SLOTS_TEST) scheduler <- mkScheduler(
        toGet(unblock_token_in), toPut(block_token_out), activity_in, map(m_configure, allocate), toGet(request_from_ic), toPut(response_to_ic)
    );
    
    mkAutoFSM(
        seq 
            seq // Fill with instructions 
                scheduler.write_config(createEmptyReconfigurableTileUnitConfig(StreamID {id: 0, compute_type: ComputeType_CU}));
                scheduler.write_config(createEmptyReconfigurableTileUnitConfig(StreamID {id: 1, compute_type: ComputeType_CU})); 
                scheduler.write_config(createEmptyReconfigurableTileUnitConfig(StreamID {id: 2, compute_type: ComputeType_CU})); 
                scheduler.write_config(createEmptyReconfigurableTileUnitConfig(StreamID {id: 3, compute_type: ComputeType_CU})); 
                scheduler.write_config(createEmptyReconfigurableTileUnitConfig(StreamID {id: 4, compute_type: ComputeType_CU})); 
                scheduler.write_config(createEmptyReconfigurableTileUnitConfig(StreamID {id: 5, compute_type: ComputeType_CU})); 
                scheduler.write_config(createEmptyReconfigurableTileUnitConfig(StreamID {id: 6, compute_type: ComputeType_CU})); 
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
                unblock_token_in <= StreamID {id: 0, compute_type: ComputeType_CU};
                request_from_ic.enq(StreamID {id: 0, compute_type: ComputeType_CU});
                $display("0 should run for the second time now");
            endseq

            par // Make the other two nodes send the active signal
                while (True) noAction;
            endpar 
        endseq 
    );

endmodule 