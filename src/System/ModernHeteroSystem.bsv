import Interconnect::*;
import VCInterconnect::*;
import NeighborInterconnect::*;
import Scheduler::*;
import Types::*;
import InterconnectTypes::*;
import Vector::*;
import BuildVector::*;
import FIFOF::*;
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
import ModernHeteroSystemImports::*;
import SynthInterconnect::*;
import SynthInvalidationArbiter::*;
import PMU::*;
import TestBase::*;
import PMUTypes::*;
import SchedulerReadyFIFOs::*;
import AllocationTracker::*;
import SynthSchedulerSubs_IO::*;
import SynthSchedulerSubs_GRID::*;
import SynthSchedulerSubs_PMU::*;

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

Integer n = valueOf(GRID_N);
Integer n_io  = valueOf(NUM_IO);
Integer n_cu  = valueOf(NUM_CU);
Integer n_mu  = valueOf(NUM_MU);
Integer n_mmu = valueOf(NUM_MMU);
Integer n_pmu = valueOf(NUM_PMU);
Integer n_ports = valueOf(NUM_PORTS);
Integer n_resources = valueOf(NUM_RESOURCES);

function XLoc io_x(UInt#(TLog#(NUM_IO)) i);
    if (i < fromInteger(n)) return extend(i) + extend(i) + 1;
    else if (i < fromInteger(n) + fromInteger(n)) return 0;
    else begin XLoc d = extend(i) - fromInteger(n) - fromInteger(n); return d + d + 1; end
endfunction
function YLoc io_y(UInt#(TLog#(NUM_IO)) i);
    if (i < fromInteger(n)) return 0;
    else if (i < fromInteger(n) + fromInteger(n)) begin YLoc d = extend(i) - fromInteger(n); return d + d + 1; end
    else return fromInteger(n) + fromInteger(n) + 1;
endfunction

function XLoc to_xloc(XLoc t) = t;
function YLoc to_yloc(YLoc t) = t;


function XLoc mmu_x(UInt#(TLog#(NUM_MMU)) i); XLoc r = extend(i) % fromInteger(n); return r + r + 1; endfunction
function YLoc mmu_y(UInt#(TLog#(NUM_MMU)) i); YLoc q = extend(i) / fromInteger(n); return q + q + 1; endfunction

function XLoc pmu_gx(UInt#(TLog#(NUM_PMU)) i); XLoc r = extend(i) % fromInteger(n); return r + r + 2; endfunction
function YLoc pmu_gy(UInt#(TLog#(NUM_PMU)) i); YLoc q = extend(i) / fromInteger(n); return q + q + 1; endfunction

function XLoc mu_x(UInt#(TLog#(NUM_MU)) i); XLoc r = extend(i) % fromInteger(n); return r + r + 1; endfunction
function YLoc mu_y(UInt#(TLog#(NUM_MU)) i); YLoc q = extend(i) / fromInteger(n); return q + q + 2; endfunction

function XLoc cu_x(UInt#(TLog#(NUM_CU)) i); XLoc r = extend(i) % fromInteger(n); return r + r + 2; endfunction
function YLoc cu_y(UInt#(TLog#(NUM_CU)) i); YLoc q = extend(i) / fromInteger(n); return q + q + 2; endfunction

// id → coords
function Tuple2#(XLoc, YLoc) io_id_to_coords(UInt#(TLog#(NUM_IO)) i)  = tuple2(to_xloc(io_x(i)),   to_yloc(io_y(i)));
function Tuple2#(XLoc, YLoc) cu_id_to_coords(UInt#(TLog#(NUM_CU)) i)  = tuple2(to_xloc(cu_x(i)),   to_yloc(cu_y(i)));
function Tuple2#(XLoc, YLoc) mu_id_to_coords(UInt#(TLog#(NUM_MU)) i)  = tuple2(to_xloc(mu_x(i)),   to_yloc(mu_y(i)));
function Tuple2#(XLoc, YLoc) mmu_id_to_coords(UInt#(TLog#(NUM_MMU)) i) = tuple2(to_xloc(mmu_x(i)),  to_yloc(mmu_y(i)));
function Tuple2#(XLoc, YLoc) pmu_id_to_coords(UInt#(TLog#(NUM_PMU)) i) = tuple2(to_xloc(pmu_gx(i)), to_yloc(pmu_gy(i)));

function FIFOF#(Bool) get_done_io(ReconfigurableIO_3META x) = x.done;
function FIFOF#(Bool) get_done_cu(ReconfigurableCOMPUTE_DIRECT x) = x.done;
function FIFOF#(Bool) get_done_mu(ReconfigurableMETA_CHAIN_3 x) = x.done;
function FIFOF#(Bool) get_done_mmu(ReconfigurableMATMUL_0PRE_0POST x) = x.done;
function FIFOF#(Bool) get_done_pmu(ReconfigurablePMU_3META_COMPUTE x) = x.done;

// coords → id (inverses of the _x/_y functions; arguments are raw grid coordinates)
function UInt#(TLog#(NUM_IO)) io_coords_to_id(Location l);
    let x = l.x;
    let y = l.y;
    if (y == 0)      return truncate((x - 1) / 2);
    else if (x == 0) return truncate(fromInteger(n) + (y - 1) / 2);
    else             return truncate(2*fromInteger(n) + (x - 1) / 2);
endfunction
function UInt#(TLog#(NUM_CU)) cu_coords_to_id(Location l); let x = l.x; let y = l.y; return truncate(((y - 2) / 2) * fromInteger(n) + (x - 2) / 2); endfunction
function UInt#(TLog#(NUM_MU)) mu_coords_to_id(Location l); let x = l.x; let y = l.y; return truncate(((y - 2) / 2) * fromInteger(n) + (x - 1) / 2); endfunction
function UInt#(TLog#(NUM_MMU)) mmu_coords_to_id(Location l); let x = l.x; let y = l.y; return truncate(((y - 1) / 2) * fromInteger(n) + (x - 1) / 2); endfunction
function UInt#(TLog#(NUM_PMU)) pmu_coords_to_id(Location l); let x = l.x; let y = l.y; return truncate(((y - 1) / 2) * fromInteger(n) + (x - 2) / 2); endfunction

(* synthesize *)
module mkIOScheduler(Scheduler#(NUM_IO, MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config));
    let sc <- mkSchedulerCore(
        io_id_to_coords, io_coords_to_id, ComputeType_IO
    );
    return sc;
endmodule

(* synthesize *)
module mkCUScheduler(Scheduler#(NUM_CU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMPUTE_DIRECT_Config));

    let sc <- mkSchedulerCore(
        cu_id_to_coords, cu_coords_to_id, ComputeType_CU
    );
    return sc;
endmodule

(* synthesize *)
module mkMUScheduler(Scheduler#(NUM_MU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMETA_CHAIN_3_Config));
    let sc <- mkSchedulerCore(
        mu_id_to_coords, mu_coords_to_id, ComputeType_MU
    );
    return sc;
endmodule

(* synthesize *)
module mkMMUScheduler(Scheduler#(NUM_MMU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMATMUL_0PRE_0POST_Config));
    let sc <- mkSchedulerCore(
        mmu_id_to_coords, mmu_coords_to_id, ComputeType_MMU
    );
    return sc;
endmodule

(* synthesize *)
module mkPMUScheduler(Scheduler#(NUM_PMU, MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config));
    let sc <- mkSchedulerCore(
        pmu_id_to_coords, pmu_coords_to_id, ComputeType_PMU
    );
    return sc;
endmodule

(* synthesize *)
module mkModernHeteroSystem (ModernHeteroSystem);
    VCInterconnectIfc#(HETERO_IC_WIDTH, HETERO_IC_HEIGHT, NUM_PORTS) vc_interconnect <- mkVCInterconnect_ModernHeteroSystem;
    NeighborInterconnectIfc#(NUM_PMUS_X, NUM_PMUS_Y) neighbor_interconnect <- mkNeighborInterconnect_PMUGrid;
    InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS) instruction_decoder <- mkInstructionDecoder;


    // IO units
    Vector#(NUM_IO, ReconfigurableIO_3META) io_units = newVector;
    for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1) begin
        io_units[i] <- mkReconfigurableIO_3META(Location { x: to_xloc(io_x(fromInteger(i))), y: to_yloc(io_y(fromInteger(i))) });
    end

    // CU (Compute) units
    Vector#(NUM_CU, ReconfigurableCOMPUTE_DIRECT) compute_units = newVector;
    for (Integer i = 0; i < valueOf(NUM_CU); i = i + 1) begin
        compute_units[i] <- mkReconfigurableCOMPUTE_DIRECT(Location { x: to_xloc(cu_x(fromInteger(i))), y: to_yloc(cu_y(fromInteger(i))) });
    end

    // MU (Meta) units
    Vector#(NUM_MU, ReconfigurableMETA_CHAIN_3) meta_units = newVector;
    for (Integer i = 0; i < valueOf(NUM_MU); i = i + 1) begin
        meta_units[i] <- mkReconfigurableMETA_CHAIN_3(Location { x: to_xloc(mu_x(fromInteger(i))), y: to_yloc(mu_y(fromInteger(i))) });
    end

    // MMU (Matmul) units
    Vector#(NUM_MMU, ReconfigurableMATMUL_0PRE_0POST) matmul_units = newVector;
    for (Integer i = 0; i < valueOf(NUM_MMU); i = i + 1) begin
        matmul_units[i] <- mkReconfigurableMATMUL_0PRE_0POST(Location { x: to_xloc(mmu_x(fromInteger(i))), y: to_yloc(mmu_y(fromInteger(i))) });
    end

    // PMU units
    Vector#(NUM_PMU, ReconfigurablePMU_3META_COMPUTE) pmu_units = newVector;
    for (Integer i = 0; i < valueOf(NUM_PMU); i = i + 1) begin
        Integer npx = valueOf(NUM_PMUS_X);
        Integer nx_i = i % npx;
        Integer ny_i = i / npx;
        Bool has_n = ny_i < valueOf(NUM_PMUS_Y) - 1;
        Bool has_s = ny_i > 0;
        Bool has_w = nx_i > 0;
        Bool has_e = nx_i < valueOf(NUM_PMUS_X) - 1;
        Vector#(NUM_DIRS, Bool) nflags = newVector;
        nflags[0] = has_n; nflags[1] = has_s; nflags[2] = has_w; nflags[3] = has_e;
        pmu_units[i] <- mkReconfigurablePMU_3META_COMPUTE(
            Location { x: to_xloc(pmu_gx(fromInteger(i))), y: to_yloc(pmu_gy(fromInteger(i))) },
            Location { x: fromInteger(nx_i), y: fromInteger(ny_i) },
            pack(nflags)
        );
    end

    // Scheduler request FIFOs (from output handshakes, demuxed by compute type)
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_all <- mkPipelineFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_io <- mkPipelineFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_cu <- mkPipelineFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_mu <- mkPipelineFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_mmu <- mkPipelineFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_pmu <- mkPipelineFIFOF;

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

    // Schedulers (using mkSchedulerCore with pre-built synth sub-modules)
    let scheduler_io <- mkIOScheduler;
    let scheduler_compute <- mkCUScheduler;
    let scheduler_meta <- mkMUScheduler;
    let scheduler_matmul <- mkMMUScheduler;
    let scheduler_pmu <- mkPMUScheduler;

    // Fabric-out FIFOs: scheduler request messages to inject at (0,0)
    FIFOF#(DataWithTarget) fabric_out_io <- mkPipelineFIFOF;
    FIFOF#(DataWithTarget) fabric_out_cu <- mkPipelineFIFOF;
    FIFOF#(DataWithTarget) fabric_out_mu <- mkPipelineFIFOF;
    FIFOF#(DataWithTarget) fabric_out_mmu <- mkPipelineFIFOF;
    FIFOF#(DataWithTarget) fabric_out_pmu <- mkPipelineFIFOF;

    rule put_scheduler_io_to_fabric;
        let dwt <- scheduler_io.to_fabric();
        fabric_out_io.enq(dwt);
    endrule 
    rule put_scheduler_compute_to_fabric;
        let dwt <- scheduler_compute.to_fabric();
        fabric_out_cu.enq(dwt);
    endrule 
    rule put_scheduler_meta_to_fabric;
        let dwt <- scheduler_meta.to_fabric();
        fabric_out_mu.enq(dwt);
    endrule 
    rule put_scheduler_matmul_to_fabric;
        let dwt <- scheduler_matmul.to_fabric();
        fabric_out_mmu.enq(dwt);
    endrule 
    rule put_scheduler_pmu_to_fabric;
        let dwt <- scheduler_pmu.to_fabric();
        fabric_out_pmu.enq(dwt);
    endrule 

    rule feed_requests_io;
        scheduler_io.put_request(requests_io.first);
        requests_io.deq;
    endrule
    rule feed_requests_cu;
        scheduler_compute.put_request(requests_cu.first);
        requests_cu.deq;
    endrule
    rule feed_requests_mu;
        scheduler_meta.put_request(requests_mu.first);
        requests_mu.deq;
    endrule
    rule feed_requests_mmu;
        scheduler_matmul.put_request(requests_mmu.first);
        requests_mmu.deq;
    endrule
    rule feed_requests_pmu;
        scheduler_pmu.put_request(requests_pmu.first);
        requests_pmu.deq;
    endrule

    for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1) begin
        rule put_done_io;
            let done <- toGet(io_units[i].done).get();
            scheduler_io.dones[i].put_done();
        endrule 
    end
    for (Integer i = 0; i < valueOf(NUM_CU); i = i + 1) begin
        rule put_done_compute;
            let done <- toGet(compute_units[i].done).get();
            scheduler_compute.dones[i].put_done();
        endrule 
    end
    for (Integer i = 0; i < valueOf(NUM_MU); i = i + 1) begin
        rule put_done_meta;
            let done <- toGet(meta_units[i].done).get();
            scheduler_meta.dones[i].put_done();
        endrule 
    end
    for (Integer i = 0; i < valueOf(NUM_MMU); i = i + 1) begin
        rule put_done_matmul;
            let done <- toGet(matmul_units[i].done).get();
            scheduler_matmul.dones[i].put_done();
        endrule 
    end
    for (Integer i = 0; i < valueOf(NUM_PMU); i = i + 1) begin
        rule put_done_pmu;
            let done <- toGet(pmu_units[i].done).get();
            scheduler_pmu.dones[i].put_done();
        endrule 
    end

    // Wire units into the VC interconnect
    for (Integer i = 0; i < fromInteger(valueOf(NUM_IO)); i = i + 1) begin
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            mkConnection(io_units[i].sends[p], vc_interconnect.recv[io_y(fromInteger(i))][io_x(fromInteger(i))][p]);
            mkConnection(io_units[i].recvs[p], vc_interconnect.get[io_y(fromInteger(i))][io_x(fromInteger(i))][p]);
        end
    end
    for (Integer i = 0; i < fromInteger(valueOf(NUM_CU)); i = i + 1) begin
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            mkConnection(compute_units[i].sends[p], vc_interconnect.recv[cu_y(fromInteger(i))][cu_x(fromInteger(i))][p]);
            mkConnection(compute_units[i].recvs[p], vc_interconnect.get[cu_y(fromInteger(i))][cu_x(fromInteger(i))][p]);
        end
    end
    for (Integer i = 0; i < fromInteger(valueOf(NUM_MU)); i = i + 1) begin
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            mkConnection(meta_units[i].sends[p], vc_interconnect.recv[mu_y(fromInteger(i))][mu_x(fromInteger(i))][p]);
            mkConnection(vc_interconnect.get[mu_y(fromInteger(i))][mu_x(fromInteger(i))][p], meta_units[i].recvs[p]);
        end
    end
    for (Integer i = 0; i < fromInteger(valueOf(NUM_MMU)); i = i + 1) begin
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            mkConnection(matmul_units[i].sends[p], vc_interconnect.recv[mmu_y(fromInteger(i))][mmu_x(fromInteger(i))][p]);
            mkConnection(vc_interconnect.get[mmu_y(fromInteger(i))][mmu_x(fromInteger(i))][p], matmul_units[i].recvs[p]);
        end
    end
    for (Integer i = 0; i < fromInteger(valueOf(NUM_PMU)); i = i + 1) begin
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            mkConnection(pmu_units[i].sends[p], vc_interconnect.recv[pmu_gy(fromInteger(i))][pmu_gx(fromInteger(i))][p]);
            mkConnection(pmu_units[i].recvs[p], vc_interconnect.get[pmu_gy(fromInteger(i))][pmu_gx(fromInteger(i))][p]);
        end
    end

    // Wire PMU neighbor ports into the neighbor interconnect
    for (Integer grid_y = 0; grid_y < fromInteger(valueOf(NUM_PMUS_Y)); grid_y = grid_y + 1) begin
        for (Integer grid_x = 0; grid_x < fromInteger(valueOf(NUM_PMUS_X)); grid_x = grid_x + 1) begin
            Integer idx = grid_y * valueOf(NUM_PMUS_X) + grid_x;
            mkConnection(pmu_units[idx].neighbor_out, neighbor_interconnect.recv[grid_y][grid_x]);
            mkConnection(pmu_units[idx].neighbor_in,  neighbor_interconnect.get[grid_y][grid_x]);
        end
    end

    // Wire BFS channels between adjacent PMU units
    for (Integer gy = 0; gy < fromInteger(valueOf(NUM_PMUS_Y)); gy = gy + 1) begin
        for (Integer gx = 0; gx < fromInteger(valueOf(NUM_PMUS_X)); gx = gx + 1) begin
            Integer idx = gy * valueOf(NUM_PMUS_X) + gx;
            if (gx + 1 < fromInteger(valueOf(NUM_PMUS_X))) begin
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
            if (gy + 1 < fromInteger(valueOf(NUM_PMUS_Y))) begin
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

    for (Integer i = 0; i < fromInteger(valueOf(NUM_PMU)); i = i + 1) begin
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

    // Fabric injection at (0,0): arbitrate all scheduler fabric_out FIFOs
    FIFO_Nto1_IFC#(5, DataWithTarget) fabric_inject_arb <- mkFIFO_Nto1;
    mkConnection(toGet(fabric_out_io),  toPut(fabric_inject_arb.inputs_fifo[0]));
    mkConnection(toGet(fabric_out_cu),  toPut(fabric_inject_arb.inputs_fifo[1]));
    mkConnection(toGet(fabric_out_mu),  toPut(fabric_inject_arb.inputs_fifo[2]));
    mkConnection(toGet(fabric_out_mmu), toPut(fabric_inject_arb.inputs_fifo[3]));
    mkConnection(toGet(fabric_out_pmu), toPut(fabric_inject_arb.inputs_fifo[4]));

    rule inject_to_fabric if (fabric_inject_arb.out.notEmpty);
        let dwt = fabric_inject_arb.out.first;
        ChannelMessage cm = unpack(dwt.data);
        PortID pid = cm.id.pid;
        vc_interconnect.recv[0][0][pid].datain(dwt);
    endrule

    rule inject_to_fabric_ack if (fabric_inject_arb.out.notEmpty);
        let dwt = fabric_inject_arb.out.first;
        ChannelMessage cm = unpack(dwt.data);
        PortID pid = cm.id.pid;
        if (vc_interconnect.recv[0][0][pid].accept())
            fabric_inject_arb.out.deq;
    endrule

    Integer base_io  = 0;
    Integer base_cu  = n_io;
    Integer base_mu  = n_io + n_cu;
    Integer base_mmu = n_io + n_cu + n_mu;
    Integer base_pmu = n_io + n_cu + n_mu + n_mmu;

    // Collect handshake requests from all units/ports into requests_all
    FIFO_Nto1_IFC#(TMul#(NUM_RESOURCES, NUM_PORTS), Tuple2#(Location, RequestChannel)) req_arb <- mkFIFO_Nto1;
    for (Integer i = 0; i < fromInteger(valueOf(NUM_IO)); i = i + 1)
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            Integer idx = (base_io + i) * n_ports + p;
            rule collect_req_io;
                let rc <- io_units[i].public_output_handshakes[p].get_next_request_to_scheduler();
                req_arb.inputs_fifo[idx].enq(tuple2(request_loc_of(rc), rc));
            endrule
        end
    for (Integer i = 0; i < fromInteger(valueOf(NUM_CU)); i = i + 1)
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            Integer idx = (base_cu + i) * n_ports + p;
            rule collect_req_compute;
                let rc <- compute_units[i].public_output_handshakes[p].get_next_request_to_scheduler();
                req_arb.inputs_fifo[idx].enq(tuple2(request_loc_of(rc), rc));
            endrule
        end
    for (Integer i = 0; i < fromInteger(valueOf(NUM_MU)); i = i + 1)
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            Integer idx = (base_mu + i) * n_ports + p;
            rule collect_req_meta;
                let rc <- meta_units[i].public_output_handshakes[p].get_next_request_to_scheduler();
                req_arb.inputs_fifo[idx].enq(tuple2(request_loc_of(rc), rc));
            endrule
        end
    for (Integer i = 0; i < fromInteger(valueOf(NUM_MMU)); i = i + 1)
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            Integer idx = (base_mmu + i) * n_ports + p;
            rule collect_req_matmul;
                let rc <- matmul_units[i].public_output_handshakes[p].get_next_request_to_scheduler();
                req_arb.inputs_fifo[idx].enq(tuple2(request_loc_of(rc), rc));
            endrule
        end
    for (Integer i = 0; i < fromInteger(valueOf(NUM_PMU)); i = i + 1)
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            Integer idx = (base_pmu + i) * n_ports + p;
            rule collect_req_pmu;
                let rc <- pmu_units[i].public_output_handshakes[p].get_next_request_to_scheduler();
                req_arb.inputs_fifo[idx].enq(tuple2(request_loc_of(rc), rc));
            endrule
        end
    rule fwd_requests;
        requests_all.enq(req_arb.out.first);
        req_arb.out.deq;
    endrule


    // Response collection (N-to-1)
    FIFO_Nto1_IFC#(TMul#(NUM_RESOURCES, NUM_PORTS), ResponseChannel) resp_arb <- mkFIFO_Nto1;
    for (Integer i = 0; i < fromInteger(valueOf(NUM_IO)); i = i + 1)
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            Integer idx = (base_io + i) * n_ports + p;
            rule collect_resp_io if (io_units[i].get_port_responses[p].has_port_response());
                let r <- io_units[i].get_port_responses[p].get_port_response();
                resp_arb.inputs_fifo[idx].enq(r);
            endrule
        end
    for (Integer i = 0; i < fromInteger(valueOf(NUM_CU)); i = i + 1)
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            Integer idx = (base_cu + i) * n_ports + p;
            rule collect_resp_compute if (compute_units[i].get_port_responses[p].has_port_response());
                let r <- compute_units[i].get_port_responses[p].get_port_response();
                resp_arb.inputs_fifo[idx].enq(r);
            endrule
        end
    for (Integer i = 0; i < fromInteger(valueOf(NUM_MU)); i = i + 1)
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            Integer idx = (base_mu + i) * n_ports + p;
            rule collect_resp_meta if (meta_units[i].get_port_responses[p].has_port_response());
                let r <- meta_units[i].get_port_responses[p].get_port_response();
                resp_arb.inputs_fifo[idx].enq(r);
            endrule
        end
    for (Integer i = 0; i < fromInteger(valueOf(NUM_MMU)); i = i + 1)
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            Integer idx = (base_mmu + i) * n_ports + p;
            rule collect_resp_matmul if (matmul_units[i].get_port_responses[p].has_port_response());
                let r <- matmul_units[i].get_port_responses[p].get_port_response();
                resp_arb.inputs_fifo[idx].enq(r);
            endrule
        end
    for (Integer i = 0; i < fromInteger(valueOf(NUM_PMU)); i = i + 1)
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            Integer idx = (base_pmu + i) * n_ports + p;
            rule collect_resp_pmu if (pmu_units[i].get_port_responses[p].has_port_response());
                let r <- pmu_units[i].get_port_responses[p].get_port_response();
                resp_arb.inputs_fifo[idx].enq(r);
            endrule
        end

    // Broadcast 1-to-N for responses
    Broadcast_1toN_IFC#(TMul#(NUM_RESOURCES, NUM_PORTS), ResponseChannel) resp_bcast <- mkBroadcast_1toN;

    rule broadcast_one_port_response;
        resp_bcast.in.enq(resp_arb.out.first);
        resp_arb.out.deq;
    endrule

    // Delivery: one rule per unit/port
    for (Integer i = 0; i < fromInteger(valueOf(NUM_IO)); i = i + 1)
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            Integer idx = (base_io + i) * n_ports + p;
            PortID port_id = fromInteger(p);
            rule deliver_io;
                if (resp_bcast.outputs[idx].dataout matches tagged Valid .resp) begin
                    io_units[i].public_output_handshakes[p].put_response(resp);
                    resp_bcast.outputs[idx].ack;
                end
            endrule
        end
    for (Integer i = 0; i < fromInteger(valueOf(NUM_CU)); i = i + 1)
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            Integer idx = (base_cu + i) * n_ports + p;
            PortID port_id = fromInteger(p);
            rule deliver_compute;
                if (resp_bcast.outputs[idx].dataout matches tagged Valid .resp) begin
                    compute_units[i].public_output_handshakes[p].put_response(resp);
                    resp_bcast.outputs[idx].ack;
                end
            endrule
        end
    for (Integer i = 0; i < fromInteger(valueOf(NUM_MU)); i = i + 1)
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            Integer idx = (base_mu + i) * n_ports + p;
            PortID port_id = fromInteger(p);
            rule deliver_meta;
                if (resp_bcast.outputs[idx].dataout matches tagged Valid .resp) begin
                    meta_units[i].public_output_handshakes[p].put_response(resp);
                    resp_bcast.outputs[idx].ack;
                end
            endrule
        end
    for (Integer i = 0; i < fromInteger(valueOf(NUM_MMU)); i = i + 1)
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            Integer idx = (base_mmu + i) * n_ports + p;
            PortID port_id = fromInteger(p);
            rule deliver_matmul;
                if (resp_bcast.outputs[idx].dataout matches tagged Valid .resp) begin
                    matmul_units[i].public_output_handshakes[p].put_response(resp);
                    resp_bcast.outputs[idx].ack;
                end
            endrule
        end
    for (Integer i = 0; i < fromInteger(valueOf(NUM_PMU)); i = i + 1)
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            Integer idx = (base_pmu + i) * n_ports + p;
            PortID port_id = fromInteger(p);
            rule deliver_pmu;
                if (resp_bcast.outputs[idx].dataout matches tagged Valid .resp) begin
                    pmu_units[i].public_output_handshakes[p].put_response(resp);
                    resp_bcast.outputs[idx].ack;
                end
            endrule
        end


    interface decoder = instruction_decoder;
    interface sched_io = scheduler_io;
    interface sched_compute = scheduler_compute;
    interface sched_meta = scheduler_meta;
    interface sched_matmul = scheduler_matmul;
    interface sched_pmu = scheduler_pmu;
    method Bool is_initialized = True;

    method Action print_all_pmu_stats();
        for (Integer i = 0; i < fromInteger(valueOf(NUM_PMU)); i = i + 1)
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
