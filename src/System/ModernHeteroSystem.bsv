import Interconnect::*;
import VCInterconnect::*;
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
import PMU::*;
import TestBase::*;
import PMUTypes::*;

typedef 512 NUM_MAX_INSTRUCTIONS;

interface ModernHeteroSystem;
    interface InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS) decoder;
    interface Scheduler#(5, MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config) sched_io;
    interface Scheduler#(6, MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMPUTE_DIRECT_Config) sched_compute;
    interface Scheduler#(6, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMETA_CHAIN_3_Config) sched_meta;
    interface Scheduler#(6, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMATMUL_0PRE_0POST_Config) sched_matmul;
    interface Scheduler#(6, MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config) sched_pmu;
    method Bool is_initialized;
endinterface

(* synthesize *)
module mkModernHeteroSystem (ModernHeteroSystem);

    // Layout: 5 columns x 6 rows
    // Column 0: p-table at (0,0), IO at (0,1)..(0,5)
    // Column 1: ComputeDirect at (1,0)..(1,5)
    // Column 2: Meta at (2,0)..(2,5)
    // Column 3: Matmul at (3,0)..(3,5)
    // Column 4: PMU at (4,0)..(4,5)

    VCInterconnectIfc#(5, 6, NUM_PORTS) interconnect <- mkVCInterconnect_ModernHeteroSystem;
    NeighborInterconnectIfc#(NUM_PMUS_X, NUM_PMUS_Y) neighbor_interconnect <- mkNeighborInterconnect_PMUGrid;

    PagedMultiPortPreemptionTable_IFC#(NUM_ENTRIES, NUM_TOTAL_PAGES, NUM_PAGE_SIZE, NUM_RESOURCES, NUM_PORTS) preemption_table <- mkHeteroPreemptionTable;

    InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS) instruction_decoder <- mkInstructionDecoder;

    // IO at (0, 1..5)
    Vector#(5, ReconfigurableIO_3META) io_units = newVector;
    for (YLoc i = 0; i < 5; i = i + 1) begin
        io_units[i] <- mkReconfigurableIO_3META(Location { x: 0, y: i + 1 });
    end

    // Compute at (1, 0..5)
    Vector#(6, ReconfigurableCOMPUTE_DIRECT) compute_units = newVector;
    for (YLoc i = 0; i < 6; i = i + 1) begin
        compute_units[i] <- mkReconfigurableCOMPUTE_DIRECT(Location { x: 1, y: i });
    end

    // Meta at (2, 0..5)
    Vector#(6, ReconfigurableMETA_CHAIN_3) meta_units = newVector;
    for (YLoc i = 0; i < 6; i = i + 1) begin
        meta_units[i] <- mkReconfigurableMETA_CHAIN_3(Location { x: 2, y: i });
    end

    // Matmul at (3, 0..5)
    Vector#(6, ReconfigurableMATMUL_0PRE_0POST) matmul_units = newVector;
    for (YLoc i = 0; i < 6; i = i + 1) begin
        matmul_units[i] <- mkReconfigurableMATMUL_0PRE_0POST(Location { x: 3, y: i });
    end

    // PMU at (4, 0..5)
    Vector#(6, ReconfigurablePMU_3META_COMPUTE) pmu_units = newVector;
    for (UInt#(32) i = 0; i < 6; i = i + 1) begin
        XLoc neighbor_x = truncate(i % 3);
        YLoc neighbor_y = truncate(i / 3);
        Bool has_n = neighbor_y < fromInteger(valueOf(NUM_PMUS_Y) - 1);
        Bool has_s = neighbor_y > 0;
        Bool has_w = neighbor_x > 0;
        Bool has_e = neighbor_x < fromInteger(valueOf(NUM_PMUS_X) - 1);
        Vector#(NUM_DIRS, Bool) nflags = newVector;
        nflags[0] = has_n; nflags[1] = has_s; nflags[2] = has_w; nflags[3] = has_e;
        pmu_units[i] <- mkReconfigurablePMU_3META_COMPUTE(Location { x: 4, y: truncate(i) }, Location { x: neighbor_x, y: neighbor_y }, pack(nflags));
    end

    // Activity registers for each type
    Vector#(5, Reg#(NodeState)) activity_io <- replicateM(mkConfigRegU);
    Vector#(6, Reg#(NodeState)) activity_compute <- replicateM(mkConfigRegU);
    Vector#(6, Reg#(NodeState)) activity_meta <- replicateM(mkConfigRegU);
    Vector#(6, Reg#(NodeState)) activity_matmul <- replicateM(mkConfigRegU);
    Vector#(6, Reg#(NodeState)) activity_pmu <- replicateM(mkConfigRegU);

    // Scheduler request/unblock FIFOs
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_all <- mkPipelineFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_io <- mkPipelineFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_cu <- mkPipelineFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_mu <- mkPipelineFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_mmu <- mkPipelineFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_pmu <- mkPipelineFIFOF;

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

    // Per-scheduler outputs
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemptionWithDest)) stp_io <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemptionWithDest)) stp_cu <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemptionWithDest)) stp_mu <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemptionWithDest)) stp_mmu <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemptionWithDest)) stp_pmu <- replicateM(mkPipelineFIFOF);

    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) stp_sr_io <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) stp_sr_cu <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) stp_sr_mu <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) stp_sr_mmu <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) stp_sr_pmu <- replicateM(mkPipelineFIFOF);

    FIFOF#(GlobalPortID) inv_io <- mkPipelineFIFOF;
    FIFOF#(GlobalPortID) inv_cu <- mkPipelineFIFOF;
    FIFOF#(GlobalPortID) inv_mu <- mkPipelineFIFOF;
    FIFOF#(GlobalPortID) inv_mmu <- mkPipelineFIFOF;
    FIFOF#(GlobalPortID) inv_pmu <- mkPipelineFIFOF;

    // Schedulers
    Scheduler#(5, MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config) scheduler_io <- mkScheduler(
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
    Scheduler#(6, MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMPUTE_DIRECT_Config) scheduler_compute <- mkScheduler(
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
    Scheduler#(6, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMETA_CHAIN_3_Config) scheduler_meta <- mkScheduler(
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
    Scheduler#(6, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMATMUL_0PRE_0POST_Config) scheduler_matmul <- mkScheduler(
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
    Scheduler#(6, MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config) scheduler_pmu <- mkScheduler(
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

    // Wire units into the VC interconnect
    for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
        for (Int#(4) i = 0; i < 5; i = i + 1) begin
            mkConnection(io_units[i].sends[p], interconnect.recv[i + 1][0][p]);
            mkConnection(io_units[i].recvs[p], interconnect.get[i + 1][0][p]);
        end
        for (Int#(4) i = 0; i < 6; i = i + 1) begin
            mkConnection(compute_units[i].sends[p], interconnect.recv[i][1][p]);
            mkConnection(compute_units[i].recvs[p], interconnect.get[i][1][p]);
        end
        for (Int#(4) i = 0; i < 6; i = i + 1) begin
            mkConnection(meta_units[i].sends[p], interconnect.recv[i][2][p]);
            mkConnection(interconnect.get[i][2][p], meta_units[i].recvs[p]);
        end
        for (Int#(4) i = 0; i < 6; i = i + 1) begin
            mkConnection(matmul_units[i].sends[p], interconnect.recv[i][3][p]);
            mkConnection(interconnect.get[i][3][p], matmul_units[i].recvs[p]);
        end
        for (Int#(4) i = 0; i < 6; i = i + 1) begin
            mkConnection(pmu_units[i].sends[p], interconnect.recv[i][4][p]);
            mkConnection(pmu_units[i].recvs[p], interconnect.get[i][4][p]);
        end
    end

    // Preemption table at (0,0)
    for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
        mkConnection(preemption_table.from_preempt[p], interconnect.recv[0][0][p]);
        mkConnection(preemption_table.into_preempt[p], interconnect.get[0][0][p]);
    end

    // Wire PMU neighbor ports into the neighbor interconnect (3x2 grid)
    for (Int#(4) grid_y = 0; grid_y < 2; grid_y = grid_y + 1) begin
        for (Int#(4) grid_x = 0; grid_x < 3; grid_x = grid_x + 1) begin
            Int#(4) idx = grid_y * 3 + grid_x;
            mkConnection(pmu_units[idx].neighbor_out, neighbor_interconnect.recv[grid_y][grid_x]);
            mkConnection(pmu_units[idx].neighbor_in,  neighbor_interconnect.get[grid_y][grid_x]);
        end
    end

    // Wire BFS channels between adjacent PMU units in the 3x2 grid
    // DIR_N=0, DIR_S=1, DIR_W=2, DIR_E=3
    for (Integer gy = 0; gy < valueOf(NUM_PMUS_Y); gy = gy + 1) begin
        for (Integer gx = 0; gx < valueOf(NUM_PMUS_X); gx = gx + 1) begin
            Integer idx = gy * valueOf(NUM_PMUS_X) + gx;
            if (gx + 1 < valueOf(NUM_PMUS_X)) begin
                Integer n_idx = gy * valueOf(NUM_PMUS_X) + (gx + 1);
                mkConnection(pmu_units[idx].bfs_out_req_space[3], pmu_units[n_idx].bfs_in_req_space[2]);
                mkConnection(pmu_units[n_idx].bfs_out_req_space[2], pmu_units[idx].bfs_in_req_space[3]);
                mkConnection(pmu_units[idx].bfs_out_rsp_space[3], pmu_units[n_idx].bfs_in_rsp_space[2]);
                mkConnection(pmu_units[n_idx].bfs_out_rsp_space[2], pmu_units[idx].bfs_in_rsp_space[3]);
                mkConnection(pmu_units[idx].bfs_out_dealloc[3], pmu_units[n_idx].bfs_in_dealloc[2]);
                mkConnection(pmu_units[n_idx].bfs_out_dealloc[2], pmu_units[idx].bfs_in_dealloc[3]);
                mkConnection(pmu_units[idx].bfs_out_upd[3], pmu_units[n_idx].bfs_in_upd[2]);
                mkConnection(pmu_units[n_idx].bfs_out_upd[2], pmu_units[idx].bfs_in_upd[3]);
                mkConnection(pmu_units[idx].bfs_out_req_data[3], pmu_units[n_idx].bfs_in_req_data[2]);
                mkConnection(pmu_units[n_idx].bfs_out_req_data[2], pmu_units[idx].bfs_in_req_data[3]);
            end
            if (gy + 1 < valueOf(NUM_PMUS_Y)) begin
                Integer n_idx = (gy + 1) * valueOf(NUM_PMUS_X) + gx;
                mkConnection(pmu_units[idx].bfs_out_req_space[0], pmu_units[n_idx].bfs_in_req_space[1]);
                mkConnection(pmu_units[n_idx].bfs_out_req_space[1], pmu_units[idx].bfs_in_req_space[0]);
                mkConnection(pmu_units[idx].bfs_out_rsp_space[0], pmu_units[n_idx].bfs_in_rsp_space[1]);
                mkConnection(pmu_units[n_idx].bfs_out_rsp_space[1], pmu_units[idx].bfs_in_rsp_space[0]);
                mkConnection(pmu_units[idx].bfs_out_dealloc[0], pmu_units[n_idx].bfs_in_dealloc[1]);
                mkConnection(pmu_units[n_idx].bfs_out_dealloc[1], pmu_units[idx].bfs_in_dealloc[0]);
                mkConnection(pmu_units[idx].bfs_out_upd[0], pmu_units[n_idx].bfs_in_upd[1]);
                mkConnection(pmu_units[n_idx].bfs_out_upd[1], pmu_units[idx].bfs_in_upd[0]);
                mkConnection(pmu_units[idx].bfs_out_req_data[0], pmu_units[n_idx].bfs_in_req_data[1]);
                mkConnection(pmu_units[n_idx].bfs_out_req_data[1], pmu_units[idx].bfs_in_req_data[0]);
            end
        end
    end

    // TODO: This is still kind of cheap. NoC routing: shared bus with per-destination delivery (3x2 PMU grid)
    FIFOF#(PMUNocBits) noc_bus <- mkSizedFIFOF(16);
    Vector#(TMul#(NUM_PMUS_X, NUM_PMUS_Y), FIFOF#(PMUNocBits)) noc_dst <- replicateM(mkSizedFIFOF(8));

    for (Integer i = 0; i < valueOf(NUM_PMUS_X) * valueOf(NUM_PMUS_Y); i = i + 1) begin
        mkConnection(toGet(noc_dst[i]), pmu_units[i].bfs_noc_in);
        rule noc_src;
            let b <- pmu_units[i].bfs_noc_out.get();
            noc_bus.enq(b);
        endrule
    end

    rule noc_deliver (noc_bus.notEmpty);
        PMUNocMsg msg = unpack(noc_bus.first);
        UInt#(4) idx = extend(msg.hdr.target_y) * fromInteger(valueOf(NUM_PMUS_X)) + extend(msg.hdr.target_x);
        if (noc_dst[idx].notFull) begin
            noc_bus.deq;
            noc_dst[idx].enq(noc_bus.first);
        end
    endrule

    rule meta_has_something;
        if (stp_sr_mu[0].notEmpty) begin
            $display("Meta scheduler has something");
        end
    endrule 

    // Merge scheduler->preemption Tag_StartReading traffic
    Vector#(NUM_PORTS, Commit_Nto1_IFC#(5, SchedulerToPreemption)) stp_sr_arbs <- replicateM(mkSchedulerToPreemptionArbiter);
    for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
        mkConnection(stp_sr_io[p], stp_sr_arbs[p].inputs[0]);
        mkConnection(stp_sr_cu[p], stp_sr_arbs[p].inputs[1]);
        mkConnection(stp_sr_mu[p], stp_sr_arbs[p].inputs[2]);
        mkConnection(stp_sr_mmu[p], stp_sr_arbs[p].inputs[3]);
        mkConnection(stp_sr_pmu[p], stp_sr_arbs[p].inputs[4]);
        // mkConnection(preemption_table.preempt_request[p], toGet(stp_sr_arbs[p].out));
    end

    for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
        rule forward_req if (stp_sr_arbs[p].out.notEmpty);
            let req = stp_sr_arbs[p].out.first();
            preemption_table.preempt_request[p].datain(req);
            $display("forwarded request to preemption table port %0d", p);
        endrule 

        rule forward_deq if (preemption_table.preempt_request[p].accept());
            $display("Accepted request from port %0d", p);
            stp_sr_arbs[p].out.deq();
        endrule 
    end

    // Merge scheduler->preemption Tag_Request/Tag_Terminate traffic (with dest)
    Vector#(NUM_PORTS, Commit_Nto1_IFC#(5, SchedulerToPreemptionWithDest)) stp_fwd_arbs <- replicateM(mkSchedulerToPreemptionWithDestArbiter);
    for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
        mkConnection(stp_io[p], stp_fwd_arbs[p].inputs[0]);
        mkConnection(stp_cu[p], stp_fwd_arbs[p].inputs[1]);
        mkConnection(stp_mu[p], stp_fwd_arbs[p].inputs[2]);
        mkConnection(stp_mmu[p], stp_fwd_arbs[p].inputs[3]);
        mkConnection(stp_pmu[p], stp_fwd_arbs[p].inputs[4]);
        mkConnection(preemption_table.preempt_request_fwd[p], toGet(stp_fwd_arbs[p].out));
    end

    // Unblock token arbiter
    Commit_Nto1_IFC#(TMul#(NUM_RESOURCES, NUM_PORTS), StreamID) unblk_arb <- mkUnblockArbiter;
    Int#(8) np = fromInteger(valueOf(NUM_PORTS));
    for (Int#(8) i = 0; i < 5; i = i + 1) begin
        for (Int#(8) p = 0; p < np; p = p + 1) begin
            Int#(8) idx = 0 * np + i * np + p;
            mkConnection(io_units[i].unblock_token_out_fifo[p], unblk_arb.inputs[idx]);
        end
    end
    for (Int#(8) i = 0; i < 6; i = i + 1) begin
        for (Int#(8) p = 0; p < np; p = p + 1) begin
            Int#(8) idx = 5 * np + i * np + p;
            mkConnection(compute_units[i].unblock_token_out_fifo[p], unblk_arb.inputs[idx]);
        end
    end
    for (Int#(8) i = 0; i < 6; i = i + 1) begin
        for (Int#(8) p = 0; p < np; p = p + 1) begin
            Int#(8) idx = 11 * np + i * np + p;
            mkConnection(meta_units[i].unblock_token_out_fifo[p], unblk_arb.inputs[idx]);
        end
    end
    for (Int#(8) i = 0; i < 6; i = i + 1) begin
        for (Int#(8) p = 0; p < np; p = p + 1) begin
            Int#(8) idx = 17 * np + i * np + p;
            mkConnection(matmul_units[i].unblock_token_out_fifo[p], unblk_arb.inputs[idx]);
        end
    end
    for (Int#(8) i = 0; i < 6; i = i + 1) begin
        for (Int#(8) p = 0; p < np; p = p + 1) begin
            Int#(8) idx = 23 * np + i * np + p;
            mkConnection(pmu_units[i].unblock_token_out_fifo[p], unblk_arb.inputs[idx]);
        end
    end

    rule convert_unblock_streamid if (unblk_arb.out.notEmpty &&& unblock_all.notFull);
        let sid = unblk_arb.out.first;
        unblk_arb.out.deq;
        unblock_all.enq(GlobalPortID { sid: sid, pid: 0 });
    endrule

    // Collect handshake requests from all units/ports into requests_all
    FIFO_Nto1_IFC#(TMul#(29, NUM_PORTS), Tuple2#(Location, RequestChannel)) req_arb <- mkFIFO_Nto1;
    for (Int#(32) i = 0; i < 5; i = i + 1) begin
        for (Int#(32) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            rule collect_req_io;
                let rc <- io_units[i].public_output_handshakes[p].get_next_request_to_scheduler();
                req_arb.inputs_fifo[4 * i + p].enq(tuple2(request_loc_of(rc), rc));
            endrule
        end
    end
    for (Int#(32) i = 0; i < 6; i = i + 1) begin
        for (Int#(32) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            rule collect_req_compute;
                let rc <- compute_units[i].public_output_handshakes[p].get_next_request_to_scheduler();
                req_arb.inputs_fifo[4 * 5 + 4 * i + p].enq(tuple2(request_loc_of(rc), rc));
            endrule
        end
    end
    for (Int#(32) i = 0; i < 6; i = i + 1) begin
        for (Int#(32) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            rule collect_req_meta;
                let rc <- meta_units[i].public_output_handshakes[p].get_next_request_to_scheduler();
                req_arb.inputs_fifo[4 * 11 + 4 * i + p].enq(tuple2(request_loc_of(rc), rc));
            endrule
        end
    end
    for (Int#(32) i = 0; i < 6; i = i + 1) begin
        for (Int#(32) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            rule collect_req_matmul;
                let rc <- matmul_units[i].public_output_handshakes[p].get_next_request_to_scheduler();
                req_arb.inputs_fifo[4 * 17 + 4 * i + p].enq(tuple2(request_loc_of(rc), rc));
            endrule
        end
    end
    for (Int#(32) i = 0; i < 6; i = i + 1) begin
        for (Int#(32) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            rule collect_req_pmu;
                let rc <- pmu_units[i].public_output_handshakes[p].get_next_request_to_scheduler();
                req_arb.inputs_fifo[4 * 23 + 4 * i + p].enq(tuple2(request_loc_of(rc), rc));
            endrule
        end
    end
    rule fwd_requests;
        requests_all.enq(req_arb.out.first);
        req_arb.out.deq;
    endrule

    // Invalidation arbiter
    Commit_Nto1_IFC#(5, GlobalPortID) inv_arb <- mkInvalidationArbiter;
    mkConnection(inv_io,  inv_arb.inputs[0]);
    mkConnection(inv_cu,  inv_arb.inputs[1]);
    mkConnection(inv_mu,  inv_arb.inputs[2]);
    mkConnection(inv_mmu, inv_arb.inputs[3]);
    mkConnection(inv_pmu, inv_arb.inputs[4]);

    // Response collection (N-to-1)
    FIFO_Nto1_IFC#(TMul#(29, NUM_PORTS), ResponseChannel) resp_arb <- mkFIFO_Nto1;
    for (Int#(32) i = 0; i < 5; i = i + 1) begin
        for (Int#(32) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            rule collect_resp_io if (io_units[i].get_port_responses[p].has_port_response());
                let r <- io_units[i].get_port_responses[p].get_port_response();
                resp_arb.inputs_fifo[4 * i + p].enq(r);
            endrule
        end
    end
    for (Int#(32) i = 0; i < 6; i = i + 1) begin
        for (Int#(32) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            rule collect_resp_compute if (compute_units[i].get_port_responses[p].has_port_response());
                let r <- compute_units[i].get_port_responses[p].get_port_response();
                resp_arb.inputs_fifo[4 * 5 + 4 * i + p].enq(r);
            endrule
            rule collect_resp_meta if (meta_units[i].get_port_responses[p].has_port_response());
                let r <- meta_units[i].get_port_responses[p].get_port_response();
                resp_arb.inputs_fifo[4 * 11 + 4 * i + p].enq(r);
            endrule
            rule collect_resp_matmul if (matmul_units[i].get_port_responses[p].has_port_response());
                let r <- matmul_units[i].get_port_responses[p].get_port_response();
                resp_arb.inputs_fifo[4 * 17 + 4 * i + p].enq(r);
            endrule
            rule collect_resp_pmu if (pmu_units[i].get_port_responses[p].has_port_response());
                let r <- pmu_units[i].get_port_responses[p].get_port_response();
                resp_arb.inputs_fifo[4 * 23 + 4 * i + p].enq(r);
            endrule
        end
    end

    // Broadcast 1-to-N for responses and invalidations
    Broadcast_1toN_IFC#(TMul#(29, NUM_PORTS), ResponseChannel) resp_bcast <- mkBroadcast_1toN;
    Broadcast_1toN_IFC#(TMul#(29, NUM_PORTS), GlobalPortID) inv_bcast <- mkBroadcast_1toN;

    // Choke point: transfer into broadcast FIFOs
    rule broadcast_one_port_response;
        resp_bcast.in.enq(resp_arb.out.first);
        resp_arb.out.deq;
    endrule

    rule broadcast_invalidate;
        inv_bcast.in.enq(inv_arb.out.first);
        inv_arb.out.deq;
    endrule

    // Delivery: one rule per unit/port, inv priority over resp
    // Each rule sets pid to match the port so put_response matches current_config
    for (Int#(32) i = 0; i < 5; i = i + 1) begin
        for (Int#(32) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            rule deliver_io;
                Int#(32) idx = 4 * i + p;
                PortID port_id = unpack(truncate(pack(p)));
                if (inv_bcast.outputs[idx].dataout matches tagged Valid .id) begin
                    io_units[i].public_output_handshakes[p].put_response(tagged Tag_Reject GlobalPortID { sid: id.sid, pid: port_id });
                    inv_bcast.outputs[idx].ack;
                end else if (resp_bcast.outputs[idx].dataout matches tagged Valid .resp) begin
                    io_units[i].public_output_handshakes[p].put_response(resp);
                    resp_bcast.outputs[idx].ack;
                end
            endrule
        end
    end
    for (Int#(32) i = 0; i < 6; i = i + 1) begin
        for (Int#(32) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            rule deliver_compute;
                Int#(32) idx = 4 * 5 + 4 * i + p;
                PortID port_id = unpack(truncate(pack(p)));
                if (inv_bcast.outputs[idx].dataout matches tagged Valid .id) begin
                    compute_units[i].public_output_handshakes[p].put_response(tagged Tag_Reject GlobalPortID { sid: id.sid, pid: port_id });
                    inv_bcast.outputs[idx].ack;
                end else if (resp_bcast.outputs[idx].dataout matches tagged Valid .resp) begin
                    compute_units[i].public_output_handshakes[p].put_response(resp);
                    resp_bcast.outputs[idx].ack;
                end
            endrule
            rule deliver_meta;
                Int#(32) idx = 4 * 11 + 4 * i + p;
                PortID port_id = unpack(truncate(pack(p)));
                if (inv_bcast.outputs[idx].dataout matches tagged Valid .id) begin
                    meta_units[i].public_output_handshakes[p].put_response(tagged Tag_Reject GlobalPortID { sid: id.sid, pid: port_id });
                    inv_bcast.outputs[idx].ack;
                end else if (resp_bcast.outputs[idx].dataout matches tagged Valid .resp) begin
                    meta_units[i].public_output_handshakes[p].put_response(resp);
                    resp_bcast.outputs[idx].ack;
                end
            endrule
            rule deliver_matmul;
                Int#(32) idx = 4 * 17 + 4 * i + p;
                PortID port_id = unpack(truncate(pack(p)));
                if (inv_bcast.outputs[idx].dataout matches tagged Valid .id) begin
                    matmul_units[i].public_output_handshakes[p].put_response(tagged Tag_Reject GlobalPortID { sid: id.sid, pid: port_id });
                    inv_bcast.outputs[idx].ack;
                end else if (resp_bcast.outputs[idx].dataout matches tagged Valid .resp) begin
                    matmul_units[i].public_output_handshakes[p].put_response(resp);
                    resp_bcast.outputs[idx].ack;
                end
            endrule
            rule deliver_pmu;
                Int#(32) idx = 4 * 23 + 4 * i + p;
                PortID port_id = unpack(truncate(pack(p)));
                if (inv_bcast.outputs[idx].dataout matches tagged Valid .id) begin
                    pmu_units[i].public_output_handshakes[p].put_response(tagged Tag_Reject GlobalPortID { sid: id.sid, pid: port_id });
                    inv_bcast.outputs[idx].ack;
                end else if (resp_bcast.outputs[idx].dataout matches tagged Valid .resp) begin
                    pmu_units[i].public_output_handshakes[p].put_response(resp);
                    resp_bcast.outputs[idx].ack;
                end
            endrule
        end
    end

   // Activity update rules
    (* no_implicit_conditions *)
    rule save_activity;
        for (Int#(4) i = 0; i < 5; i = i + 1)
            activity_io[i] <= io_units[i].get_activity();
        for (Int#(4) i = 0; i < 6; i = i + 1)
            activity_compute[i] <= compute_units[i].get_activity();
        for (Int#(4) i = 0; i < 6; i = i + 1)
            activity_meta[i] <= meta_units[i].get_activity();
        for (Int#(4) i = 0; i < 6; i = i + 1)
            activity_matmul[i] <= matmul_units[i].get_activity();
        for (Int#(4) i = 0; i < 6; i = i + 1)
            activity_pmu[i] <= pmu_units[i].get_activity();
    endrule

    interface decoder = instruction_decoder;
    interface sched_io = scheduler_io;
    interface sched_compute = scheduler_compute;
    interface sched_meta = scheduler_meta;
    interface sched_matmul = scheduler_matmul;
    interface sched_pmu = scheduler_pmu;
    method Bool is_initialized = preemption_table.is_initialized;

endmodule

// [timeout_minutes=0.00001]
module mkModernHeteroSystemTest (Test);

    ModernHeteroSystem sys <- mkModernHeteroSystem;

    mkAutoFSM(seq
        while (sys.decoder.hasMore) action
            let cfg <- sys.decoder.readInstruction();
            case (cfg) matches
                tagged Tag_IO_3META .c:
                    sys.sched_io.write_config(c, c.ready);
                tagged Tag_COMPUTE_DIRECT .c:
                    sys.sched_compute.write_config(c, c.ready);
                tagged Tag_META_CHAIN_3 .c:
                    sys.sched_meta.write_config(c, c.ready);
                tagged Tag_MATMUL_0PRE_0POST .c:
                    sys.sched_matmul.write_config(c, c.ready);
                tagged Tag_PMU_3META_COMPUTE .c:
                    sys.sched_pmu.write_config(c, c.ready);
            endcase
        endaction

        await(sys.is_initialized);

        action
            sys.sched_io.start();
            sys.sched_compute.start();
            sys.sched_meta.start();
            sys.sched_matmul.start();
            sys.sched_pmu.start();
        endaction

        await(sys.sched_io.is_finished
           && sys.sched_compute.is_finished
           && sys.sched_meta.is_finished
           && sys.sched_matmul.is_finished
           && sys.sched_pmu.is_finished);

        repeat (1000) noAction;
        $display("Test complete");

        test_success();
    endseq);

endmodule
