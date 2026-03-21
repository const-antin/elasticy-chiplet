import Interconnect::*;
import VCInterconnect::*;
import NeighborInterconnect::*;
import Scheduler::*;
import Types::*;
import InterconnectTypes::*;
import Vector::*;
import BuildVector::*;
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
import SynthInterconnect::*;
import SynthPreemptionTable::*;
import SynthUnblockArbiter::*;
import SynthRequestArbiter::*;
import SynthResponseArbiter::*;
import SynthResponseBroadcast::*;
import SynthInvalidationBroadcast::*;
import SynthSchedulerToPreemptionArbiter::*;
import SynthSchedulerToPreemptionWithDestArbiter::*;
import SynthInvalidationArbiter::*;
import SynthInstructionDecoder::*;
import SynthIOScheduler::*;
import SynthComputeDirectScheduler::*;
import SynthMetaScheduler::*;
import SynthMatmulScheduler::*;
import SynthPMUScheduler::*;
import PMU::*;
import TestBase::*;
import PMUTypes::*;
import SchedulerImport::*;

typedef 512 NUM_MAX_INSTRUCTIONS;

interface ModernHeteroSystem;
    interface InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS) decoder;
    interface Scheduler#(NUM_IO, MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config) sched_io;
    interface Scheduler#(NUM_CU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMPUTE_DIRECT_Config) sched_compute;
    interface Scheduler#(NUM_MU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMETA_CHAIN_3_Config) sched_meta;
    interface Scheduler#(NUM_MMU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMATMUL_0PRE_0POST_Config) sched_matmul;
    interface Scheduler#(NUM_PMU, MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config) sched_pmu;
    method Bool is_initialized;
    method Action print_all_pmu_stats();
endinterface

(* synthesize *)
module mkModernHeteroSystem (ModernHeteroSystem);

    Integer n = valueOf(GRID_N);
    Integer n_io  = valueOf(NUM_IO);
    Integer n_cu  = valueOf(NUM_CU);
    Integer n_mu  = valueOf(NUM_MU);
    Integer n_mmu = valueOf(NUM_MMU);
    Integer n_pmu = valueOf(NUM_PMU);
    Integer n_ports = valueOf(NUM_PORTS);

    Integer base_io  = 0;
    Integer base_cu  = n_io;
    Integer base_mu  = n_io + n_cu;
    Integer base_mmu = n_io + n_cu + n_mu;
    Integer base_pmu = n_io + n_cu + n_mu + n_mmu;

    VCInterconnectIfc#(HETERO_IC_WIDTH, HETERO_IC_HEIGHT, NUM_PORTS) interconnect <- mkVCInterconnect_ModernHeteroSystem;
    NeighborInterconnectIfc#(NUM_PMUS_X, NUM_PMUS_Y) neighbor_interconnect <- mkNeighborInterconnect_PMUGrid;

    PagedMultiPortPreemptionTable_IFC#(NUM_ENTRIES, NUM_TOTAL_PAGES, NUM_PAGE_SIZE, NUM_RESOURCES, NUM_PORTS) preemption_table <- mkHeteroPreemptionTable;

    InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS) instruction_decoder <- mkInstructionDecoder;

    // Grid position helpers (derived from GRID_N)
    function XLoc io_x(Integer i);
        if (i < n)       return fromInteger(2*i + 1);
        else if (i < 2*n) return 0;
        else              return fromInteger(2*(i - 2*n) + 1);
    endfunction
    function YLoc io_y(Integer i);
        if (i < n)        return 0;
        else if (i < 2*n) return fromInteger(2*(i - n) + 1);
        else              return fromInteger(2*n + 1);
    endfunction

    function XLoc mmu_x(Integer i);  return fromInteger(2*(i % n) + 1);  endfunction
    function YLoc mmu_y(Integer i);  return fromInteger(2*(i / n) + 1);  endfunction

    function XLoc pmu_gx(Integer i); return fromInteger(2*(i % n) + 2);  endfunction
    function YLoc pmu_gy(Integer i); return fromInteger(2*(i / n) + 1);  endfunction

    function XLoc mu_x(Integer i);   return fromInteger(2*(i % n) + 1);  endfunction
    function YLoc mu_y(Integer i);   return fromInteger(2*(i / n) + 2);  endfunction

    function XLoc cu_x(Integer i);   return fromInteger(2*(i % n) + 2);  endfunction
    function YLoc cu_y(Integer i);   return fromInteger(2*(i / n) + 2);  endfunction

    // IO units
    Vector#(NUM_IO, ReconfigurableIO_3META) io_units = newVector;
    for (Integer i = 0; i < n_io; i = i + 1) begin
        io_units[i] <- mkReconfigurableIO_3META(Location { x: io_x(i), y: io_y(i) });
    end

    // CU (Compute) units
    Vector#(NUM_CU, ReconfigurableCOMPUTE_DIRECT) compute_units = newVector;
    for (Integer i = 0; i < n_cu; i = i + 1) begin
        compute_units[i] <- mkReconfigurableCOMPUTE_DIRECT(Location { x: cu_x(i), y: cu_y(i) });
    end

    // MU (Meta) units
    Vector#(NUM_MU, ReconfigurableMETA_CHAIN_3) meta_units = newVector;
    for (Integer i = 0; i < n_mu; i = i + 1) begin
        meta_units[i] <- mkReconfigurableMETA_CHAIN_3(Location { x: mu_x(i), y: mu_y(i) });
    end

    // MMU (Matmul) units
    Vector#(NUM_MMU, ReconfigurableMATMUL_0PRE_0POST) matmul_units = newVector;
    for (Integer i = 0; i < n_mmu; i = i + 1) begin
        matmul_units[i] <- mkReconfigurableMATMUL_0PRE_0POST(Location { x: mmu_x(i), y: mmu_y(i) });
    end

    // PMU units
    Vector#(NUM_PMU, ReconfigurablePMU_3META_COMPUTE) pmu_units = newVector;
    for (Integer i = 0; i < n_pmu; i = i + 1) begin
        Integer nx = i % valueOf(NUM_PMUS_X);
        Integer ny = i / valueOf(NUM_PMUS_X);
        Bool has_n = ny < valueOf(NUM_PMUS_Y) - 1;
        Bool has_s = ny > 0;
        Bool has_w = nx > 0;
        Bool has_e = nx < valueOf(NUM_PMUS_X) - 1;
        Vector#(NUM_DIRS, Bool) nflags = newVector;
        nflags[0] = has_n; nflags[1] = has_s; nflags[2] = has_w; nflags[3] = has_e;
        pmu_units[i] <- mkReconfigurablePMU_3META_COMPUTE(
            Location { x: pmu_gx(i), y: pmu_gy(i) },
            Location { x: fromInteger(nx), y: fromInteger(ny) },
            pack(nflags)
        );
    end

    FIFOF#(Tuple2#(Location, RequestChannel)) requests_all <- mkPipelineFIFOF;
    FIFOF#(GlobalPortID) unblock_all <- mkPipelineFIFOF;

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

    Scheduler#(NUM_IO, MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config) scheduler_io <- mkIOScheduler;
    Scheduler#(NUM_CU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMPUTE_DIRECT_Config) scheduler_compute <- mkComputeDirectScheduler;
    Scheduler#(NUM_MU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMETA_CHAIN_3_Config) scheduler_meta <- mkMetaScheduler;
    Scheduler#(NUM_MMU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMATMUL_0PRE_0POST_Config) scheduler_matmul <- mkMatmulScheduler;
    Scheduler#(NUM_PMU, MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config) scheduler_pmu <- mkPMUScheduler;

    rule demux_requests if (requests_all.notEmpty);
        let t = requests_all.first;
        let rc = tpl_2(t);
        let id = request_id_of(rc);
        requests_all.deq;
        case (id.sid.compute_type) matches
            ComputeType_IO:  scheduler_io.request_from_ic_fifo.enq(t);
            ComputeType_CU:  scheduler_compute.request_from_ic_fifo.enq(t);
            ComputeType_MU:  scheduler_meta.request_from_ic_fifo.enq(t);
            ComputeType_MMU: scheduler_matmul.request_from_ic_fifo.enq(t);
            ComputeType_PMU: scheduler_pmu.request_from_ic_fifo.enq(t);
            default: noAction;
        endcase
    endrule

    rule demux_unblock if (unblock_all.notEmpty);
        let gpid = unblock_all.first;
        unblock_all.deq;
        case (gpid.sid.compute_type) matches
            ComputeType_IO:  scheduler_io.unblock_token_in_fifo.enq(gpid);
            ComputeType_CU:  scheduler_compute.unblock_token_in_fifo.enq(gpid);
            ComputeType_MU:  scheduler_meta.unblock_token_in_fifo.enq(gpid);
            ComputeType_MMU: scheduler_matmul.unblock_token_in_fifo.enq(gpid);
            ComputeType_PMU: scheduler_pmu.unblock_token_in_fifo.enq(gpid);
            default: noAction;
        endcase
    endrule

    // Drain allocation requests from schedulers and reconfigure compute units
    for (Integer i = 0; i < n_io; i = i + 1) begin
        rule drain_allocate_io;
            let t = scheduler_io.requests_to_allocate_fifos[i].first;
            scheduler_io.requests_to_allocate_fifos[i].deq;
            let _ <- io_units[i].reconfigure_me(tpl_1(t), tpl_2(t));
        endrule
    end
    for (Integer i = 0; i < n_cu; i = i + 1) begin
        rule drain_allocate_compute;
            let t = scheduler_compute.requests_to_allocate_fifos[i].first;
            scheduler_compute.requests_to_allocate_fifos[i].deq;
            let _ <- compute_units[i].reconfigure_me(tpl_1(t), tpl_2(t));
        endrule
    end
    for (Integer i = 0; i < n_mu; i = i + 1) begin
        rule drain_allocate_meta;
            let t = scheduler_meta.requests_to_allocate_fifos[i].first;
            scheduler_meta.requests_to_allocate_fifos[i].deq;
            let _ <- meta_units[i].reconfigure_me(tpl_1(t), tpl_2(t));
        endrule
    end
    for (Integer i = 0; i < n_mmu; i = i + 1) begin
        rule drain_allocate_matmul;
            let t = scheduler_matmul.requests_to_allocate_fifos[i].first;
            scheduler_matmul.requests_to_allocate_fifos[i].deq;
            let _ <- matmul_units[i].reconfigure_me(tpl_1(t), tpl_2(t));
        endrule
    end
    for (Integer i = 0; i < n_pmu; i = i + 1) begin
        rule drain_allocate_pmu;
            let t = scheduler_pmu.requests_to_allocate_fifos[i].first;
            scheduler_pmu.requests_to_allocate_fifos[i].deq;
            let _ <- pmu_units[i].reconfigure_me(tpl_1(t), tpl_2(t));
        endrule
    end

    // Wire units into the VC interconnect
    for (Integer p = 0; p < n_ports; p = p + 1) begin
        for (Integer i = 0; i < n_io; i = i + 1) begin
            mkConnection(io_units[i].sends[p], interconnect.recv[io_y(i)][io_x(i)][p]);
            mkConnection(io_units[i].recvs[p], interconnect.get[io_y(i)][io_x(i)][p]);
        end
        for (Integer i = 0; i < n_cu; i = i + 1) begin
            mkConnection(compute_units[i].sends[p], interconnect.recv[cu_y(i)][cu_x(i)][p]);
            mkConnection(compute_units[i].recvs[p], interconnect.get[cu_y(i)][cu_x(i)][p]);
        end
        for (Integer i = 0; i < n_mu; i = i + 1) begin
            mkConnection(meta_units[i].sends[p], interconnect.recv[mu_y(i)][mu_x(i)][p]);
            mkConnection(interconnect.get[mu_y(i)][mu_x(i)][p], meta_units[i].recvs[p]);
        end
        for (Integer i = 0; i < n_mmu; i = i + 1) begin
            mkConnection(matmul_units[i].sends[p], interconnect.recv[mmu_y(i)][mmu_x(i)][p]);
            mkConnection(interconnect.get[mmu_y(i)][mmu_x(i)][p], matmul_units[i].recvs[p]);
        end
        for (Integer i = 0; i < n_pmu; i = i + 1) begin
            mkConnection(pmu_units[i].sends[p], interconnect.recv[pmu_gy(i)][pmu_gx(i)][p]);
            mkConnection(pmu_units[i].recvs[p], interconnect.get[pmu_gy(i)][pmu_gx(i)][p]);
        end
    end

    // Preemption table at (0,0)
    for (Integer p = 0; p < n_ports; p = p + 1) begin
        mkConnection(preemption_table.from_preempt[p], interconnect.recv[0][0][p]);
        mkConnection(preemption_table.into_preempt[p], interconnect.get[0][0][p]);
    end

    // Wire PMU neighbor ports into the neighbor interconnect
    for (Integer grid_y = 0; grid_y < valueOf(NUM_PMUS_Y); grid_y = grid_y + 1) begin
        for (Integer grid_x = 0; grid_x < valueOf(NUM_PMUS_X); grid_x = grid_x + 1) begin
            Integer idx = grid_y * valueOf(NUM_PMUS_X) + grid_x;
            mkConnection(pmu_units[idx].neighbor_out, neighbor_interconnect.recv[grid_y][grid_x]);
            mkConnection(pmu_units[idx].neighbor_in,  neighbor_interconnect.get[grid_y][grid_x]);
        end
    end

    // Wire BFS channels between adjacent PMU units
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

    // PMU NoC: shared bus with per-destination delivery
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
        UInt#(8) idx = extend(msg.hdr.target_y) * fromInteger(valueOf(NUM_PMUS_X)) + extend(msg.hdr.target_x);
        if (noc_dst[idx].notFull) begin
            noc_bus.deq;
            noc_dst[idx].enq(noc_bus.first);
        end
    endrule

    // Merge scheduler->preemption Tag_StartReading traffic
    Vector#(NUM_PORTS, Commit_Nto1_IFC#(5, SchedulerToPreemption)) stp_sr_arbs <- replicateM(mkSchedulerToPreemptionArbiter);
    for (Integer p = 0; p < n_ports; p = p + 1) begin
        Vector#(5, FIFOF#(SchedulerToPreemption)) sr_bridges <- replicateM(mkPipelineFIFOF);
        rule drain_sr_io;   sr_bridges[0].enq(scheduler_io.startreading_to_preemption_table_fifos[p].first);      scheduler_io.startreading_to_preemption_table_fifos[p].deq;      endrule
        rule drain_sr_cu;   sr_bridges[1].enq(scheduler_compute.startreading_to_preemption_table_fifos[p].first); scheduler_compute.startreading_to_preemption_table_fifos[p].deq; endrule
        rule drain_sr_mu;   sr_bridges[2].enq(scheduler_meta.startreading_to_preemption_table_fifos[p].first);    scheduler_meta.startreading_to_preemption_table_fifos[p].deq;    endrule
        rule drain_sr_mmu;  sr_bridges[3].enq(scheduler_matmul.startreading_to_preemption_table_fifos[p].first);  scheduler_matmul.startreading_to_preemption_table_fifos[p].deq;  endrule
        rule drain_sr_pmu;  sr_bridges[4].enq(scheduler_pmu.startreading_to_preemption_table_fifos[p].first);     scheduler_pmu.startreading_to_preemption_table_fifos[p].deq;     endrule
        for (Integer s = 0; s < 5; s = s + 1)
            mkConnection(sr_bridges[s], stp_sr_arbs[p].inputs[s]);
    end

    for (Integer p = 0; p < n_ports; p = p + 1) begin
        rule forward_req if (stp_sr_arbs[p].out.notEmpty);
            let req = stp_sr_arbs[p].out.first();
            preemption_table.preempt_request[p].datain(req);
        endrule

        rule forward_deq if (preemption_table.preempt_request[p].accept());
            stp_sr_arbs[p].out.deq();
        endrule
    end

    // Merge scheduler->preemption Tag_Request/Tag_Terminate traffic (with dest)
    Vector#(NUM_PORTS, Commit_Nto1_IFC#(5, SchedulerToPreemptionWithDest)) stp_fwd_arbs <- replicateM(mkSchedulerToPreemptionWithDestArbiter);
    for (Integer p = 0; p < n_ports; p = p + 1) begin
        Vector#(5, FIFOF#(SchedulerToPreemptionWithDest)) fwd_bridges <- replicateM(mkPipelineFIFOF);
        rule drain_fwd_io;   fwd_bridges[0].enq(scheduler_io.requests_to_preemption_table_fifos[p].first);      scheduler_io.requests_to_preemption_table_fifos[p].deq;      endrule
        rule drain_fwd_cu;   fwd_bridges[1].enq(scheduler_compute.requests_to_preemption_table_fifos[p].first); scheduler_compute.requests_to_preemption_table_fifos[p].deq; endrule
        rule drain_fwd_mu;   fwd_bridges[2].enq(scheduler_meta.requests_to_preemption_table_fifos[p].first);    scheduler_meta.requests_to_preemption_table_fifos[p].deq;    endrule
        rule drain_fwd_mmu;  fwd_bridges[3].enq(scheduler_matmul.requests_to_preemption_table_fifos[p].first);  scheduler_matmul.requests_to_preemption_table_fifos[p].deq;  endrule
        rule drain_fwd_pmu;  fwd_bridges[4].enq(scheduler_pmu.requests_to_preemption_table_fifos[p].first);     scheduler_pmu.requests_to_preemption_table_fifos[p].deq;     endrule
        for (Integer s = 0; s < 5; s = s + 1)
            mkConnection(fwd_bridges[s], stp_fwd_arbs[p].inputs[s]);
        mkConnection(preemption_table.preempt_request_fwd[p], toGet(stp_fwd_arbs[p].out));
    end

    // Unblock token arbiter
    Commit_Nto1_IFC#(TMul#(NUM_RESOURCES, NUM_PORTS), StreamID) unblk_arb <- mkUnblockArbiter;
    UInt#(16) np = fromInteger(n_ports);
    for (UInt#(16) i = 0; i < fromInteger(n_io); i = i + 1) begin
        for (UInt#(16) p = 0; p < np; p = p + 1) begin
            UInt#(16) idx = fromInteger(base_io) * np + i * np + p;
            mkConnection(io_units[i].unblock_token_out_fifo[p], unblk_arb.inputs[idx]);
        end
    end
    for (UInt#(16) i = 0; i < fromInteger(n_cu); i = i + 1) begin
        for (UInt#(16) p = 0; p < np; p = p + 1) begin
            UInt#(16) idx = fromInteger(base_cu) * np + i * np + p;
            mkConnection(compute_units[i].unblock_token_out_fifo[p], unblk_arb.inputs[idx]);
        end
    end
    for (UInt#(16) i = 0; i < fromInteger(n_mu); i = i + 1) begin
        for (UInt#(16) p = 0; p < np; p = p + 1) begin
            UInt#(16) idx = fromInteger(base_mu) * np + i * np + p;
            mkConnection(meta_units[i].unblock_token_out_fifo[p], unblk_arb.inputs[idx]);
        end
    end
    for (UInt#(16) i = 0; i < fromInteger(n_mmu); i = i + 1) begin
        for (UInt#(16) p = 0; p < np; p = p + 1) begin
            UInt#(16) idx = fromInteger(base_mmu) * np + i * np + p;
            mkConnection(matmul_units[i].unblock_token_out_fifo[p], unblk_arb.inputs[idx]);
        end
    end
    for (UInt#(16) i = 0; i < fromInteger(n_pmu); i = i + 1) begin
        for (UInt#(16) p = 0; p < np; p = p + 1) begin
            UInt#(16) idx = fromInteger(base_pmu) * np + i * np + p;
            mkConnection(pmu_units[i].unblock_token_out_fifo[p], unblk_arb.inputs[idx]);
        end
    end

    rule convert_unblock_streamid if (unblk_arb.out.notEmpty &&& unblock_all.notFull);
        let sid = unblk_arb.out.first;
        unblk_arb.out.deq;
        unblock_all.enq(GlobalPortID { sid: sid, pid: 0 });
    endrule

    // Collect handshake requests from all units/ports
    FIFO_Nto1_IFC#(TMul#(NUM_RESOURCES, NUM_PORTS), Tuple2#(Location, RequestChannel)) req_arb <- mkRequestArbiter;
    for (UInt#(32) i = 0; i < fromInteger(n_io); i = i + 1) begin
        for (UInt#(32) p = 0; p < fromInteger(n_ports); p = p + 1) begin
            rule collect_req_io;
                let rc <- io_units[i].public_output_handshakes[p].get_next_request_to_scheduler();
                req_arb.inputs_fifo[fromInteger(n_ports) * (fromInteger(base_io) + i) + p].enq(tuple2(request_loc_of(rc), rc));
            endrule
        end
    end
    for (UInt#(32) i = 0; i < fromInteger(n_cu); i = i + 1) begin
        for (UInt#(32) p = 0; p < fromInteger(n_ports); p = p + 1) begin
            rule collect_req_compute;
                let rc <- compute_units[i].public_output_handshakes[p].get_next_request_to_scheduler();
                req_arb.inputs_fifo[fromInteger(n_ports) * (fromInteger(base_cu) + i) + p].enq(tuple2(request_loc_of(rc), rc));
            endrule
        end
    end
    for (UInt#(32) i = 0; i < fromInteger(n_mu); i = i + 1) begin
        for (UInt#(32) p = 0; p < fromInteger(n_ports); p = p + 1) begin
            rule collect_req_meta;
                let rc <- meta_units[i].public_output_handshakes[p].get_next_request_to_scheduler();
                req_arb.inputs_fifo[fromInteger(n_ports) * (fromInteger(base_mu) + i) + p].enq(tuple2(request_loc_of(rc), rc));
            endrule
        end
    end
    for (UInt#(32) i = 0; i < fromInteger(n_mmu); i = i + 1) begin
        for (UInt#(32) p = 0; p < fromInteger(n_ports); p = p + 1) begin
            rule collect_req_matmul;
                let rc <- matmul_units[i].public_output_handshakes[p].get_next_request_to_scheduler();
                req_arb.inputs_fifo[fromInteger(n_ports) * (fromInteger(base_mmu) + i) + p].enq(tuple2(request_loc_of(rc), rc));
            endrule
        end
    end
    for (UInt#(32) i = 0; i < fromInteger(n_pmu); i = i + 1) begin
        for (UInt#(32) p = 0; p < fromInteger(n_ports); p = p + 1) begin
            rule collect_req_pmu;
                let rc <- pmu_units[i].public_output_handshakes[p].get_next_request_to_scheduler();
                req_arb.inputs_fifo[fromInteger(n_ports) * (fromInteger(base_pmu) + i) + p].enq(tuple2(request_loc_of(rc), rc));
            endrule
        end
    end
    rule fwd_requests;
        requests_all.enq(req_arb.out.first);
        req_arb.out.deq;
    endrule

    // Invalidation arbiter
    Commit_Nto1_IFC#(5, GlobalPortID) inv_arb <- mkInvalidationArbiter;
    Vector#(5, FIFOF#(GlobalPortID)) inv_bridges <- replicateM(mkPipelineFIFOF);
    rule drain_inv_io;   inv_bridges[0].enq(scheduler_io.invalidate_target_fifo.first);      scheduler_io.invalidate_target_fifo.deq;      endrule
    rule drain_inv_cu;   inv_bridges[1].enq(scheduler_compute.invalidate_target_fifo.first); scheduler_compute.invalidate_target_fifo.deq; endrule
    rule drain_inv_mu;   inv_bridges[2].enq(scheduler_meta.invalidate_target_fifo.first);    scheduler_meta.invalidate_target_fifo.deq;    endrule
    rule drain_inv_mmu;  inv_bridges[3].enq(scheduler_matmul.invalidate_target_fifo.first);  scheduler_matmul.invalidate_target_fifo.deq;  endrule
    rule drain_inv_pmu;  inv_bridges[4].enq(scheduler_pmu.invalidate_target_fifo.first);     scheduler_pmu.invalidate_target_fifo.deq;     endrule
    for (Integer s = 0; s < 5; s = s + 1)
        mkConnection(inv_bridges[s], inv_arb.inputs[s]);

    // Response collection (N-to-1)
    FIFO_Nto1_IFC#(TMul#(NUM_RESOURCES, NUM_PORTS), ResponseChannel) resp_arb <- mkResponseArbiter;
    for (UInt#(32) i = 0; i < fromInteger(n_io); i = i + 1) begin
        for (UInt#(32) p = 0; p < fromInteger(n_ports); p = p + 1) begin
            rule collect_resp_io if (io_units[i].get_port_responses[p].has_port_response());
                let r <- io_units[i].get_port_responses[p].get_port_response();
                resp_arb.inputs_fifo[fromInteger(n_ports) * (fromInteger(base_io) + i) + p].enq(r);
            endrule
        end
    end
    for (UInt#(32) i = 0; i < fromInteger(n_cu); i = i + 1) begin
        for (UInt#(32) p = 0; p < fromInteger(n_ports); p = p + 1) begin
            rule collect_resp_compute if (compute_units[i].get_port_responses[p].has_port_response());
                let r <- compute_units[i].get_port_responses[p].get_port_response();
                resp_arb.inputs_fifo[fromInteger(n_ports) * (fromInteger(base_cu) + i) + p].enq(r);
            endrule
        end
    end
    for (UInt#(32) i = 0; i < fromInteger(n_mu); i = i + 1) begin
        for (UInt#(32) p = 0; p < fromInteger(n_ports); p = p + 1) begin
            rule collect_resp_meta if (meta_units[i].get_port_responses[p].has_port_response());
                let r <- meta_units[i].get_port_responses[p].get_port_response();
                resp_arb.inputs_fifo[fromInteger(n_ports) * (fromInteger(base_mu) + i) + p].enq(r);
            endrule
        end
    end
    for (UInt#(32) i = 0; i < fromInteger(n_mmu); i = i + 1) begin
        for (UInt#(32) p = 0; p < fromInteger(n_ports); p = p + 1) begin
            rule collect_resp_matmul if (matmul_units[i].get_port_responses[p].has_port_response());
                let r <- matmul_units[i].get_port_responses[p].get_port_response();
                resp_arb.inputs_fifo[fromInteger(n_ports) * (fromInteger(base_mmu) + i) + p].enq(r);
            endrule
        end
    end
    for (UInt#(32) i = 0; i < fromInteger(n_pmu); i = i + 1) begin
        for (UInt#(32) p = 0; p < fromInteger(n_ports); p = p + 1) begin
            rule collect_resp_pmu if (pmu_units[i].get_port_responses[p].has_port_response());
                let r <- pmu_units[i].get_port_responses[p].get_port_response();
                resp_arb.inputs_fifo[fromInteger(n_ports) * (fromInteger(base_pmu) + i) + p].enq(r);
            endrule
        end
    end

    // Broadcast 1-to-N for responses and invalidations
    Broadcast_1toN_IFC#(TMul#(NUM_RESOURCES, NUM_PORTS), ResponseChannel) resp_bcast <- mkResponseBroadcast;
    Broadcast_1toN_IFC#(TMul#(NUM_RESOURCES, NUM_PORTS), GlobalPortID) inv_bcast <- mkInvalidationBroadcast;

    rule broadcast_one_port_response;
        resp_bcast.in.enq(resp_arb.out.first);
        resp_arb.out.deq;
    endrule

    rule broadcast_invalidate;
        inv_bcast.in.enq(inv_arb.out.first);
        inv_arb.out.deq;
    endrule

    // Delivery: one rule per unit/port, inv priority over resp
    for (UInt#(32) i = 0; i < fromInteger(n_io); i = i + 1) begin
        for (UInt#(32) p = 0; p < fromInteger(n_ports); p = p + 1) begin
            rule deliver_io;
                UInt#(32) idx = fromInteger(n_ports) * (fromInteger(base_io) + i) + p;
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
    for (UInt#(32) i = 0; i < fromInteger(n_cu); i = i + 1) begin
        for (UInt#(32) p = 0; p < fromInteger(n_ports); p = p + 1) begin
            rule deliver_compute;
                UInt#(32) idx = fromInteger(n_ports) * (fromInteger(base_cu) + i) + p;
                PortID port_id = unpack(truncate(pack(p)));
                if (inv_bcast.outputs[idx].dataout matches tagged Valid .id) begin
                    compute_units[i].public_output_handshakes[p].put_response(tagged Tag_Reject GlobalPortID { sid: id.sid, pid: port_id });
                    inv_bcast.outputs[idx].ack;
                end else if (resp_bcast.outputs[idx].dataout matches tagged Valid .resp) begin
                    compute_units[i].public_output_handshakes[p].put_response(resp);
                    resp_bcast.outputs[idx].ack;
                end
            endrule
        end
    end
    for (UInt#(32) i = 0; i < fromInteger(n_mu); i = i + 1) begin
        for (UInt#(32) p = 0; p < fromInteger(n_ports); p = p + 1) begin
            rule deliver_meta;
                UInt#(32) idx = fromInteger(n_ports) * (fromInteger(base_mu) + i) + p;
                PortID port_id = unpack(truncate(pack(p)));
                if (inv_bcast.outputs[idx].dataout matches tagged Valid .id) begin
                    meta_units[i].public_output_handshakes[p].put_response(tagged Tag_Reject GlobalPortID { sid: id.sid, pid: port_id });
                    inv_bcast.outputs[idx].ack;
                end else if (resp_bcast.outputs[idx].dataout matches tagged Valid .resp) begin
                    meta_units[i].public_output_handshakes[p].put_response(resp);
                    resp_bcast.outputs[idx].ack;
                end
            endrule
        end
    end
    for (UInt#(32) i = 0; i < fromInteger(n_mmu); i = i + 1) begin
        for (UInt#(32) p = 0; p < fromInteger(n_ports); p = p + 1) begin
            rule deliver_matmul;
                UInt#(32) idx = fromInteger(n_ports) * (fromInteger(base_mmu) + i) + p;
                PortID port_id = unpack(truncate(pack(p)));
                if (inv_bcast.outputs[idx].dataout matches tagged Valid .id) begin
                    matmul_units[i].public_output_handshakes[p].put_response(tagged Tag_Reject GlobalPortID { sid: id.sid, pid: port_id });
                    inv_bcast.outputs[idx].ack;
                end else if (resp_bcast.outputs[idx].dataout matches tagged Valid .resp) begin
                    matmul_units[i].public_output_handshakes[p].put_response(resp);
                    resp_bcast.outputs[idx].ack;
                end
            endrule
        end
    end
    for (UInt#(32) i = 0; i < fromInteger(n_pmu); i = i + 1) begin
        for (UInt#(32) p = 0; p < fromInteger(n_ports); p = p + 1) begin
            rule deliver_pmu;
                UInt#(32) idx = fromInteger(n_ports) * (fromInteger(base_pmu) + i) + p;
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
        for (Integer i = 0; i < n_io; i = i + 1)
            scheduler_io.activity_in_registers[i] <= io_units[i].get_activity();
        for (Integer i = 0; i < n_cu; i = i + 1)
            scheduler_compute.activity_in_registers[i] <= compute_units[i].get_activity();
        for (Integer i = 0; i < n_mu; i = i + 1)
            scheduler_meta.activity_in_registers[i] <= meta_units[i].get_activity();
        for (Integer i = 0; i < n_mmu; i = i + 1)
            scheduler_matmul.activity_in_registers[i] <= matmul_units[i].get_activity();
        for (Integer i = 0; i < n_pmu; i = i + 1)
            scheduler_pmu.activity_in_registers[i] <= pmu_units[i].get_activity();
    endrule

    interface decoder = instruction_decoder;
    interface sched_io = scheduler_io;
    interface sched_compute = scheduler_compute;
    interface sched_meta = scheduler_meta;
    interface sched_matmul = scheduler_matmul;
    interface sched_pmu = scheduler_pmu;
    method Bool is_initialized = preemption_table.is_initialized;

    method Action print_all_pmu_stats();
        for (Integer i = 0; i < n_pmu; i = i + 1)
            pmu_units[i].print_pmu_stats();
    endmethod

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

        action
            sys.print_all_pmu_stats();
        endaction

        $display("Test complete");

        test_success();
    endseq);

endmodule
