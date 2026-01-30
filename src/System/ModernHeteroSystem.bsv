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
    for (YLoc i = 0; i < 4; i = i + 1) begin
        pmu_units[i] <- mkReconfigurablePMU_3META_COMPUTE(Location { x: 4, y: i });
    end
    
    // Multi-port preemption table
    MultiPortPreemptionTable_IFC#(NUM_ENTRIES, NUM_DEPTH, NUM_RESOURCES, NUM_PORTS) preemption_table <- mkHeteroPreemptionTable;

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
            tagged Tag_Cancel .rq: p = rq.request_id;
        endcase
        return p;
    endfunction

    function Location request_loc_of(RequestChannel rc);
        Location l = ?;
        case (rc) matches
            tagged Tag_Request .rq: l = rq.location;
            tagged Tag_Cancel .rq: l = rq.location;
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

    // Per-scheduler outputs (merged later)
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) stp_io <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) stp_cu <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) stp_mu <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) stp_mmu <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(SchedulerToPreemption)) stp_pmu <- replicateM(mkPipelineFIFOF);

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
        inv_pmu,
        4,  // unit_base_offset (column 4)
        5,  // num_resource_types
        5,  // num_x_resources_total
        1,  // num_x_for_this_type (1 column)
        0,  // unit_y_offset (PMU units start at y=0)
        ComputeType_PMU
    );

    rule do_attach_out;
        // Wire units into the interconnects
        for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            // IO at (0,1..3)
            for (Int#(4) i = 0; i < 3; i = i + 1) begin
                let send_io = io_units[i].sends[p];
                let recv_ic = interconnects[p].recv[i + 1][0];

                if (send_io.dataout matches tagged Valid .data) begin
                    recv_ic.datain(data);
                end
            end
            // Compute at (1,0..3)
            for (Int#(4) i = 0; i < 4; i = i + 1) begin
                let send_compute = compute_units[i].sends[p];
                let recv_ic = interconnects[p].recv[i][1];

                if (send_compute.dataout matches tagged Valid .data) begin
                    recv_ic.datain(data);
                end
            end
            // Meta at (2,0..3)
            for (Int#(4) i = 0; i < 4; i = i + 1) begin
                let send_meta = meta_units[i].sends[p];
                let recv_ic = interconnects[p].recv[i][2];

                if (send_meta.dataout matches tagged Valid .data) begin
                    recv_ic.datain(data);
                end
            end
            // Matmul at (3,0..3)
            for (Int#(4) i = 0; i < 4; i = i + 1) begin
                let send_matmul = matmul_units[i].sends[p];
                let recv_ic = interconnects[p].recv[i][3];

                if (send_matmul.dataout matches tagged Valid .data) begin
                    recv_ic.datain(data);
                end
            end
            // PMU at (4,0..3)
            for (Int#(4) i = 0; i < 4; i = i + 1) begin
                let send_pmu = pmu_units[i].sends[p];
                let recv_ic = interconnects[p].recv[i][4];

                if (send_pmu.dataout matches tagged Valid .data) begin
                    recv_ic.datain(data);
                end
            end

            let recv_ic_p = interconnects[p].recv[0][0];
            if (preemption_table.from_preempt[p].dataout matches tagged Valid .data) begin
                recv_ic_p.datain(data);
            end 
        end
    endrule 

    rule do_attach_in;
        // Wire units into the interconnects
        for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            // IO at (0,1..3)
            for (Int#(4) i = 0; i < 3; i = i + 1) begin

                let recv_io = io_units[i].recvs[p];
                let get_ic = interconnects[p].get[i + 1][0];

                if (get_ic.dataout matches tagged Valid .data) begin
                    recv_io.datain(data);
                end 
            end
            // Compute at (1,0..3)
            for (Int#(4) i = 0; i < 4; i = i + 1) begin
                let recv_compute = compute_units[i].recvs[p];
                let get_ic = interconnects[p].get[i][1];

                if (get_ic.dataout matches tagged Valid .data) begin
                    recv_compute.datain(data);
                end
            end
            // Meta at (2,0..3)
            for (Int#(4) i = 0; i < 4; i = i + 1) begin

                let recv_meta = meta_units[i].recvs[p];
                let get_ic = interconnects[p].get[i][2];

                if (get_ic.dataout matches tagged Valid .data) begin
                    recv_meta.datain(data);
                end
            end
            // Matmul at (3,0..3)
            for (Int#(4) i = 0; i < 4; i = i + 1) begin
                let recv_matmul = matmul_units[i].recvs[p];
                let get_ic = interconnects[p].get[i][3];

                if (get_ic.dataout matches tagged Valid .data) begin
                    recv_matmul.datain(data);
                end
            end
            // PMU at (4,0..3)
            for (Int#(4) i = 0; i < 4; i = i + 1) begin
                let recv_pmu = pmu_units[i].recvs[p];
                let get_ic = interconnects[p].get[i][4];

                if (get_ic.dataout matches tagged Valid .data) begin
                    recv_pmu.datain(data);
                end
            end

            let send_ic_p = interconnects[p].get[0][0];
            if (send_ic_p.dataout matches tagged Valid .data) begin
                preemption_table.into_preempt[p].datain(data);
            end 
        end
    endrule 

    // Merge scheduler->preemption traffic across compute types, per port
    Vector#(NUM_PORTS, FIFO_Nto1_IFC#(5, SchedulerToPreemption)) stp_arbs <- replicateM(mkSchedulerToPreemptionArbiter);
    rule put_stp;
        for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            if (stp_io[p].notEmpty &&& stp_arbs[p].inputs_fifo[0].notFull) begin
                stp_arbs[p].inputs_fifo[0].enq(stp_io[p].first);
                stp_io[p].deq;
            end 
            if (stp_cu[p].notEmpty &&& stp_arbs[p].inputs_fifo[1].notFull) begin
                stp_arbs[p].inputs_fifo[1].enq(stp_cu[p].first);
                stp_cu[p].deq;
            end 
            if (stp_mu[p].notEmpty &&& stp_arbs[p].inputs_fifo[2].notFull) begin
                stp_arbs[p].inputs_fifo[2].enq(stp_mu[p].first);
                stp_mu[p].deq;
            end 
            if (stp_mmu[p].notEmpty &&& stp_arbs[p].inputs_fifo[3].notFull) begin
                stp_arbs[p].inputs_fifo[3].enq(stp_mmu[p].first);
                stp_mmu[p].deq;
            end 
            if (stp_pmu[p].notEmpty &&& stp_arbs[p].inputs_fifo[4].notFull) begin
                stp_arbs[p].inputs_fifo[4].enq(stp_pmu[p].first);
                stp_pmu[p].deq;
            end 
        end 
    endrule 
    for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
        mkConnection(preemption_table.preempt_request[p], toGet(stp_arbs[p].out));
    end

    FIFO_Nto1_IFC#(TMul#(NUM_RESOURCES, NUM_PORTS), StreamID) unblk_arb <- mkUnblockArbiter;
    Int#(8) np = fromInteger(valueOf(NUM_PORTS));
    // IO: 3
    rule put_unblock;
        for (Int#(8) i = 0; i < 3; i = i + 1) begin
            for (Int#(8) p = 0; p < np; p = p + 1) begin
                Int#(8) idx = 0 * np + i * np + p;
                if (io_units[i].unblock_token_out_fifo[p].notEmpty &&& unblk_arb.inputs_fifo[idx].notFull) begin
                    let token = io_units[i].unblock_token_out_fifo[p].first;
                    unblk_arb.inputs_fifo[idx].enq(token);
                    io_units[i].unblock_token_out_fifo[p].deq();
                end
            end
        end
        for (Int#(8) i = 0; i < 4; i = i + 1) begin
            for (Int#(8) p = 0; p < np; p = p + 1) begin
                Int#(8) idx = 3 * np + i * np + p;
                if (compute_units[i].unblock_token_out_fifo[p].notEmpty &&& unblk_arb.inputs_fifo[idx].notFull) begin
                    let token = compute_units[i].unblock_token_out_fifo[p].first;
                    unblk_arb.inputs_fifo[idx].enq(token);
                    compute_units[i].unblock_token_out_fifo[p].deq();
                end
            end
        end
        for (Int#(8) i = 0; i < 4; i = i + 1) begin
            for (Int#(8) p = 0; p < np; p = p + 1) begin
                Int#(8) idx = 7 * np + i * np + p;
                if (meta_units[i].unblock_token_out_fifo[p].notEmpty &&& unblk_arb.inputs_fifo[idx].notFull) begin
                    let token = meta_units[i].unblock_token_out_fifo[p].first;
                    unblk_arb.inputs_fifo[idx].enq(token);
                    meta_units[i].unblock_token_out_fifo[p].deq();
                end
            end
        end
        for (Int#(8) i = 0; i < 4; i = i + 1) begin
            for (Int#(8) p = 0; p < np; p = p + 1) begin
                Int#(8) idx = 11 * np + i * np + p;
                if (matmul_units[i].unblock_token_out_fifo[p].notEmpty &&& unblk_arb.inputs_fifo[idx].notFull) begin
                    let token = matmul_units[i].unblock_token_out_fifo[p].first;
                    unblk_arb.inputs_fifo[idx].enq(token);
                    matmul_units[i].unblock_token_out_fifo[p].deq();
                end
            end
        end
        for (Int#(8) i = 0; i < 4; i = i + 1) begin
            for (Int#(8) p = 0; p < np; p = p + 1) begin
                Int#(8) idx = 15 * np + i * np + p;
                if (pmu_units[i].unblock_token_out_fifo[p].notEmpty &&& unblk_arb.inputs_fifo[idx].notFull) begin
                    let token = pmu_units[i].unblock_token_out_fifo[p].first;
                    unblk_arb.inputs_fifo[idx].enq(token);
                    pmu_units[i].unblock_token_out_fifo[p].deq();
                end
            end
        end
    endrule 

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
    Vector#(NUM_PORTS, FIFO_Nto1_IFC#(5, GlobalPortID)) inv_arbs <- replicateM(mkInvalidationArbiter);
    rule pass_invalidation;
        for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            if (inv_io[p].notEmpty &&& inv_arbs[p].inputs_fifo[0].notFull) begin
                inv_arbs[p].inputs_fifo[0].enq(inv_io[p].first);
                inv_io[p].deq;
            end 
            if (inv_cu[p].notEmpty &&& inv_arbs[p].inputs_fifo[1].notFull) begin
                inv_arbs[p].inputs_fifo[1].enq(inv_cu[p].first);
                inv_cu[p].deq;
            end 
            if (inv_mu[p].notEmpty &&& inv_arbs[p].inputs_fifo[2].notFull) begin
                inv_arbs[p].inputs_fifo[2].enq(inv_mu[p].first);
                inv_mu[p].deq;
            end 
            if (inv_mmu[p].notEmpty &&& inv_arbs[p].inputs_fifo[3].notFull) begin
                inv_arbs[p].inputs_fifo[3].enq(inv_mmu[p].first);
                inv_mmu[p].deq;
            end 
            if (inv_pmu[p].notEmpty &&& inv_arbs[p].inputs_fifo[4].notFull) begin
                inv_arbs[p].inputs_fifo[4].enq(inv_pmu[p].first);
                inv_pmu[p].deq;
            end 
        end 
    endrule 

    (* descending_urgency = "broadcast_invalidate, broadcast_one_port_response" *)
    rule broadcast_invalidate;
        let id = inv_arbs[0].out.first;
        $display("Broadcasting invalidate for address ", fshow(id));
        // Broadcast to ALL output handshakes (they will drop if not relevant)
        for (Int#(4) i = 0; i < 3; i = i + 1) begin
            for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
                io_units[i].public_output_handshakes[p].put_response(tagged Tag_Invalidate inv_arbs[p].out.first);
            end
        end
        for (Int#(4) i = 0; i < 4; i = i + 1) begin
            for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
                compute_units[i].public_output_handshakes[p].put_response(tagged Tag_Invalidate inv_arbs[p].out.first);
                meta_units[i].public_output_handshakes[p].put_response(tagged Tag_Invalidate inv_arbs[p].out.first);
                matmul_units[i].public_output_handshakes[p].put_response(tagged Tag_Invalidate inv_arbs[p].out.first);
                pmu_units[i].public_output_handshakes[p].put_response(tagged Tag_Invalidate inv_arbs[p].out.first);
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

    rule fin;
        if (scheduler_io.is_finished() &&& scheduler_compute.is_finished() &&& scheduler_meta.is_finished() &&& scheduler_matmul.is_finished() &&& scheduler_pmu.is_finished()) begin
            $display("All schedulers and PMUs are finished");
            $finish;
        end
    endrule 
endmodule
