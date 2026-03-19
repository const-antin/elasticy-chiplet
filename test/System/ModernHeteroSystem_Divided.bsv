import Interconnect::*;
import Scheduler::*;
import BuildVector::*;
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
        pmu_units[i] <- mkReconfigurablePMU_3META_COMPUTE(Location { x: 4, y: i }, Location { x: truncate(i % 2), y: truncate(i / 2) }, 0);
    end
    
    // Multi-port preemption table (paged storage)
    PagedMultiPortPreemptionTable_IFC#(NUM_ENTRIES, NUM_TOTAL_PAGES, NUM_PAGE_SIZE, NUM_RESOURCES, NUM_PORTS) preemption_table <- mkHeteroPreemptionTable;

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

    // Synthesized schedulers (5x4 layout: IO at col 0 y1-3, CU col 1, MU col 2, MMU col 3, PMU col 4)
    Scheduler#(3, MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config) scheduler_io <- mkScheduler(
        vec(tuple2(0, 1), tuple2(0, 2), tuple2(0, 3)),
        ComputeType_IO
    );
    Scheduler#(4, MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMPUTE_DIRECT_Config) scheduler_compute <- mkScheduler(
        vec(tuple2(1, 0), tuple2(1, 1), tuple2(1, 2), tuple2(1, 3)),
        ComputeType_CU
    );
    Scheduler#(4, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMETA_CHAIN_3_Config) scheduler_meta <- mkScheduler(
        vec(tuple2(2, 0), tuple2(2, 1), tuple2(2, 2), tuple2(2, 3)),
        ComputeType_MU
    );
    Scheduler#(4, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMATMUL_0PRE_0POST_Config) scheduler_matmul <- mkScheduler(
        vec(tuple2(3, 0), tuple2(3, 1), tuple2(3, 2), tuple2(3, 3)),
        ComputeType_MMU
    );
    Scheduler#(4, MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config) scheduler_pmu <- mkScheduler(
        vec(tuple2(4, 0), tuple2(4, 1), tuple2(4, 2), tuple2(4, 3)),
        ComputeType_PMU
    );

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

    // Drain allocation requests from schedulers to compute units
    for (Integer i = 0; i < 3; i = i + 1) begin
        rule drain_allocate_io;
            let t = scheduler_io.requests_to_allocate_fifos[i].first;
            scheduler_io.requests_to_allocate_fifos[i].deq;
            let _ <- io_units[i].reconfigure_me(tpl_1(t), tpl_2(t));
        endrule
    end
    for (Integer i = 0; i < 4; i = i + 1) begin
        rule drain_allocate_compute;
            let t = scheduler_compute.requests_to_allocate_fifos[i].first;
            scheduler_compute.requests_to_allocate_fifos[i].deq;
            let _ <- compute_units[i].reconfigure_me(tpl_1(t), tpl_2(t));
        endrule
    end
    for (Integer i = 0; i < 4; i = i + 1) begin
        rule drain_allocate_meta;
            let t = scheduler_meta.requests_to_allocate_fifos[i].first;
            scheduler_meta.requests_to_allocate_fifos[i].deq;
            let _ <- meta_units[i].reconfigure_me(tpl_1(t), tpl_2(t));
        endrule
    end
    for (Integer i = 0; i < 4; i = i + 1) begin
        rule drain_allocate_matmul;
            let t = scheduler_matmul.requests_to_allocate_fifos[i].first;
            scheduler_matmul.requests_to_allocate_fifos[i].deq;
            let _ <- matmul_units[i].reconfigure_me(tpl_1(t), tpl_2(t));
        endrule
    end
    for (Integer i = 0; i < 4; i = i + 1) begin
        rule drain_allocate_pmu;
            let t = scheduler_pmu.requests_to_allocate_fifos[i].first;
            scheduler_pmu.requests_to_allocate_fifos[i].deq;
            let _ <- pmu_units[i].reconfigure_me(tpl_1(t), tpl_2(t));
        endrule
    end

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

    // Preemption table at (0,0)
    for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
        mkConnection(preemption_table.from_preempt[p], interconnects[p].recv[0][0]);
        mkConnection(preemption_table.into_preempt[p], interconnects[p].get[0][0]);
    end

    // Merge scheduler->preemption Tag_StartReading traffic across compute types, per port
    Vector#(NUM_PORTS, FIFONto1_IFC#(5, SchedulerToPreemption)) stp_sr_arbs <- replicateM(mkFIFONto1);
    for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
        mkConnection(scheduler_io.startreading_to_preemption_table_fifos[p], stp_sr_arbs[p].inputs[0]);
        mkConnection(scheduler_compute.startreading_to_preemption_table_fifos[p], stp_sr_arbs[p].inputs[1]);
        mkConnection(scheduler_meta.startreading_to_preemption_table_fifos[p], stp_sr_arbs[p].inputs[2]);
        mkConnection(scheduler_matmul.startreading_to_preemption_table_fifos[p], stp_sr_arbs[p].inputs[3]);
        mkConnection(scheduler_pmu.startreading_to_preemption_table_fifos[p], stp_sr_arbs[p].inputs[4]);
        mkConnection(preemption_table.preempt_request[p], toGet(stp_sr_arbs[p].out));
    end

    // Merge scheduler->preemption Tag_Request/Tag_Terminate traffic across compute types, per port
    Vector#(NUM_PORTS, Commit_Nto1_IFC#(5, SchedulerToPreemptionWithDest)) stp_fwd_arbs <- replicateM(mkSchedulerToPreemptionWithDestArbiter);
    for (Int#(4) p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
        mkConnection(scheduler_io.requests_to_preemption_table_fifos[p], stp_fwd_arbs[p].inputs[0]);
        mkConnection(scheduler_compute.requests_to_preemption_table_fifos[p], stp_fwd_arbs[p].inputs[1]);
        mkConnection(scheduler_meta.requests_to_preemption_table_fifos[p], stp_fwd_arbs[p].inputs[2]);
        mkConnection(scheduler_matmul.requests_to_preemption_table_fifos[p], stp_fwd_arbs[p].inputs[3]);
        mkConnection(scheduler_pmu.requests_to_preemption_table_fifos[p], stp_fwd_arbs[p].inputs[4]);
        mkConnection(preemption_table.preempt_request_fwd[p], toGet(stp_fwd_arbs[p].out));
    end

    FIFONto1_IFC#(TMul#(NUM_RESOURCES, NUM_PORTS), StreamID) unblk_arb <- mkUnblockArbiter;
    Int#(8) np = fromInteger(valueOf(NUM_PORTS));
    // IO: 3
    for (Int#(8) i = 0; i < 3; i = i + 1) begin
        for (Int#(8) p = 0; p < np; p = p + 1) begin
            Int#(8) idx = 0 * np + i * np + p;
            mkConnection(io_units[i].unblock_token_out[p], unblk_arb.inputs[idx]);
        end
    end
    // Compute: 4
    for (Int#(8) i = 0; i < 4; i = i + 1) begin
        for (Int#(8) p = 0; p < np; p = p + 1) begin
            Int#(8) idx = 3 * np + i * np + p;
            mkConnection(compute_units[i].unblock_token_out[p], unblk_arb.inputs[idx]);
        end
    end
    // Meta: 4
    for (Int#(8) i = 0; i < 4; i = i + 1) begin
        for (Int#(8) p = 0; p < np; p = p + 1) begin
            Int#(8) idx = 7 * np + i * np + p;
            mkConnection(meta_units[i].unblock_token_out[p], unblk_arb.inputs[idx]);
        end
    end
    // Matmul: 4
    for (Int#(8) i = 0; i < 4; i = i + 1) begin
        for (Int#(8) p = 0; p < np; p = p + 1) begin
            Int#(8) idx = 11 * np + i * np + p;
            mkConnection(matmul_units[i].unblock_token_out[p], unblk_arb.inputs[idx]);
        end
    end
    // PMU: 4
    for (Int#(8) i = 0; i < 4; i = i + 1) begin
        for (Int#(8) p = 0; p < np; p = p + 1) begin
            Int#(8) idx = 15 * np + i * np + p;
            mkConnection(pmu_units[i].unblock_token_out[p], unblk_arb.inputs[idx]);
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

    // Merge invalidations from all schedulers and broadcast to ALL output handshakes
    FIFONto1_IFC#(5, GlobalPortID) inv_arb <- mkFIFONto1;
    mkConnection(scheduler_io.invalidate_target_fifo,      inv_arb.inputs[0]);
    mkConnection(scheduler_compute.invalidate_target_fifo, inv_arb.inputs[1]);
    mkConnection(scheduler_meta.invalidate_target_fifo,    inv_arb.inputs[2]);
    mkConnection(scheduler_matmul.invalidate_target_fifo,  inv_arb.inputs[3]);
    mkConnection(scheduler_pmu.invalidate_target_fifo,     inv_arb.inputs[4]);

    rule broadcast_invalidate if (inv_arb.out.notEmpty);
        let id = inv_arb.out.first;
        inv_arb.out.deq;
        ResponseChannel resp = tagged Tag_Reject id;
        // Broadcast to ALL output handshakes (they will drop if not relevant)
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
    rule save_activity;
        for (Integer i = 0; i < 3; i = i + 1)
            scheduler_io.activity_in_registers[i] <= io_units[i].get_activity();
        for (Integer i = 0; i < 4; i = i + 1)
            scheduler_compute.activity_in_registers[i] <= compute_units[i].get_activity();
        for (Integer i = 0; i < 4; i = i + 1)
            scheduler_meta.activity_in_registers[i] <= meta_units[i].get_activity();
        for (Integer i = 0; i < 4; i = i + 1)
            scheduler_matmul.activity_in_registers[i] <= matmul_units[i].get_activity();
        for (Integer i = 0; i < 4; i = i + 1)
            scheduler_pmu.activity_in_registers[i] <= pmu_units[i].get_activity();
    endrule
endmodule
