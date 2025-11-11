import Interconnect::*;
import Scheduler::*;
import Types::*;
import InterconnectTypes::*;
import Vector::*;
import PreemptionTable::*;
import FIFOF::*;
import ActivityTypes::*;
import Configs::*;
import Reconfigurable_META_CHAIN_3::*;
import Reconfigurable_COMPUTE_DIRECT::*;
import Reconfigurable_MATMUL_0PRE_0POST::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import Reconfigurable_IO_3META::*;
import Routing::*;
import SpecialFIFOs::*;
import FIFONto1::*;
import Connectable::*;
import StmtFSM::*;
import Reconfigurable_Any::*;
import SerDesInstruction::*;
import GetPut::*;
import DReg::*;
import ConfigReg::*;
import Parameters::*;
import FixedSynthWrappers::*;
import CommitToFIFO::*;

module mkModernHeteroSystemTest (Empty);

    // Layout: 5 columns x 4 rows
    // Column 0: p-table at (0,0), IO at (0,1), (0,2), (0,3)
    // Column 1: ComputeDirect at (1,0), (1,1), (1,2), (1,3)
    // Column 2: Meta at (2,0), (2,1), (2,2), (2,3)
    // Column 3: Matmul at (3,0), (3,1), (3,2), (3,3)
    // Column 4: PMU at (4,0), (4,1), (4,2), (4,3)
    
    // Preemption table locationToLinear: map (x,y) to linear index across all types
    // IO: (0,1)->0, (0,2)->1, (0,3)->2
    // ComputeDirect: (1,0)->3, (1,1)->4, (1,2)->5, (1,3)->6
    // Meta: (2,0)->7, (2,1)->8, (2,2)->9, (2,3)->10
    // Matmul: (3,0)->11, (3,1)->12, (3,2)->13, (3,3)->14
    // PMU: (4,0)->15, (4,1)->16, (4,2)->17, (4,3)->18
    function UInt#(32) locationToLinear(XLoc x, YLoc y);
        UInt#(32) x_val = extend(x);
        UInt#(32) y_val = extend(y);
        if (x_val == 0) begin
            // IO units: y=1->0, y=2->1, y=3->2
            return y_val - 1;
        end else if (x_val == 1) begin
            // ComputeDirect: y=0->3, y=1->4, y=2->5, y=3->6
            return 3 + y_val;
        end else if (x_val == 2) begin
            // Meta: y=0->7, y=1->8, y=2->9, y=3->10
            return 7 + y_val;
        end else if (x_val == 3) begin
            // Matmul: y=0->11, y=1->12, y=2->13, y=3->14
            return 11 + y_val;
        end else begin // x_val == 4
            // PMU: y=0->15, y=1->16, y=2->17, y=3->18
            return 15 + y_val;
        end
    endfunction

    function idToStorageLocation(x) = truncate(x.sid.id);
    function storageLocationToId(x) = GlobalPortID {sid: StreamID {id: extend(x), compute_type: ComputeType_MU}, pid: 0}; // Default, will be overridden per type

    // Create 5x4 interconnect (5 columns, 4 rows, buffer depth 5)
    InterconnectIfc#(5, 4) interconnect <- mkInterconnect(5);
    
    // Instantiate compute units
    Vector#(3, ReconfigurableIO_3META) io_units <- replicateM(mkReconfigurableIO_3META);
    Vector#(4, ReconfigurableCOMPUTE_DIRECT) compute_units <- replicateM(mkReconfigurableCOMPUTE_DIRECT);
    Vector#(4, ReconfigurableMETA_CHAIN_3) meta_units <- replicateM(mkReconfigurableMETA_CHAIN_3);
    Vector#(4, ReconfigurableMATMUL_0PRE_0POST) matmul_units <- replicateM(mkReconfigurableMATMUL_0PRE_0POST);
    // PMU units need x,y coordinates - create them individually
    Vector#(4, ReconfigurablePMU_3META_COMPUTE) pmu_units = newVector;
    for (Integer i = 0; i < 4; i = i + 1) begin
        pmu_units[i] <- mkReconfigurablePMU_3META_COMPUTE(fromInteger(4), fromInteger(i));
    end
    
    // Global preemption table for all types (19 total units)
    PreemptionTable_IFC#(20, 5, 19) preemption_table <- mkPreemptionTable(
        idToStorageLocation,
        storageLocationToId,
        locationToLinear
    );

    // Unblock token input (combined from all types)
    FIFOF#(GlobalPortID) unblock_token_in <- mkPipelineFIFOF();
    
    // Activity registers for each type
    Vector#(3, Reg#(NodeState)) activity_io <- replicateM(mkConfigRegU);
    Vector#(4, Reg#(NodeState)) activity_compute <- replicateM(mkConfigRegU);
    Vector#(4, Reg#(NodeState)) activity_meta <- replicateM(mkConfigRegU);
    Vector#(4, Reg#(NodeState)) activity_matmul <- replicateM(mkConfigRegU);
    Vector#(4, Reg#(NodeState)) activity_pmu <- replicateM(mkConfigRegU);
    
    // Request FIFOs for each type
    Vector#(3, FIFOF#(GlobalPortID)) request_io <- replicateM(mkPipelineFIFOF());
    Vector#(4, FIFOF#(GlobalPortID)) request_compute <- replicateM(mkPipelineFIFOF());
    Vector#(4, FIFOF#(GlobalPortID)) request_meta <- replicateM(mkPipelineFIFOF());
    Vector#(4, FIFOF#(GlobalPortID)) request_matmul <- replicateM(mkPipelineFIFOF());
    Vector#(4, FIFOF#(GlobalPortID)) request_pmu <- replicateM(mkPipelineFIFOF());
    
    // FIFONto1 arbiters for each type
    FIFONto1_IFC#(3, GlobalPortID) request_io_n <- mkFIFONto1_3_GlobalPortID;
    FIFONto1_IFC#(4, GlobalPortID) request_compute_n <- mkFIFONto1_4_GlobalPortID;
    FIFONto1_IFC#(4, GlobalPortID) request_meta_n <- mkFIFONto1_4_GlobalPortID;
    FIFONto1_IFC#(4, GlobalPortID) request_matmul_n <- mkFIFONto1_4_GlobalPortID;
    FIFONto1_IFC#(4, GlobalPortID) request_pmu_n <- mkFIFONto1_4_GlobalPortID;
    
    for (Integer i = 0; i < 3; i = i + 1) begin 
        mkConnection(request_io[i], request_io_n.inputs[i]);
    end
    for (Integer i = 0; i < 4; i = i + 1) begin 
        mkConnection(request_compute[i], request_compute_n.inputs[i]);
        mkConnection(request_meta[i], request_meta_n.inputs[i]);
        mkConnection(request_matmul[i], request_matmul_n.inputs[i]);
        mkConnection(request_pmu[i], request_pmu_n.inputs[i]);
    end
    
    // Combined request to preemption table
    // Note: IO scheduler sends (0,0), (0,1), (0,2) but actual positions are (0,1), (0,2), (0,3)
    // We need to adjust IO requests before sending to preemption table
    FIFOF#(Tuple3#(XLoc, YLoc, GlobalPortID)) request_to_preemption_table_raw <- mkPipelineFIFOF();
    FIFOF#(Tuple3#(XLoc, YLoc, GlobalPortID)) request_to_preemption_table <- mkPipelineFIFOF();
    
    // Adjust IO scheduler coordinates (add 1 to y for x=0)
    rule adjust_io_coords;
        let req = request_to_preemption_table_raw.first;
        request_to_preemption_table_raw.deq;
        UInt#(32) y_val = extend(unpack(pack(req.snd)));
        if (req.fst == 0 && y_val < 3) begin
            // IO unit: adjust y coordinate (scheduler sends y=0,1,2 but actual is y=1,2,3)
            YLoc new_y = unpack(resize(pack(y_val + 1)));
            request_to_preemption_table.enq(tuple3(req.fst, new_y, tpl_3(req)));
        end else begin
            request_to_preemption_table.enq(req);
        end
    endrule
    
    Reg#(Maybe#(GlobalPortID)) request_broadcast_to_nodes <- mkReg(tagged Invalid);
    
    Reg#(Maybe#(Entry)) lookup_response <- mkReg(tagged Invalid);
    Reg#(Maybe#(StreamID)) invalidate_target <- mkDReg(tagged Invalid);

    // Helper function to get reconfigure_me for each type
    function get_reconfigure_io(ReconfigurableIO_3META x);
        ReconfigurableIO_3META y = x;
        return y.reconfigure_me;
    endfunction
    function get_reconfigure_compute(ReconfigurableCOMPUTE_DIRECT x);
        ReconfigurableCOMPUTE_DIRECT y = x;
        return y.reconfigure_me;
    endfunction
    function get_reconfigure_meta(ReconfigurableMETA_CHAIN_3 x);
        ReconfigurableMETA_CHAIN_3 y = x;
        return y.reconfigure_me;
    endfunction
    function get_reconfigure_matmul(ReconfigurableMATMUL_0PRE_0POST x);
        ReconfigurableMATMUL_0PRE_0POST y = x;
        return y.reconfigure_me;
    endfunction
    function get_reconfigure_pmu(ReconfigurablePMU_3META_COMPUTE x);
        ReconfigurablePMU_3META_COMPUTE y = x;
        return y.reconfigure_me;
    endfunction

    // Create schedulers for each compute type
    // IO scheduler: 3 units, column 0, x_offset=0, but skip (0,0) which is p-table
    Scheduler#(3, 10, ReconfigurableIO_3META_Config) scheduler_io <- mkScheduler(
        unblock_token_in,
        activity_io,
        map(get_reconfigure_io, io_units),
        request_io_n.out,
        request_to_preemption_table_raw,
        request_broadcast_to_nodes,
        invalidate_target,
        0,  // unit_base_offset (column 0)
        5,  // num_resource_types (5 types: IO, Compute, Meta, Matmul, PMU)
        5,  // num_x_resources_total (5 columns)
        1,  // num_x_for_this_type (1 column for IO, but units are at y=1,2,3)
        ComputeType_IO
    );

    // ComputeDirect scheduler: 4 units, column 1
    Scheduler#(4, 10, ReconfigurableCOMPUTE_DIRECT_Config) scheduler_compute <- mkScheduler(
        unblock_token_in,
        activity_compute,
        map(get_reconfigure_compute, compute_units),
        request_compute_n.out,
        request_to_preemption_table_raw,
        request_broadcast_to_nodes,
        invalidate_target,
        1,  // unit_base_offset (column 1)
        5,  // num_resource_types
        5,  // num_x_resources_total
        1,  // num_x_for_this_type (1 column)
        ComputeType_CU
    );

    // Meta scheduler: 4 units, column 2
    Scheduler#(4, 10, ReconfigurableMETA_CHAIN_3_Config) scheduler_meta <- mkScheduler(
        unblock_token_in,
        activity_meta,
        map(get_reconfigure_meta, meta_units),
        request_meta_n.out,
        request_to_preemption_table_raw,
        request_broadcast_to_nodes,
        invalidate_target,
        2,  // unit_base_offset (column 2)
        5,  // num_resource_types
        5,  // num_x_resources_total
        1,  // num_x_for_this_type (1 column)
        ComputeType_MU
    );

    // Matmul scheduler: 4 units, column 3
    Scheduler#(4, 10, ReconfigurableMATMUL_0PRE_0POST_Config) scheduler_matmul <- mkScheduler(
        unblock_token_in,
        activity_matmul,
        map(get_reconfigure_matmul, matmul_units),
        request_matmul_n.out,
        request_to_preemption_table_raw,
        request_broadcast_to_nodes,
        invalidate_target,
        3,  // unit_base_offset (column 3)
        5,  // num_resource_types
        5,  // num_x_resources_total
        1,  // num_x_for_this_type (1 column)
        ComputeType_MMU
    );

    // PMU scheduler: 4 units, column 4
    Scheduler#(4, 10, ReconfigurablePMU_3META_COMPUTE_Config) scheduler_pmu <- mkScheduler(
        unblock_token_in,
        activity_pmu,
        map(get_reconfigure_pmu, pmu_units),
        request_pmu_n.out,
        request_to_preemption_table_raw,
        request_broadcast_to_nodes,
        invalidate_target,
        4,  // unit_base_offset (column 4)
        5,  // num_resource_types
        5,  // num_x_resources_total
        1,  // num_x_for_this_type (1 column)
        ComputeType_PMU
    );

    // Create routing translators for all units (will be created in loops below)
    Vector#(3, RoutingTranslator) routing_io = newVector;
    Vector#(4, RoutingTranslator) routing_compute = newVector;
    Vector#(4, RoutingTranslator) routing_meta = newVector;
    Vector#(4, RoutingTranslator) routing_matmul = newVector;
    Vector#(4, RoutingTranslator) routing_pmu = newVector;

    // Wire IO units at (0,1), (0,2), (0,3)
    // Note: Scheduler maps IO units to (0,0), (0,1), (0,2), but actual positions are (0,1), (0,2), (0,3)
    // The locationToLinear function accounts for this offset
    for (Integer i = 0; i < 3; i = i + 1) begin 
        let x = 0;
        let y = fromInteger(i + 1);  // Actual y position (1, 2, 3)
        
        routing_io[i] <- mkRoutingTranslator(request_io[i], lookup_response, invalidate_target);
        
        // Combine sends - connect all 4 ports to FIFONto1 arbiter
        FIFONto1_IFC#(4, Tuple2#(ChannelMessage, Bool)) sends_arbiter <- mkFIFONto1;
        for (Integer p = 0; p < 4; p = p + 1) begin
            mkConnection(io_units[i].sends[p], sends_arbiter.inputs[p]);
        end
        mkConnection(toGet(sends_arbiter.out), toPut(routing_io[i].put));
        mkConnection(routing_io[i].get, interconnect.put[y][x]);
        
        // Receives
        FIFOF#(ChannelMessage) ic_recv_fifo <- mkPipelineFIFOF;
        FIFOFToSendCommit#(ChannelMessage) recv_bridge <- mkFIFOFToSendCommitChannelMessage;
        mkConnection(interconnect.get[y][x], toPut(ic_recv_fifo));
        mkConnection(toGet(ic_recv_fifo), toPut(recv_bridge.fifof));
        mkConnection(recv_bridge.send, io_units[i].recvs[0]);
    end

    // Wire ComputeDirect units at (1,0), (1,1), (1,2), (1,3)
    for (Integer i = 0; i < 4; i = i + 1) begin 
        let x = 1;
        let y = fromInteger(i);
        
        routing_compute[i] <- mkRoutingTranslator(request_compute[i], lookup_response, invalidate_target);
        
        // Combine sends - connect all 4 ports to FIFONto1 arbiter
        FIFONto1_IFC#(4, Tuple2#(ChannelMessage, Bool)) sends_arbiter <- mkFIFONto1;
        for (Integer p = 0; p < 4; p = p + 1) begin
            mkConnection(compute_units[i].sends[p], sends_arbiter.inputs[p]);
        end
        mkConnection(toGet(sends_arbiter.out), toPut(routing_compute[i].put));
        mkConnection(routing_compute[i].get, interconnect.put[y][x]);
        
        // Receives
        FIFOF#(ChannelMessage) ic_recv_fifo <- mkPipelineFIFOF;
        FIFOFToSendCommit#(ChannelMessage) recv_bridge <- mkFIFOFToSendCommitChannelMessage;
        mkConnection(interconnect.get[y][x], toPut(ic_recv_fifo));
        mkConnection(toGet(ic_recv_fifo), toPut(recv_bridge.fifof));
        mkConnection(recv_bridge.send, compute_units[i].recvs[0]);
    end

    // Wire Meta units at (2,0), (2,1), (2,2), (2,3)
    for (Integer i = 0; i < 4; i = i + 1) begin 
        let x = 2;
        let y = fromInteger(i);
        
        routing_meta[i] <- mkRoutingTranslator(request_meta[i], lookup_response, invalidate_target);
        
        // Combine sends - connect all 4 ports to FIFONto1 arbiter
        FIFONto1_IFC#(4, Tuple2#(ChannelMessage, Bool)) sends_arbiter <- mkFIFONto1;
        for (Integer p = 0; p < 4; p = p + 1) begin
            mkConnection(meta_units[i].sends[p], sends_arbiter.inputs[p]);
        end
        mkConnection(toGet(sends_arbiter.out), toPut(routing_meta[i].put));
        mkConnection(routing_meta[i].get, interconnect.put[y][x]);
        
        // Receives
        FIFOF#(ChannelMessage) ic_recv_fifo <- mkPipelineFIFOF;
        FIFOFToSendCommit#(ChannelMessage) recv_bridge <- mkFIFOFToSendCommitChannelMessage;
        mkConnection(interconnect.get[y][x], toPut(ic_recv_fifo));
        mkConnection(toGet(ic_recv_fifo), toPut(recv_bridge.fifof));
        mkConnection(recv_bridge.send, meta_units[i].recvs[0]);
    end

    // Wire Matmul units at (3,0), (3,1), (3,2), (3,3)
    for (Integer i = 0; i < 4; i = i + 1) begin 
        let x = 3;
        let y = fromInteger(i);
        
        routing_matmul[i] <- mkRoutingTranslator(request_matmul[i], lookup_response, invalidate_target);
        
        // Combine sends - connect all 4 ports to FIFONto1 arbiter
        FIFONto1_IFC#(4, Tuple2#(ChannelMessage, Bool)) sends_arbiter <- mkFIFONto1;
        for (Integer p = 0; p < 4; p = p + 1) begin
            mkConnection(matmul_units[i].sends[p], sends_arbiter.inputs[p]);
        end
        mkConnection(toGet(sends_arbiter.out), toPut(routing_matmul[i].put));
        mkConnection(routing_matmul[i].get, interconnect.put[y][x]);
        
        // Receives
        FIFOF#(ChannelMessage) ic_recv_fifo <- mkPipelineFIFOF;
        FIFOFToSendCommit#(ChannelMessage) recv_bridge <- mkFIFOFToSendCommitChannelMessage;
        mkConnection(interconnect.get[y][x], toPut(ic_recv_fifo));
        mkConnection(toGet(ic_recv_fifo), toPut(recv_bridge.fifof));
        mkConnection(recv_bridge.send, matmul_units[i].recvs[0]);
    end

    // Wire PMU units at (4,0), (4,1), (4,2), (4,3)
    for (Integer i = 0; i < 4; i = i + 1) begin 
        let x = 4;
        let y = fromInteger(i);
        
        routing_pmu[i] <- mkRoutingTranslator(request_pmu[i], lookup_response, invalidate_target);
        
        // Combine sends - connect all 4 ports to FIFONto1 arbiter
        FIFONto1_IFC#(4, Tuple2#(ChannelMessage, Bool)) sends_arbiter <- mkFIFONto1;
        for (Integer p = 0; p < 4; p = p + 1) begin
            mkConnection(pmu_units[i].sends[p], sends_arbiter.inputs[p]);
        end
        mkConnection(toGet(sends_arbiter.out), toPut(routing_pmu[i].put));
        mkConnection(routing_pmu[i].get, interconnect.put[y][x]);
        
        // Receives
        FIFOF#(ChannelMessage) ic_recv_fifo <- mkPipelineFIFOF;
        FIFOFToSendCommit#(ChannelMessage) recv_bridge <- mkFIFOFToSendCommitChannelMessage;
        mkConnection(interconnect.get[y][x], toPut(ic_recv_fifo));
        mkConnection(toGet(ic_recv_fifo), toPut(recv_bridge.fifof));
        mkConnection(recv_bridge.send, pmu_units[i].recvs[0]);
    end

    // Preemption Table connects to Interconnect at (0, 0)
    mkConnection(preemption_table.from_preempt, interconnect.put[0][0]);
    mkConnection(interconnect.get[0][0], preemption_table.into_preempt);
    mkConnection(preemption_table.preempt_request, request_to_preemption_table);

    InstructionDecoder#(AnyGroupConfig, 32) i_reader <- mkInstructionDecoder_AnyGroupConfig_32;

    let fsm <- mkAutoFSM(
        seq
            while (i_reader.hasMore()) action 
                let instr <- i_reader.readInstruction();
                case (instr) matches
                    tagged Tag_IO_3META .cfg: begin
                        scheduler_io.write_config(cfg, cfg.ready);
                    end
                    tagged Tag_COMPUTE_DIRECT .cfg: begin
                        scheduler_compute.write_config(cfg, cfg.ready);
                    end
                    tagged Tag_META_CHAIN_3 .cfg: begin
                        scheduler_meta.write_config(cfg, cfg.ready);
                    end
                    tagged Tag_MATMUL_0PRE_0POST .cfg: begin
                        scheduler_matmul.write_config(cfg, cfg.ready);
                    end
                    tagged Tag_PMU_3META_COMPUTE .cfg: begin
                        scheduler_pmu.write_config(cfg, cfg.ready);
                    end
                endcase
                $display("Programmed instruction: ", fshow(instr));
            endaction
            while (!preemption_table.is_initialized()) noAction;
            scheduler_io.start();
            scheduler_compute.start();
            scheduler_meta.start();
            scheduler_matmul.start();
            scheduler_pmu.start();
            $display("Started execution.");
            while (True) noAction;
        endseq 
    );

    // Lookup response rules for each type
    for (Integer i = 0; i < 3; i = i + 1) begin 
        let y = fromInteger(i + 1);
        rule pass_lookup_response_io;
            let configuration <- io_units[i].get_configurations[0].get_configuration();
            $display("Put lookup response for IO ", i, ": ", fshow(configuration));
            lookup_response <= tagged Valid Entry {id: configuration, x: 0, y: y};
        endrule 
    end

    for (Integer i = 0; i < 4; i = i + 1) begin 
        let y = fromInteger(i);
        rule pass_lookup_response_compute;
            let configuration <- compute_units[i].get_configurations[0].get_configuration();
            $display("Put lookup response for Compute ", i, ": ", fshow(configuration));
            lookup_response <= tagged Valid Entry {id: configuration, x: 1, y: y};
        endrule 
    end

    for (Integer i = 0; i < 4; i = i + 1) begin 
        let y = fromInteger(i);
        rule pass_lookup_response_meta;
            let configuration <- meta_units[i].get_configurations[0].get_configuration();
            $display("Put lookup response for Meta ", i, ": ", fshow(configuration));
            lookup_response <= tagged Valid Entry {id: configuration, x: 2, y: y};
        endrule 
    end

    for (Integer i = 0; i < 4; i = i + 1) begin 
        let y = fromInteger(i);
        rule pass_lookup_response_matmul;
            let configuration <- matmul_units[i].get_configurations[0].get_configuration();
            $display("Put lookup response for Matmul ", i, ": ", fshow(configuration));
            lookup_response <= tagged Valid Entry {id: configuration, x: 3, y: y};
        endrule 
    end

    for (Integer i = 0; i < 4; i = i + 1) begin 
        let y = fromInteger(i);
        rule pass_lookup_response_pmu;
            let configuration <- pmu_units[i].get_configurations[0].get_configuration();
            $display("Put lookup response for PMU ", i, ": ", fshow(configuration));
            lookup_response <= tagged Valid Entry {id: configuration, x: 4, y: y};
        endrule 
    end

    // Activity update rules
    rule save_activity_io;
        for (Integer i = 0; i < 3; i = i + 1) begin 
            activity_io[i] <= io_units[i].get_activity();
        end
    endrule 

    rule save_activity_compute;
        for (Integer i = 0; i < 4; i = i + 1) begin 
            activity_compute[i] <= compute_units[i].get_activity();
        end
    endrule 

    rule save_activity_meta;
        for (Integer i = 0; i < 4; i = i + 1) begin 
            activity_meta[i] <= meta_units[i].get_activity();
        end
    endrule 

    rule save_activity_matmul;
        for (Integer i = 0; i < 4; i = i + 1) begin 
            activity_matmul[i] <= matmul_units[i].get_activity();
        end
    endrule 

    rule save_activity_pmu;
        for (Integer i = 0; i < 4; i = i + 1) begin 
            activity_pmu[i] <= pmu_units[i].get_activity();
        end
    endrule 
endmodule

