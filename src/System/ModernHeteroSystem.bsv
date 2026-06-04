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
import SchedulerImport::*;
import SynthInterconnect::*;
import SynthInvalidationArbiter::*;
import PMUTypes::*;
import OffChipCredit::*;
import SynthSchedulerSubs_IO::*;
import SynthSchedulerSubs_GRID::*;
import SynthSchedulerSubs_PMU::*;

typedef 512 NUM_MAX_INSTRUCTIONS;

interface ModernHeteroSystem;
    interface InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS) decoder;
    interface Scheduler#(NUM_IO, MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config) sched_io;
    interface Scheduler#(NUM_CU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMPUTE_DIRECT_Config) sched_compute;
    interface Scheduler#(NUM_MMU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMATMUL_0PRE_0POST_Config) sched_matmul;
    interface Scheduler#(NUM_PMU, MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config) sched_pmu;
    method Bool is_initialized;
    method Action print_all_pmu_stats();
    method Action trigger_all_pmu_stats_emit();
    method Bool all_pmu_stats_emitted();
endinterface

Integer n_io  = valueOf(NUM_IO);
Integer n_cu  = valueOf(NUM_CU);
Integer n_mmu = valueOf(NUM_MMU);
Integer n_pmu = valueOf(NUM_PMU);
Integer n_ports = valueOf(NUM_PORTS);
Integer n_resources = valueOf(NUM_RESOURCES);

function FIFOF#(Bool) get_done_io(ReconfigurableIO_3META x) = x.done;
function FIFOF#(Bool) get_done_cu(ReconfigurableCOMPUTE_DIRECT x) = x.done;
function FIFOF#(Bool) get_done_mmu(ReconfigurableMATMUL_0PRE_0POST x) = x.done;
function FIFOF#(Bool) get_done_pmu(ReconfigurablePMU_3META_COMPUTE x) = x.done;

(* synthesize *)
module mkModernHeteroSystem (ModernHeteroSystem);

    Integer n = valueOf(GRID_N);
    Integer n_io  = valueOf(NUM_IO);
    Integer n_cu  = valueOf(NUM_CU);
    Integer n_mu  = valueOf(NUM_MU);
    Integer n_mmu = valueOf(NUM_MMU);
    Integer n_pmu = valueOf(NUM_PMU);
    Integer n_ports = valueOf(NUM_PORTS);
    Integer n_resources = valueOf(NUM_RESOURCES);
    Integer n_oci = valueOf(OFFCHIP_CREDIT_CLIENTS);

    VCInterconnectIfc#(HETERO_IC_WIDTH, HETERO_IC_HEIGHT, NUM_PORTS) vc_interconnect <- mkVCInterconnect_ModernHeteroSystem;
    NeighborInterconnectIfc#(NUM_PMUS_X, NUM_PMUS_Y) neighbor_interconnect <- mkNeighborInterconnect_PMUGrid;
    InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS) instruction_decoder <- mkInstructionDecoder;

    // Shared off-chip credits: sample IO+PMU wants each cycle; arbiter debits pools and drives grants.
    Vector#(OFFCHIP_HUB_MAX_CLIENTS, Reg#(Bool)) oc_rd_want <- replicateM(mkConfigReg(False));
    Vector#(OFFCHIP_HUB_MAX_CLIENTS, Reg#(Bool)) oc_wr_want <- replicateM(mkConfigReg(False));

    function Bool fnOcReadWant(UInt#(8) j);
        Bool b = False;
        for (Integer x = 0; x < valueOf(OFFCHIP_HUB_MAX_CLIENTS); x = x + 1)
            if (j == fromInteger(x))
                b = readReg(oc_rd_want[x]);
        return b;
    endfunction
    function Bool fnOcWriteWant(UInt#(8) j);
        Bool wb = False;
        for (Integer x = 0; x < valueOf(OFFCHIP_HUB_MAX_CLIENTS); x = x + 1)
            if (j == fromInteger(x))
                wb = readReg(oc_wr_want[x]);
        return wb;
    endfunction
    function UInt#(32) fnOcReadCost(UInt#(8) j);
        return fromInteger(valueOf(OFFCHIP_READ_BURST_CREDITS));
    endfunction
    function UInt#(32) fnOcWriteCost(UInt#(8) j);
        return fromInteger(valueOf(OFFCHIP_WRITE_OC_TILE_CREDITS));
    endfunction

    OffChipCreditHubIfc oc_hub <- mkOffChipCreditMultiArbiter(
        n_oci,
        fromInteger(valueOf(OFFCHIP_READ_REFILL_PER_CYCLE)),
        fromInteger(valueOf(OFFCHIP_WRITE_REFILL_PER_CYCLE)),
        fromInteger(valueOf(OFFCHIP_READ_BUCKET_MAX)),
        fromInteger(valueOf(OFFCHIP_WRITE_BUCKET_MAX)),
        fnOcReadWant,
        fnOcReadCost,
        fnOcWriteWant,
        fnOcWriteCost
    );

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

    function XLoc mu_x(Integer i);   return fromInteger(2*(i % n) + 1);  endfunction
    function YLoc mu_y(Integer i);   return fromInteger(2*(i / n) + 2);  endfunction

    function XLoc cu_x(Integer i);   return fromInteger(2*(i % n) + 2);  endfunction
    function YLoc cu_y(Integer i);   return fromInteger(2*(i / n) + 2);  endfunction

    // IO units (off-chip credit client ids 0 .. n_io-1)
    Vector#(NUM_IO, ReconfigurableIO_3META) io_units = newVector;
    for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1) begin
        io_units[i] <- mkReconfigurableIO_3META(Location { x: to_xloc(io_x(fromInteger(i))), y: to_yloc(io_y(fromInteger(i))) });
    end

    // CU (Compute) units
    Vector#(NUM_CU, ReconfigurableCOMPUTE_DIRECT) compute_units = newVector;
    for (Integer i = 0; i < valueOf(NUM_CU); i = i + 1) begin
        compute_units[i] <- mkReconfigurableCOMPUTE_DIRECT(Location { x: to_xloc(cu_x(fromInteger(i))), y: to_yloc(cu_y(fromInteger(i))) });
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

    // One rule per client: sampling all wants in a single rule makes BSC schedule/codegen a
    // cross-product across every PMU (huge VP muxes, multi-GB compile RAM).
    // No fire_when_enabled on samples: they write oc_*_want; offchip_credit_arb reads it —
    // fire_when_enabled on samples can starve the arb (grants stuck, IO/PMU credit-gated).
    for (Integer j = 0; j < n_io; j = j + 1) begin
        rule oc_sample_io_offchip_want;
            oc_rd_want[j] <= io_units[j].offchip_read_credit_wanted();
            oc_wr_want[j] <= io_units[j].offchip_write_credit_wanted();
        endrule
    end
    for (Integer i = 0; i < n_pmu; i = i + 1) begin
        rule oc_sample_pmu_offchip_want;
            oc_rd_want[n_io + i] <= pmu_units[i].offchip_read_credit_wanted();
            oc_wr_want[n_io + i] <= pmu_units[i].offchip_write_credit_wanted();
        endrule
    end
    // Slots [n_oci .. OFFCHIP_HUB_MAX_CLIENTS) stay False (Reg reset). Do not add per-index
    // clear rules: each would write oc_*_want and conflict with offchip_credit_arb reading
    // the full vector — dozens of fire_when_enabled clears starve the arbiter (grants stuck
    // false; IO read path never opens in sim).

    for (Integer i = 0; i < n_io; i = i + 1) begin
        rule oc_drive_io_grants;
            io_units[i].offchip_read_credit_grant(oc_hub.read_granted(fromInteger(i)));
            io_units[i].offchip_write_credit_grant(oc_hub.write_granted(fromInteger(i)));
        endrule
    end
    for (Integer i = 0; i < n_pmu; i = i + 1) begin
        rule oc_drive_pmu_grants;
            pmu_units[i].offchip_read_credit_grant(oc_hub.read_granted(fromInteger(n_io + i)));
            pmu_units[i].offchip_write_credit_grant(oc_hub.write_granted(fromInteger(n_io + i)));
        endrule
    end

    Reg#(UInt#(64)) oc_cnt_rd_stall <- mkReg(0);
    Reg#(UInt#(64)) oc_cnt_wr_stall <- mkReg(0);
    Reg#(UInt#(64)) oc_cnt_rd_grant <- mkReg(0);
    Reg#(UInt#(64)) oc_cnt_wr_grant <- mkReg(0);
    Reg#(UInt#(32)) oc_mon_cc <- mkReg(0);
    rule oc_credit_monitor;
        oc_mon_cc <= oc_mon_cc + 1;
        UInt#(64) rd_s = 0; UInt#(64) wr_s = 0;
        UInt#(64) rd_g = 0; UInt#(64) wr_g = 0;
        for (Integer j = 0; j < n_oci; j = j + 1) begin
            Bool rw = readReg(oc_rd_want[j]);
            Bool ww = readReg(oc_wr_want[j]);
            Bool rg = oc_hub.read_granted(fromInteger(j));
            Bool wg = oc_hub.write_granted(fromInteger(j));
            if (rw && !rg) rd_s = rd_s + 1;
            if (ww && !wg) wr_s = wr_s + 1;
            if (rg) rd_g = rd_g + 1;
            if (wg) wr_g = wr_g + 1;
        end
        oc_cnt_rd_stall <= oc_cnt_rd_stall + rd_s;
        oc_cnt_wr_stall <= oc_cnt_wr_stall + wr_s;
        oc_cnt_rd_grant <= oc_cnt_rd_grant + rd_g;
        oc_cnt_wr_grant <= oc_cnt_wr_grant + wr_g;
        if (oc_mon_cc % 1024 == 0)
            $display("[OC_CREDIT] cc=%0d rd_grants=%0d rd_stalls=%0d wr_grants=%0d wr_stalls=%0d",
                oc_mon_cc, oc_cnt_rd_grant, oc_cnt_rd_stall, oc_cnt_wr_grant, oc_cnt_wr_stall);
    endrule

    // Done signal vectors from group units
    function FIFOF#(Bool) get_done_io(ReconfigurableIO_3META x) = x.done;
    function FIFOF#(Bool) get_done_cu(ReconfigurableCOMPUTE_DIRECT x) = x.done;
    function FIFOF#(Bool) get_done_mmu(ReconfigurableMATMUL_0PRE_0POST x) = x.done;
    function FIFOF#(Bool) get_done_pmu(ReconfigurablePMU_3META_COMPUTE x) = x.done;

    // Scheduler request FIFOs (from output handshakes, demuxed by compute type)
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_all <- mkPipelineFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_io <- mkPipelineFIFOF;
    FIFOF#(Tuple2#(Location, RequestChannel)) requests_cu <- mkPipelineFIFOF;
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
            ComputeType_MU: begin requests_all.deq; end
            ComputeType_MMU: begin if (requests_mmu.notFull) begin requests_mmu.enq(t); requests_all.deq; end end
            ComputeType_PMU: begin if (requests_pmu.notFull) begin requests_pmu.enq(t); requests_all.deq; end end
            default: begin requests_all.deq; end
        endcase
    endrule

    // Schedulers (using mkSchedulerCore with pre-built synth sub-modules)
    let scheduler_io <- mkIOScheduler;
    let scheduler_compute <- mkCUScheduler;
    let scheduler_matmul <- mkMMUScheduler;
    let scheduler_pmu <- mkPMUScheduler;

    // Fabric-out FIFOs: scheduler request messages to inject at (0,0)
    FIFOF#(DataWithTarget) fabric_out_io <- mkPipelineFIFOF;
    FIFOF#(DataWithTarget) fabric_out_cu <- mkPipelineFIFOF;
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

    // ================================================================
    // Stats collection: gather stats fragments from all PMUs
    // ================================================================
    XLoc stats_target_x = 1;  // Placeholder target (TBD)
    YLoc stats_target_y = 0;

    FIFO_Nto1_IFC#(NUM_PMU, DataWithTarget) stats_arb <- mkFIFO_Nto1;

    for (Integer i = 0; i < valueOf(NUM_PMU); i = i + 1) begin
        rule collect_pmu_stats;
            let raw <- pmu_units[i].stats_out.get();
            stats_arb.inputs_fifo[i].enq(DataWithTarget {
                x: stats_target_x,
                y: stats_target_y,
                data: raw
            });
        endrule
    end

    // Fabric injection at (0,0): arbitrate all scheduler fabric_out FIFOs + stats
    FIFO_Nto1_IFC#(5, DataWithTarget) fabric_inject_arb <- mkFIFO_Nto1;
    mkConnection(toGet(fabric_out_io),  toPut(fabric_inject_arb.inputs_fifo[0]));
    mkConnection(toGet(fabric_out_cu),  toPut(fabric_inject_arb.inputs_fifo[1]));
    mkConnection(toGet(fabric_out_mmu), toPut(fabric_inject_arb.inputs_fifo[2]));
    mkConnection(toGet(fabric_out_pmu), toPut(fabric_inject_arb.inputs_fifo[3]));
    mkConnection(toGet(stats_arb.out),  toPut(fabric_inject_arb.inputs_fifo[4]));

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
    Integer base_mmu = n_io + n_cu;
    Integer base_pmu = n_io + n_cu + n_mmu;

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
    interface sched_matmul = scheduler_matmul;
    interface sched_pmu = scheduler_pmu;
    method Bool is_initialized = True;

    method Action print_all_pmu_stats();
        for (Integer i = 0; i < fromInteger(valueOf(NUM_PMU)); i = i + 1)
            pmu_units[i].print_pmu_stats();
    endmethod

    method Action trigger_all_pmu_stats_emit();
        for (Integer i = 0; i < fromInteger(valueOf(NUM_PMU)); i = i + 1)
            pmu_units[i].trigger_stats_emit();
    endmethod

    method Bool all_pmu_stats_emitted();
        Bool all_done = True;
        for (Integer i = 0; i < fromInteger(valueOf(NUM_PMU)); i = i + 1)
            all_done = all_done && pmu_units[i].stats_emit_done();
        return all_done;
    endmethod

endmodule

// [timeout_minutes=0.00001]
module mkModernHeteroSystemTest (Empty);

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
                    noAction;
                tagged Tag_MATMUL_0PRE_0POST .c:
                    sys.sched_matmul.write_config(c, c.ready);
                tagged Tag_PMU_3META_COMPUTE .c:
                    sys.sched_pmu.write_config(c, c.ready);
            endcase
        endaction

        action
            sys.sched_io.start();
            sys.sched_compute.start();
            sys.sched_matmul.start();
            sys.sched_pmu.start();
        endaction

        await(sys.sched_io.is_finished
           && sys.sched_compute.is_finished
           && sys.sched_matmul.is_finished
           && sys.sched_pmu.is_finished);

        repeat (1000) noAction;

`ifndef SYNTHESIS
        action
            sys.print_all_pmu_stats();
        endaction
`endif

        action
            sys.trigger_all_pmu_stats_emit();
        endaction

        await(sys.all_pmu_stats_emitted());

        $display("Test complete");

        $finish(0);
    endseq);

endmodule
