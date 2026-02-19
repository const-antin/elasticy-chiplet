import Interconnect::*;
import NeighborInterconnect::*;
import Scheduler::*;
import Types::*;
import InterconnectTypes::*;
import Vector::*;
import PreemptionTable::*;
import PagedPreemptionTable::*;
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
import CommitToFIFO::*;
import CommitIfc::*;
import HandshakeTypes::*;
import SchedulerToPreemptionTypes::*;
import ModernHeteroSystemImports::*;
import CPMUGrid::*;
import PMU::*;
import TestBase::*;

// [timeout_minutes=0.00001]
module mkModernHeteroSystemTest (Test);

    // Layout: 5 columns x 4 rows
    // Column 0: p-table at (0,0), IO at (0,1), (0,2), (0,3)
    // Column 1: ComputeDirect at (1,0), (1,1), (1,2), (1,3)
    // Column 2: Meta at (2,0), (2,1), (2,2), (2,3)
    // Column 3: Matmul at (3,0), (3,1), (3,2), (3,3)
    // Column 4: PMU at (4,0), (4,1), (4,2), (4,3)

    // Instantiate the C grid to ensure the tick rule runs
    // This is necessary for the C-side PMU processing to work
    Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, PMU_IFC)) pmus <- mkCPMUGrid;

    // Create one interconnect instance per port (port_id = port index)
    Vector#(NUM_PORTS, InterconnectIfc#(5, 4)) interconnects = newVector;
    for (Bit#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
        interconnects[p] <- mkInterconnect_ModernHeteroSystem(p);
    end

    // Minimal XY-only neighbor interconnect (no credits), sized to PMU grid (NUM_PMUS_X x NUM_PMUS_Y)
    NeighborInterconnectIfc#(NUM_PMUS_X, NUM_PMUS_Y) neighbor_interconnect <- mkNeighborInterconnect_PMUGrid;

    // Instantiate compute units with correct physical Location
    Vector#(3, ReconfigurableIO_3META) io_units = newVector;
    for (YLoc i = 0; i < 3; i = i + 1) begin
        io_units[i] <- mkReconfigurableIO_3META(Location { x: 0, y: i + 1 });
    end

    Vector#(4, ReconfigurableCOMPUTE_DIRECT) compute_units = newVector;
    for (YLoc i = 0; i < 4; i = i + 1) begin
        compute_units[i] <- mkReconfigurableCOMPUTE_DIRECT(Location { x: 1, y: i });
    end

    Vector#(4, ReconfigurableMETA_CHAIN_3) meta_units = newVector;
    for (YLoc i = 0; i < 4; i = i + 1) begin
        meta_units[i] <- mkReconfigurableMETA_CHAIN_3(Location { x: 2, y: i });
    end

    Vector#(4, ReconfigurableMATMUL_0PRE_0POST) matmul_units = newVector;
    for (YLoc i = 0; i < 4; i = i + 1) begin
        matmul_units[i] <- mkReconfigurableMATMUL_0PRE_0POST(Location { x: 3, y: i });
    end

    Vector#(4, ReconfigurablePMU_3META_COMPUTE) pmu_units = newVector;
    for (UInt#(32) i = 0; i < 4; i = i + 1) begin
        XLoc neighbor_x = truncate(i % 2);
        YLoc neighbor_y = truncate(i / 2);
        pmu_units[i] <- mkReconfigurablePMU_3META_COMPUTE(Location { x: 4, y: truncate(i) }, Location { x: neighbor_x, y: neighbor_y });
    end
    
    // Multi-port preemption table (paged storage)
    PagedMultiPortPreemptionTable_IFC#(NUM_ENTRIES, NUM_TOTAL_PAGES, NUM_PAGE_SIZE, NUM_RESOURCES, NUM_PORTS) preemption_table <- mkHeteroPreemptionTable;

    // Activity registers for each type
    Vector#(3, Reg#(NodeState)) activity_io <- replicateM(mkConfigRegU);
    Vector#(4, Reg#(NodeState)) activity_compute <- replicateM(mkConfigRegU);
    Vector#(4, Reg#(NodeState)) activity_meta <- replicateM(mkConfigRegU);
    Vector#(4, Reg#(NodeState)) activity_matmul <- replicateM(mkConfigRegU);
    Vector#(4, Reg#(NodeState)) activity_pmu <- replicateM(mkConfigRegU);

    // Scheduler request inputs (from output handshakes), demuxed by target compute type
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_all <- mkPipelineFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_io <- mkPipelineFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_cu <- mkPipelineFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_mu <- mkPipelineFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_mmu <- mkPipelineFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_pmu <- mkPipelineFIFOF;

    // Unblock token inputs (from input handshakes), demuxed by compute type
    FIFOF#(GlobalPortID) unblock_all <- mkPipelineFIFOF;
    FIFOF#(GlobalPortID) unblock_io <- mkPipelineFIFOF;
    FIFOF#(GlobalPortID) unblock_cu <- mkPipelineFIFOF;
    FIFOF#(GlobalPortID) unblock_mu <- mkPipelineFIFOF;
    FIFOF#(GlobalPortID) unblock_mmu <- mkPipelineFIFOF;
    FIFOF#(GlobalPortID) unblock_pmu <- mkPipelineFIFOF;

    function GlobalPortID request_id_of(RequestChannel rc);
        GlobalPortID p = ?;
        case (rc) matches
            tagged Tag_Request .rq: p = rq.request_id;
            tagged Tag_Terminate .rq: p = rq.request_id;
        endcase
        return p;
    endfunction

    function Location request_loc_of(RequestChannel rc);
        Location l = ?;
        case (rc) matches
            tagged Tag_Request .rq: l = rq.location;
            tagged Tag_Terminate .rq: l = rq.location;
        endcase
        return l;
    endfunction

    rule demux_requests if (requests_all.notEmpty);
        let t = requests_all.first;
        let rc = tpl_2(t);
        let id = request_id_of(rc);
        case (id.sid.compute_type) matches
            ComputeType_IO: begin if (requests_io.notFull) begin requests_io.enq(t); requests_all.deq; end end
            ComputeType_CU: begin if (requests_cu.notFull) begin requests_cu.enq(t); requests_all.deq; end end
            ComputeType_MU: begin if (requests_mu.notFull) begin requests_mu.enq(t); requests_all.deq; end end
            ComputeType_MMU: begin if (requests_mmu.notFull) begin requests_mmu.enq(t); requests_all.deq; end end
            ComputeType_PMU: begin if (requests_pmu.notFull) begin requests_pmu.enq(t); requests_all.deq; end end
            default: begin requests_all.deq; end
        endcase
    endrule

    rule demux_unblock if (unblock_all.notEmpty);
        let gpid = unblock_all.first;
        case (gpid.sid.compute_type) matches
            ComputeType_IO: begin if (unblock_io.notFull) begin unblock_io.enq(gpid); unblock_all.deq; end end
            ComputeType_CU: begin if (unblock_cu.notFull) begin unblock_cu.enq(gpid); unblock_all.deq; end end
            ComputeType_MU: begin if (unblock_mu.notFull) begin unblock_mu.enq(gpid); unblock_all.deq; end end
            ComputeType_MMU: begin if (unblock_mmu.notFull) begin unblock_mmu.enq(gpid); unblock_all.deq; end end
            ComputeType_PMU: begin if (unblock_pmu.notFull) begin unblock_pmu.enq(gpid); unblock_all.deq; end end
            default: begin unblock_all.deq; end
        endcase
    endrule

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

    // Per-scheduler outputs for Tag_Request/Tag_Terminate with destination (merged later into preempt_request_fwd)
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemptionWithDest)) stp_io <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemptionWithDest)) stp_cu <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemptionWithDest)) stp_mu <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemptionWithDest)) stp_mmu <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemptionWithDest)) stp_pmu <- replicateM(mkPipelineFIFOF);

    // Per-scheduler outputs for Tag_StartReading (merged later into preempt_request)
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) stp_sr_io <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) stp_sr_cu <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) stp_sr_mu <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) stp_sr_mmu <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) stp_sr_pmu <- replicateM(mkPipelineFIFOF);

    Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) inv_io <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) inv_cu <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) inv_mu <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) inv_mmu <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) inv_pmu <- replicateM(mkPipelineFIFOF);

    // Create schedulers for each compute type (each has its own request/unblock FIFO)
    Scheduler#(3, MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config) scheduler_io <- mkScheduler(
        unblock_io,
        activity_io,
        map(get_reconfigure_io, io_units),
        requests_io,
        stp_io,
        stp_sr_io,
        inv_io,
        0,  // unit_base_offset (column 0)
        5,  // num_resource_types (5 types: IO, Compute, Meta, Matmul, PMU)
        5,  // num_x_resources_total (5 columns)
        1,  // num_x_for_this_type (1 column for IO, but units are at y=1,2,3)
        1,  // unit_y_offset (IO units start at y=1, not y=0)
        ComputeType_IO
    );

    // ComputeDirect scheduler: 4 units, column 1
    Scheduler#(4, MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMPUTE_DIRECT_Config) scheduler_compute <- mkScheduler(
        unblock_cu,
        activity_compute,
        map(get_reconfigure_compute, compute_units),
        requests_cu,
        stp_cu,
        stp_sr_cu,
        inv_cu,
        1,  // unit_base_offset (column 1)
        5,  // num_resource_types
        5,  // num_x_resources_total
        1,  // num_x_for_this_type (1 column)
        0,  // unit_y_offset (Compute units start at y=0)
        ComputeType_CU
    );

    // Meta scheduler: 4 units, column 2
    Scheduler#(4, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMETA_CHAIN_3_Config) scheduler_meta <- mkScheduler(
        unblock_mu,
        activity_meta,
        map(get_reconfigure_meta, meta_units),
        requests_mu,
        stp_mu,
        stp_sr_mu,
        inv_mu,
        2,  // unit_base_offset (column 2)
        5,  // num_resource_types
        5,  // num_x_resources_total
        1,  // num_x_for_this_type (1 column)
        0,  // unit_y_offset (Meta units start at y=0)
        ComputeType_MU
    );

    // Matmul scheduler: 4 units, column 3
    Scheduler#(4, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMATMUL_0PRE_0POST_Config) scheduler_matmul <- mkScheduler(
        unblock_mmu,
        activity_matmul,
        map(get_reconfigure_matmul, matmul_units),
        requests_mmu,
        stp_mmu,
        stp_sr_mmu,
        inv_mmu,
        3,  // unit_base_offset (column 3)
        5,  // num_resource_types
        5,  // num_x_resources_total
        1,  // num_x_for_this_type (1 column)
        0,  // unit_y_offset (Matmul units start at y=0)
        ComputeType_MMU
    );

    // PMU scheduler: 4 units, column 4
    Scheduler#(4, MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config) scheduler_pmu <- mkScheduler(
        unblock_pmu,
        activity_pmu,
        map(get_reconfigure_pmu, pmu_units),
        requests_pmu,
        stp_pmu,
        stp_sr_pmu,
        inv_pmu,
        4,  // unit_base_offset (column 4)
        5,  // num_resource_types
        5,  // num_x_resources_total
        1,  // num_x_for_this_type (1 column)
        0,  // unit_y_offset (PMU units start at y=0)
        ComputeType_PMU
    );

    // Wire units into the interconnects
    for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
        // IO at (0,1..3)
        for (Int#(4) i = 0; i < 3; i = i + 1) begin
            mkConnection(io_units[i].sends[p], interconnects[p].recv[i + 1][0]);
            mkConnection(io_units[i].recvs[p], interconnects[p].get[i + 1][0]);
        end
        // Compute at (1,0..3)
        for (Int#(4) i = 0; i < 4; i = i + 1) begin
            mkConnection(compute_units[i].sends[p], interconnects[p].recv[i][1]);
            mkConnection(compute_units[i].recvs[p], interconnects[p].get[i][1]);
        end
        // Meta at (2,0..3)
        for (Int#(4) i = 0; i < 4; i = i + 1) begin
            mkConnection(meta_units[i].sends[p], interconnects[p].recv[i][2]);
            mkConnection(meta_units[i].recvs[p], interconnects[p].get[i][2]);
        end
        // Matmul at (3,0..3)
        for (Int#(4) i = 0; i < 4; i = i + 1) begin
            mkConnection(matmul_units[i].sends[p], interconnects[p].recv[i][3]);
            mkConnection(matmul_units[i].recvs[p], interconnects[p].get[i][3]);
        end
        // PMU at (4,0..3)
        for (Int#(4) i = 0; i < 4; i = i + 1) begin
            mkConnection(pmu_units[i].sends[p], interconnects[p].recv[i][4]);
            mkConnection(pmu_units[i].recvs[p], interconnects[p].get[i][4]);
        end
    end

    // Wire PMU neighbor ports into the neighbor interconnect at their physical locations (x=4, y=0..3)
    // PMUs form a 2x2 grid at (x=4, y=0..1) and (x=4, y=2..3)
    // pmu_units are indexed as:
    //   0: (x=4, y=0)
    //   1: (x=4, y=1)
    //   2: (x=4, y=2)
    //   3: (x=4, y=3)
    // For the neighbor interconnect, we need to connect based on (y, x).

    // Outer y loops 0..1, inner x loops 0..1: PMUs at (4,0), (4,1), (4,2), (4,3)
    for (Int#(4) grid_y = 0; grid_y < 2; grid_y = grid_y + 1) begin
        for (Int#(4) grid_x = 0; grid_x < 2; grid_x = grid_x + 1) begin
            Int#(4) idx = grid_y * 2 + grid_x; // Map 2x2 grid to flat pmu_units vector
            mkConnection(pmu_units[idx].neighbor_out, neighbor_interconnect.recv[grid_y][grid_x]);
            mkConnection(pmu_units[idx].neighbor_in,  neighbor_interconnect.get[grid_y][grid_x]);
        end
    end

    // Preemption table at (0,0)
    for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
        mkConnection(preemption_table.from_preempt[p], interconnects[p].recv[0][0]);
        mkConnection(preemption_table.into_preempt[p], interconnects[p].get[0][0]);
    end

    // Merge scheduler->preemption Tag_StartReading traffic across compute types, per port
    Vector#(NUM_PORTS, Commit_Nto1_IFC#(5, SchedulerToPreemption)) stp_sr_arbs <- replicateM(mkSchedulerToPreemptionArbiter);
    for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
        mkConnection(stp_sr_io[p], stp_sr_arbs[p].inputs[0]);
        mkConnection(stp_sr_cu[p], stp_sr_arbs[p].inputs[1]);
        mkConnection(stp_sr_mu[p], stp_sr_arbs[p].inputs[2]);
        mkConnection(stp_sr_mmu[p], stp_sr_arbs[p].inputs[3]);
        mkConnection(stp_sr_pmu[p], stp_sr_arbs[p].inputs[4]);
        mkConnection(preemption_table.preempt_request[p], toGet(stp_sr_arbs[p].out));
    end

    // Merge scheduler->preemption Tag_Request/Tag_Terminate traffic (with dest) across compute types, per port
    Vector#(NUM_PORTS, Commit_Nto1_IFC#(5, SchedulerToPreemptionWithDest)) stp_fwd_arbs <- replicateM(mkSchedulerToPreemptionWithDestArbiter);
    for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
        mkConnection(stp_io[p], stp_fwd_arbs[p].inputs[0]);
        mkConnection(stp_cu[p], stp_fwd_arbs[p].inputs[1]);
        mkConnection(stp_mu[p], stp_fwd_arbs[p].inputs[2]);
        mkConnection(stp_mmu[p], stp_fwd_arbs[p].inputs[3]);
        mkConnection(stp_pmu[p], stp_fwd_arbs[p].inputs[4]);
        mkConnection(preemption_table.preempt_request_fwd[p], toGet(stp_fwd_arbs[p].out));
    end

    Commit_Nto1_IFC#(TMul#(NUM_RESOURCES, NUM_PORTS), StreamID) unblk_arb <- mkUnblockArbiter;
    Int#(8) np = fromInteger(valueOf(NUM_PORTS));
    // IO: 3
    for (Int#(8) i = 0; i < 3; i = i + 1) begin
        for (Int#(8) p = 0; p < np; p = p + 1) begin
            Int#(8) idx = 0 * np + i * np + p;
            mkConnection(io_units[i].unblock_token_out_fifo[p], unblk_arb.inputs[idx]);
        end
    end
    // Compute: 4
    for (Int#(8) i = 0; i < 4; i = i + 1) begin
        for (Int#(8) p = 0; p < np; p = p + 1) begin
            Int#(8) idx = 3 * np + i * np + p;
            mkConnection(compute_units[i].unblock_token_out_fifo[p], unblk_arb.inputs[idx]);
        end
    end
    // Meta: 4
    for (Int#(8) i = 0; i < 4; i = i + 1) begin
        for (Int#(8) p = 0; p < np; p = p + 1) begin
            Int#(8) idx = 7 * np + i * np + p;
            mkConnection(meta_units[i].unblock_token_out_fifo[p], unblk_arb.inputs[idx]);
        end
    end
    // Matmul: 4
    for (Int#(8) i = 0; i < 4; i = i + 1) begin
        for (Int#(8) p = 0; p < np; p = p + 1) begin
            Int#(8) idx = 11 * np + i * np + p;
            mkConnection(matmul_units[i].unblock_token_out_fifo[p], unblk_arb.inputs[idx]);
        end
    end
    // PMU: 4
    for (Int#(8) i = 0; i < 4; i = i + 1) begin
        for (Int#(8) p = 0; p < np; p = p + 1) begin
            Int#(8) idx = 15 * np + i * np + p;
            mkConnection(pmu_units[i].unblock_token_out_fifo[p], unblk_arb.inputs[idx]);
        end
    end

    rule convert_unblock_streamid if (unblk_arb.out.notEmpty &&& unblock_all.notFull);
        let sid = unblk_arb.out.first;
        unblk_arb.out.deq;
        unblock_all.enq(GlobalPortID { sid: sid, pid: 0 });
    endrule

    // Collect handshake requests from all units/ports into requests_all
    rule collect_requests;
        Bool done = False;
        // IO
        for (Int#(4) i = 0; i < 3; i = i + 1) begin
            for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
                if (!done &&& io_units[i].public_output_handshakes[p].has_next_request_to_scheduler() &&& requests_all.notFull) begin
                    let rc <- io_units[i].public_output_handshakes[p].get_next_request_to_scheduler();
                    requests_all.enq(tuple2(request_loc_of(rc), rc));
                    done = True;
                end
            end
        end
        // Compute
        for (Int#(4) i = 0; i < 4; i = i + 1) begin
            for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
                if (!done &&& compute_units[i].public_output_handshakes[p].has_next_request_to_scheduler() &&& requests_all.notFull) begin
                    let rc <- compute_units[i].public_output_handshakes[p].get_next_request_to_scheduler();
                    requests_all.enq(tuple2(request_loc_of(rc), rc));
                    done = True;
                end
            end
        end
        // Meta
        for (Int#(4) i = 0; i < 4; i = i + 1) begin
            for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
                if (!done &&& meta_units[i].public_output_handshakes[p].has_next_request_to_scheduler() &&& requests_all.notFull) begin
                    let rc <- meta_units[i].public_output_handshakes[p].get_next_request_to_scheduler();
                    requests_all.enq(tuple2(request_loc_of(rc), rc));
                    done = True;
                end
            end
        end
        // Matmul
        for (Int#(4) i = 0; i < 4; i = i + 1) begin
            for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
                if (!done &&& matmul_units[i].public_output_handshakes[p].has_next_request_to_scheduler() &&& requests_all.notFull) begin
                    let rc <- matmul_units[i].public_output_handshakes[p].get_next_request_to_scheduler();
                    requests_all.enq(tuple2(request_loc_of(rc), rc));
                    done = True;
                end
            end
        end
        // PMU
        for (Int#(4) i = 0; i < 4; i = i + 1) begin
            for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
                if (!done &&& pmu_units[i].public_output_handshakes[p].has_next_request_to_scheduler() &&& requests_all.notFull) begin
                    let rc <- pmu_units[i].public_output_handshakes[p].get_next_request_to_scheduler();
                    requests_all.enq(tuple2(request_loc_of(rc), rc));
                    done = True;
                end
            end
        end
    endrule

    // Merge invalidations from all schedulers/ports and broadcast to ALL output handshakes
    Vector#(NUM_PORTS, Commit_Nto1_IFC#(5, GlobalPortID)) inv_arbs <- replicateM(mkCommit_Nto1_CommitToFIFOF);
    for (Int#(8) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
        mkConnection(inv_io[p],  inv_arbs[p].inputs[0]);
        mkConnection(inv_cu[p],  inv_arbs[p].inputs[1]);
        mkConnection(inv_mu[p],  inv_arbs[p].inputs[2]);
        mkConnection(inv_mmu[p], inv_arbs[p].inputs[3]);
        mkConnection(inv_pmu[p], inv_arbs[p].inputs[4]);
    end

    (* descending_urgency = "broadcast_invalidate, broadcast_one_port_response" *)
    rule broadcast_invalidate;
        let id = inv_arbs[0].out.first;
        $display("Broadcasting invalidate for address ", fshow(id));
        // Broadcast to ALL output handshakes (they will drop if not relevant)
        for (Int#(4) i = 0; i < 3; i = i + 1) begin
            for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
                io_units[i].public_output_handshakes[p].put_response(tagged Tag_Reject inv_arbs[p].out.first);
            end
        end
        for (Int#(4) i = 0; i < 4; i = i + 1) begin
            for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
                compute_units[i].public_output_handshakes[p].put_response(tagged Tag_Reject inv_arbs[p].out.first);
                meta_units[i].public_output_handshakes[p].put_response(tagged Tag_Reject inv_arbs[p].out.first);
                matmul_units[i].public_output_handshakes[p].put_response(tagged Tag_Reject inv_arbs[p].out.first);
                pmu_units[i].public_output_handshakes[p].put_response(tagged Tag_Reject inv_arbs[p].out.first);
            end
        end
        for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            inv_arbs[p].out.deq;
        end
    endrule

    // Drain ONE input-side response per cycle and broadcast to ALL output handshakes (lookup response goes to ALL units)
    rule broadcast_one_port_response;
        Bool done = False;
        ResponseChannel resp = ?;

        for (Int#(4) i = 0; i < 3; i = i + 1) begin
            for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
                if (!done &&& io_units[i].get_port_responses[p].has_port_response()) begin
                    let r <- io_units[i].get_port_responses[p].get_port_response();
                    resp = r;
                    done = True;
                end
            end
        end
        for (Int#(4) i = 0; i < 4; i = i + 1) begin
            for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
                if (!done &&& compute_units[i].get_port_responses[p].has_port_response()) begin
                    let r <- compute_units[i].get_port_responses[p].get_port_response();
                    resp = r;
                    done = True;
                end
                if (!done &&& meta_units[i].get_port_responses[p].has_port_response()) begin
                    let r <- meta_units[i].get_port_responses[p].get_port_response();
                    resp = r;
                    done = True;
                end
                if (!done &&& matmul_units[i].get_port_responses[p].has_port_response()) begin
                    let r <- matmul_units[i].get_port_responses[p].get_port_response();
                    resp = r;
                    done = True;
                end
                if (!done &&& pmu_units[i].get_port_responses[p].has_port_response()) begin
                    let r <- pmu_units[i].get_port_responses[p].get_port_response();
                    resp = r;
                    done = True;
                end
            end
        end

        if (done) begin
            for (Int#(4) i = 0; i < 3; i = i + 1) begin
                for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
                    io_units[i].public_output_handshakes[p].put_response(resp);
                end
            end
            for (Int#(4) i = 0; i < 4; i = i + 1) begin
                for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
                    compute_units[i].public_output_handshakes[p].put_response(resp);
                    meta_units[i].public_output_handshakes[p].put_response(resp);
                    matmul_units[i].public_output_handshakes[p].put_response(resp);
                    pmu_units[i].public_output_handshakes[p].put_response(resp);
                end
            end
        end
    endrule

    InstructionDecoder#(AnyGroupConfig, NUM_INSTRUCTIONS) i_reader <- mkInstructionDecoder_AnyGroupConfig_NUM_INSTRUCTIONS;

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
// 
    // Activity update rules
    (* no_implicit_conditions *)
    rule save_activity_io;
        for (Int#(4) i = 0; i < 3; i = i + 1) begin 
            activity_io[i] <= io_units[i].get_activity();
        end
        for (Int#(4) i = 0; i < 4; i = i + 1) begin 
            activity_compute[i] <= compute_units[i].get_activity();
        end
        for (Int#(4) i = 0; i < 4; i = i + 1) begin 
            activity_meta[i] <= meta_units[i].get_activity();
        end
        for (Int#(4) i = 0; i < 4; i = i + 1) begin 
            activity_matmul[i] <= matmul_units[i].get_activity();
        end
        for (Int#(4) i = 0; i < 4; i = i + 1) begin 
            activity_pmu[i] <= pmu_units[i].get_activity();
        end
    endrule

    // Track how many consecutive cycles the preemption table has been idle
    Reg#(UInt#(6)) ptable_idle_counter <- mkReg(0);

    (* no_implicit_conditions *)
    rule track_ptable_idle;
        if (preemption_table.did_something())
            ptable_idle_counter <= 0;
        else if (ptable_idle_counter < 32)
            ptable_idle_counter <= ptable_idle_counter + 1;
    endrule

    rule fin;
        if (scheduler_io.is_finished()
            &&& scheduler_compute.is_finished()
            &&& scheduler_meta.is_finished()
            &&& scheduler_matmul.is_finished()
            &&& scheduler_pmu.is_finished()
            &&& ptable_idle_counter >= 32
            &&& preemption_table.all_request_queues_empty()) begin
            $display("All schedulers are finished and preemption table has been idle for 32 cycles with empty request queues");
            $finish;
        end
    endrule 
endmodule
