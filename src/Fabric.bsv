import Vector::*;
import Routing::*;
import Types::*;
import Parameters::*;
import FIFO::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Scheduler::*;
import GetPut::*;
import Interconnect::*;
import Connectable::*;
import InterconnectTypes::*;
import PreemptionTable::*;
import StmtFSM::*;
import ActivityTypes::*;
import SerDesInstruction::*;
import DReg::*;
import FIFONto1::*;
import Configs::*;
import Reconfigurable_Any::*;
import Reconfigurable_COMPUTE_DIRECT::*;
import Reconfigurable_IO_3META::*;
import Reconfigurable_META_CHAIN_3::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import Reconfigurable_MATMUL_0PRE_0POST::*;
import CPMUGrid::*;
import PMU::*;
import CommitToFIFO::*;
import CommitIfc::*;

typedef 5 NUM_ENTRIES_SCALAR_PCU;
typedef 5 NUM_ENTRIES_MMU;
typedef 5 NUM_ENTRIES_PMU;
typedef 5 NUM_ENTRIES_IO;
typedef 5 NUM_ENTRIES_META;
typedef TMul#(NUM_PORTS, TAdd#(TAdd#(NUM_ENTRIES_SCALAR_PCU, NUM_ENTRIES_MMU), TAdd#(NUM_ENTRIES_PMU, TMul#(NUM_ENTRIES_IO, NUM_ENTRIES_META)))) NUM_ENTRIES_TOTAL;

typedef TMul#(NUM_SCALAR_PCUS_X, NUM_SCALAR_PCUS_Y) NUM_SCALAR_PCUS;
typedef TMul#(NUM_SCALAR_PCUS, NUM_PORTS) NUM_SCALAR_PCUS_PORTS;

typedef TMul#(NUM_IO_X, NUM_IO_Y) NUM_IO;
typedef TMul#(NUM_IO, NUM_PORTS) NUM_IO_PORTS;

typedef TMul#(NUM_MMUS_X, NUM_MMUS_Y) NUM_MMUS;
typedef TMul#(NUM_MMUS, NUM_PORTS) NUM_MMUS_PORTS;

typedef TMul#(NUM_PMUS_X, NUM_PMUS_Y) NUM_PMUS;
typedef TMul#(NUM_PMUS, NUM_PORTS) NUM_PMUS_PORTS;

typedef TMul#(NUM_META_X, NUM_META_Y) NUM_META;
typedef TMul#(NUM_META, NUM_PORTS) NUM_META_PORTS;

typedef TAdd#(TAdd#(NUM_SCALAR_PCUS_X, NUM_IO_X), TAdd#(NUM_MMUS_X, TAdd#(NUM_PMUS_X, NUM_META_X))) NUM_X_RESOURCES;
typedef TMax#(TMax#(NUM_SCALAR_PCUS_Y, NUM_IO_Y), TMax#(NUM_MMUS_Y, TMax#(NUM_PMUS_Y, NUM_META_Y))) NUM_Y_RESOURCES;
typedef TMul#(NUM_X_RESOURCES, NUM_Y_RESOURCES) NUM_RESOURCES;

typedef TAdd#(NUM_SCALAR_PCUS_PORTS, TAdd#(NUM_IO_PORTS, TAdd#(NUM_MMUS_PORTS, TAdd#(NUM_PMUS_PORTS, NUM_META_PORTS)))) TOTAL_PORTS;
typedef TMax#(TMax#(NUM_SCALAR_PCUS_PORTS, NUM_IO_PORTS), TMax#(NUM_MMUS_PORTS, TMax#(NUM_PMUS_PORTS, NUM_META_PORTS))) TOTAL_PORTS_MAX;

// Interconnect offsets
typedef 0 SCALAR_PCU_UNIT_X_OFFSET;
typedef 1 IO_UNIT_X_OFFSET;
typedef 2 MMU_UNIT_X_OFFSET;
typedef 3 PMU_UNIT_X_OFFSET;
typedef 4 META_UNIT_X_OFFSET;
typedef 5 NUM_COMPUTE_TYPES;
typedef 4 INTERCONNECT_BUFFER_DEPTH;

// Preemption table offsets
typedef 0 SCALAR_PCU_PREEMPTION_TABLE_OFFSET;
typedef TAdd#(TMul#(NUM_ENTRIES_SCALAR_PCU, NUM_PORTS), SCALAR_PCU_PREEMPTION_TABLE_OFFSET) IO_UNIT_PREEMPTION_TABLE_OFFSET;
typedef TAdd#(TMul#(NUM_ENTRIES_IO, NUM_PORTS), IO_UNIT_PREEMPTION_TABLE_OFFSET) MMU_PREEMPTION_TABLE_OFFSET;
typedef TAdd#(TMul#(NUM_ENTRIES_MMU, NUM_PORTS), MMU_PREEMPTION_TABLE_OFFSET) PMU_PREEMPTION_TABLE_OFFSET;
typedef TAdd#(TMul#(NUM_ENTRIES_PMU, NUM_PORTS), PMU_PREEMPTION_TABLE_OFFSET) META_PREEMPTION_TABLE_OFFSET;


// Map from (compute type, cx, cy) to global (x, y)
function Tuple2#(XLoc, YLoc) compute_type_to_coord(ComputeType t, XLoc x, YLoc y);
    case (t) matches
        ComputeType_IO: return tuple2(fromInteger(valueOf(IO_UNIT_X_OFFSET)) + fromInteger(valueOf(NUM_COMPUTE_TYPES)) * x, y);
        ComputeType_CU: return tuple2(fromInteger(valueOf(SCALAR_PCU_UNIT_X_OFFSET)) + fromInteger(valueOf(NUM_COMPUTE_TYPES)) * x, y);
        ComputeType_MMU: return tuple2(fromInteger(valueOf(MMU_UNIT_X_OFFSET)) + fromInteger(valueOf(NUM_COMPUTE_TYPES)) * x, y);
        ComputeType_MU: return tuple2(fromInteger(valueOf(META_UNIT_X_OFFSET)) + fromInteger(valueOf(NUM_COMPUTE_TYPES)) * x, y);
        ComputeType_PMU: return tuple2(fromInteger(valueOf(PMU_UNIT_X_OFFSET)) + fromInteger(valueOf(NUM_COMPUTE_TYPES)) * x, y);
    endcase
endfunction 

(* synthesize *)
module mkFabricInterconnect (InterconnectIfc#(NUM_X_RESOURCES, NUM_Y_RESOURCES));
    InterconnectIfc#(NUM_X_RESOURCES, NUM_Y_RESOURCES) interconnect <- mkInterconnect(fromInteger(valueOf(INTERCONNECT_BUFFER_DEPTH)));
    return interconnect;
endmodule

    function UInt#(TLog#(NUM_ENTRIES_TOTAL)) idToStorageLocation(GlobalPortID x);
        case (x.sid.compute_type) matches
            ComputeType_IO: return truncate(fromInteger(valueOf(IO_UNIT_PREEMPTION_TABLE_OFFSET)) + x.sid.id * fromInteger(valueOf(NUM_PORTS)) + extend(x.pid));
            ComputeType_CU: return truncate(fromInteger(valueOf(SCALAR_PCU_PREEMPTION_TABLE_OFFSET)) + x.sid.id * fromInteger(valueOf(NUM_PORTS)) + extend(x.pid));
            ComputeType_MMU: return truncate(fromInteger(valueOf(MMU_PREEMPTION_TABLE_OFFSET)) + x.sid.id * fromInteger(valueOf(NUM_PORTS)) + extend(x.pid));
            ComputeType_MU: return truncate(fromInteger(valueOf(META_PREEMPTION_TABLE_OFFSET)) + x.sid.id * fromInteger(valueOf(NUM_PORTS)) + extend(x.pid));
            ComputeType_PMU: return truncate(fromInteger(valueOf(PMU_PREEMPTION_TABLE_OFFSET)) + x.sid.id * fromInteger(valueOf(NUM_PORTS)) + extend(x.pid));
        endcase 
    endfunction


(* synthesize *)
module mkFabricPreemptionTable (PreemptionTable_IFC#(NUM_ENTRIES_TOTAL, 5, TOTAL_PORTS));
    PreemptionTable_IFC#(NUM_ENTRIES_TOTAL, 5, TOTAL_PORTS) p_table <- mkPreemptionTable(idToStorageLocation);
    return p_table;
endmodule

(* synthesize *)
module mkAllPortStreamIDArbiter (FIFONto1_IFC#(TOTAL_PORTS, StreamID));
    FIFONto1_IFC#(TOTAL_PORTS, StreamID) arbiter <- mkFIFONto1;
    return arbiter;
endmodule 

(* synthesize *)
module mkToPreemptArbiter (FIFONto1_IFC#(TOTAL_PORTS, ChannelMessage));
    FIFONto1_IFC#(TOTAL_PORTS, ChannelMessage) arbiter <- mkFIFONto1;
    return arbiter;
endmodule

(* synthesize *)
module mkPreemptRequestArbiter (FIFONto1_IFC#(TOTAL_PORTS, GlobalPortID));
    FIFONto1_IFC#(TOTAL_PORTS, GlobalPortID) arbiter <- mkFIFONto1;
    return arbiter;
endmodule

(* synthesize *)
module mkFromPreemptDemux (FIFO1ToN_IFC#(TOTAL_PORTS, ChannelMessage));
    FIFO1ToN_IFC#(TOTAL_PORTS, ChannelMessage) demux <- mkFIFO1ToN;
    return demux;
endmodule


module mkReconfigurableFabric (Empty);
    // Wiring for the preemption table.
    Vector#(TOTAL_PORTS, FIFOF#(ChannelMessage)) topreempt <- replicateM(mkPipelineFIFOF);
    Vector#(TOTAL_PORTS, FIFOF#(ChannelMessage)) frompreempt <- replicateM(mkPipelineFIFOF);
    Vector#(TOTAL_PORTS, FIFOF#(GlobalPortID)) preempt_request <- replicateM(mkFIFOF);

    let p_table <- mkFabricPreemptionTable;

    // Nto1: topreempt (N FIFOFs) -> p_table.into_preempt (single input)
    FIFONto1_IFC#(TOTAL_PORTS, ChannelMessage) topreempt_arbiter <- mkToPreemptArbiter;
    for (Int#(32) i = 0; i < fromInteger(valueOf(TOTAL_PORTS)); i = i + 1) begin
        mkConnection(topreempt_arbiter.inputs[i], topreempt[i]);
    end 
    mkConnection(topreempt_arbiter.outWithIndex, p_table.into_preempt);

    // Nto1: preempt_request (N FIFOFs) -> p_table.preempt_request (single input)
    FIFONto1_IFC#(TOTAL_PORTS, GlobalPortID) preempt_request_arbiter <- mkPreemptRequestArbiter;
    for (Int#(32) i = 0; i < fromInteger(valueOf(TOTAL_PORTS)); i = i + 1) begin
        mkConnection(preempt_request_arbiter.inputs[i], preempt_request[i]);
    end 
    mkConnection(preempt_request_arbiter.outWithIndex, p_table.preempt_request);

    // 1toN: p_table.from_preempt (single output) -> frompreempt (N FIFOFs)
    FIFO1ToN_IFC#(TOTAL_PORTS, ChannelMessage) frompreempt_demux <- mkFromPreemptDemux;
    for (Int#(32) i = 0; i < fromInteger(valueOf(TOTAL_PORTS)); i = i + 1) begin
        mkConnection(frompreempt_demux.outputs[i], frompreempt[i]);
    end 
    mkConnection(p_table.from_preempt, frompreempt_demux.in);
    
    // Wiring for the interconnect
    Vector#(TOTAL_PORTS_MAX, InterconnectIfc#(NUM_X_RESOURCES, NUM_Y_RESOURCES)) interconnects <- replicateM(mkFabricInterconnect);

    Vector#(TOTAL_PORTS, FIFOF#(ChannelMessage)) outputs = newVector;
    Vector#(TOTAL_PORTS, FIFOF#(ChannelMessage)) inputs_ic = newVector;

    Vector#(TOTAL_PORTS, FIFOF#(StreamID)) unblock_tokens <- replicateM(mkPipelineFIFOF);
    Vector#(TOTAL_PORTS, FIFOF#(StreamID)) lookup_request <- replicateM(mkPipelineFIFOF);

    Reg#(Maybe#(Entry)) lookup_response <- mkDReg(tagged Invalid);
    Reg#(Maybe#(StreamID)) invalidate_target <- mkDReg(tagged Invalid);

    for (UInt#(32) i = 0; i < fromInteger(valueOf(TOTAL_PORTS)); i = i + 1) begin
        FIFOF#(ChannelMessage) f_in <- mkPipelineFIFOF;
        let out_translator <- mkRoutingTranslator(
            lookup_request[i],
            lookup_response,
            invalidate_target
        );
        outputs[i] = out_translator.put;
        
        // Map port i to source (x,y) in interconnect using per-type grids
        UInt#(32) ic_idx = i % fromInteger(valueOf(MAX_NUM_PORTS));

        // Determine compute type segment and local unit index
        UInt#(32) scalar_ports = fromInteger(valueOf(NUM_SCALAR_PCUS_PORTS));
        UInt#(32) io_ports     = fromInteger(valueOf(NUM_IO_PORTS));
        UInt#(32) mmu_ports    = fromInteger(valueOf(NUM_MMUS_PORTS));
        UInt#(32) pmu_ports    = fromInteger(valueOf(NUM_PMUS_PORTS));
        // meta is remainder

        XLoc x;
        YLoc y;
        if (i < scalar_ports) begin
            UInt#(32) local_port_idx = i;
            UInt#(32) unit_idx = local_port_idx / fromInteger(valueOf(NUM_PORTS));
            UInt#(32) lx = unit_idx % fromInteger(valueOf(NUM_SCALAR_PCUS_X));
            UInt#(32) ly = unit_idx / fromInteger(valueOf(NUM_SCALAR_PCUS_X));
            let coords = compute_type_to_coord(ComputeType_CU, unpack(resize(pack(lx))), unpack(resize(pack(ly))));
            x = tpl_1(coords); y = tpl_2(coords);
        end else if (i < scalar_ports + io_ports) begin
            UInt#(32) local_port_idx = i - scalar_ports;
            UInt#(32) unit_idx = local_port_idx / fromInteger(valueOf(NUM_PORTS));
            UInt#(32) lx = unit_idx % fromInteger(valueOf(NUM_IO_X));
            UInt#(32) ly = unit_idx / fromInteger(valueOf(NUM_IO_X));
            let coords = compute_type_to_coord(ComputeType_IO, unpack(resize(pack(lx))), unpack(resize(pack(ly))));
            x = tpl_1(coords); y = tpl_2(coords);
        end else if (i < scalar_ports + io_ports + mmu_ports) begin
            UInt#(32) local_port_idx = i - (scalar_ports + io_ports);
            UInt#(32) unit_idx = local_port_idx / fromInteger(valueOf(NUM_PORTS));
            UInt#(32) lx = unit_idx % fromInteger(valueOf(NUM_MMUS_X));
            UInt#(32) ly = unit_idx / fromInteger(valueOf(NUM_MMUS_X));
            let coords = compute_type_to_coord(ComputeType_MMU, unpack(resize(pack(lx))), unpack(resize(pack(ly))));
            x = tpl_1(coords); y = tpl_2(coords);
        end else if (i < scalar_ports + io_ports + mmu_ports + pmu_ports) begin
            UInt#(32) local_port_idx = i - (scalar_ports + io_ports + mmu_ports);
            UInt#(32) unit_idx = local_port_idx / fromInteger(valueOf(NUM_PORTS));
            UInt#(32) lx = unit_idx % fromInteger(valueOf(NUM_PMUS_X));
            UInt#(32) ly = unit_idx / fromInteger(valueOf(NUM_PMUS_X));
            let coords = compute_type_to_coord(ComputeType_PMU, unpack(resize(pack(lx))), unpack(resize(pack(ly))));
            x = tpl_1(coords); y = tpl_2(coords);
        end else begin
            UInt#(32) local_port_idx = i - (scalar_ports + io_ports + mmu_ports + pmu_ports);
            UInt#(32) unit_idx = local_port_idx / fromInteger(valueOf(NUM_PORTS));
            UInt#(32) lx = unit_idx % fromInteger(valueOf(NUM_META_X));
            UInt#(32) ly = unit_idx / fromInteger(valueOf(NUM_META_X));
            let coords = compute_type_to_coord(ComputeType_MU, unpack(resize(pack(lx))), unpack(resize(pack(ly))));
            x = tpl_1(coords); y = tpl_2(coords);
        end
        
        mkConnection(out_translator.get, 
            interconnects[ic_idx].put[y][x]
        );

        mkConnection(interconnects[ic_idx].get[y][x], toPut(f_in));
        inputs_ic[i] = f_in;
    end 

    // Build all Reconfigurable Units
    Vector#(NUM_SCALAR_PCUS, Reg#(NodeState)) active_scalar <- replicateM(mkRegU);
    Vector#(NUM_SCALAR_PCUS, ReconfigurableCOMPUTE_DIRECT) scalar_units = newVector;
    Integer pcu_index_base = 0;
    for (Integer i = 0; i < valueOf(NUM_SCALAR_PCUS_X); i = i + 1) begin 
        for (Integer j = 0; j < valueOf(NUM_SCALAR_PCUS_Y); j = j + 1) begin 
            Integer unit_idx = i * valueOf(NUM_SCALAR_PCUS_Y) + j;
            Integer port_base = pcu_index_base + unit_idx * valueOf(NUM_PORTS);
            scalar_units[unit_idx] <- mkReconfigurableCOMPUTE_DIRECT;

            Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outs = takeAt(port_base, outputs);
            Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) ic_ins = takeAt(port_base, inputs_ic);
            Vector#(NUM_PORTS, FIFOFToSendCommit#(ChannelMessage)) in_send <- replicateM(mkFIFOFToSendCommitChannelMessage);
            Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessage)) out_recv <- replicateM(mkFIFOFToRecvCommitChannelMessage);

            for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1) begin
                // Interconnect -> group.recvs
                mkConnection(toGet(ic_ins[k]), toPut(in_send[k].fifof));
                mkConnection(in_send[k].send, scalar_units[unit_idx].recvs[k]);
                mkConnection(scalar_units[unit_idx].sends[k], out_recv[k].recv);
                mkConnection(toGet(out_recv[k].fifof), toPut(outs[k]));

                // Preemption wiring bridges
                let to_pre_bridge <- mkFIFOFToRecvCommitChannelMessage;
                mkConnection(scalar_units[unit_idx].topreempt[k], to_pre_bridge.recv);
                mkConnection(toGet(to_pre_bridge.fifof), toPut(topreempt[port_base + k]));

                let from_pre_send <- mkFIFOFToSendCommitChannelMessage;
                mkConnection(toGet(frompreempt[port_base + k]), toPut(from_pre_send.fifof));
                mkConnection(from_pre_send.send, scalar_units[unit_idx].frompreempt[k]);

                RecvCommitToFIFOF#(GlobalPortID) preq_bridge <- mkRecvCommitToFIFOF;
                mkConnection(scalar_units[unit_idx].preempt_request[k], preq_bridge.recv);
                mkConnection(toGet(preq_bridge.fifof), toPut(preempt_request[port_base + k]));

                RecvCommitToFIFOF#(StreamID) unblk_bridge <- mkRecvCommitToFIFOF;
                mkConnection(scalar_units[unit_idx].unblock_token_out[k], unblk_bridge.recv);
                mkConnection(toGet(unblk_bridge.fifof), toPut(unblock_tokens[port_base + k]));
            end

            rule update_activity_scalar;
                active_scalar[unit_idx] <= scalar_units[unit_idx].get_activity;
            endrule
        end 
    end 

    Vector#(NUM_IO, Reg#(NodeState)) active_io <- replicateM(mkRegU);
    Vector#(NUM_IO, ReconfigurableIO_3META) io_units = newVector;
    Integer io_index_base = pcu_index_base + valueOf(NUM_SCALAR_PCUS_PORTS);
    for (Integer i = 0; i < valueOf(NUM_IO_X); i = i + 1) begin
        for (Integer j = 0; j < valueOf(NUM_IO_Y); j = j + 1) begin
            Integer unit_idx = i * valueOf(NUM_IO_Y) + j;
            Integer port_base = io_index_base + unit_idx * valueOf(NUM_PORTS);
            io_units[unit_idx] <- mkReconfigurableIO_3META;

            Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outs = takeAt(port_base, outputs);
            Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) ic_ins = takeAt(port_base, inputs_ic);
            Vector#(NUM_PORTS, FIFOFToSendCommit#(ChannelMessage)) in_send <- replicateM(mkFIFOFToSendCommitChannelMessage);
            Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessage)) out_recv <- replicateM(mkFIFOFToRecvCommitChannelMessage);

            for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1) begin
                mkConnection(toGet(ic_ins[k]), toPut(in_send[k].fifof));
                mkConnection(in_send[k].send, io_units[unit_idx].recvs[k]);
                mkConnection(io_units[unit_idx].sends[k], out_recv[k].recv);
                mkConnection(toGet(out_recv[k].fifof), toPut(outs[k]));

                let to_pre_bridge <- mkFIFOFToRecvCommitChannelMessage;
                mkConnection(io_units[unit_idx].topreempt[k], to_pre_bridge.recv);
                mkConnection(toGet(to_pre_bridge.fifof), toPut(topreempt[port_base + k]));

                let from_pre_send <- mkFIFOFToSendCommitChannelMessage;
                mkConnection(toGet(frompreempt[port_base + k]), toPut(from_pre_send.fifof));
                mkConnection(from_pre_send.send, io_units[unit_idx].frompreempt[k]);

                RecvCommitToFIFOF#(GlobalPortID) preq_bridge <- mkRecvCommitToFIFOF;
                mkConnection(io_units[unit_idx].preempt_request[k], preq_bridge.recv);
                mkConnection(toGet(preq_bridge.fifof), toPut(preempt_request[port_base + k]));

                RecvCommitToFIFOF#(StreamID) unblk_bridge <- mkRecvCommitToFIFOF;
                mkConnection(io_units[unit_idx].unblock_token_out[k], unblk_bridge.recv);
                mkConnection(toGet(unblk_bridge.fifof), toPut(unblock_tokens[port_base + k]));
            end

            rule update_activity_io;
                active_io[unit_idx] <= io_units[unit_idx].get_activity;
            endrule
        end
    end

    Vector#(NUM_MMUS, Reg#(NodeState)) active_mmu <- replicateM(mkRegU);
    Vector#(NUM_MMUS, ReconfigurableMATMUL_0PRE_0POST) mmu_units = newVector;
    Integer mmu_index_base = io_index_base + valueOf(NUM_IO_PORTS);
    for (Integer i = 0; i < valueOf(NUM_MMUS_X); i = i + 1) begin
        for (Integer j = 0; j < valueOf(NUM_MMUS_Y); j = j + 1) begin
            Integer unit_idx = i * valueOf(NUM_MMUS_Y) + j;
            Integer port_base = mmu_index_base + unit_idx * valueOf(NUM_PORTS);
            mmu_units[unit_idx] <- mkReconfigurableMATMUL_0PRE_0POST;

            Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outs = takeAt(port_base, outputs);
            Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) ic_ins = takeAt(port_base, inputs_ic);
            Vector#(NUM_PORTS, FIFOFToSendCommit#(ChannelMessage)) in_send <- replicateM(mkFIFOFToSendCommitChannelMessage);
            Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessage)) out_recv <- replicateM(mkFIFOFToRecvCommitChannelMessage);

            for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1) begin
                mkConnection(toGet(ic_ins[k]), toPut(in_send[k].fifof));
                mkConnection(in_send[k].send, mmu_units[unit_idx].recvs[k]);
                mkConnection(mmu_units[unit_idx].sends[k], out_recv[k].recv);
                mkConnection(toGet(out_recv[k].fifof), toPut(outs[k]));

                let to_pre_bridge <- mkFIFOFToRecvCommitChannelMessage;
                mkConnection(mmu_units[unit_idx].topreempt[k], to_pre_bridge.recv);
                mkConnection(toGet(to_pre_bridge.fifof), toPut(topreempt[port_base + k]));

                let from_pre_send <- mkFIFOFToSendCommitChannelMessage;
                mkConnection(toGet(frompreempt[port_base + k]), toPut(from_pre_send.fifof));
                mkConnection(from_pre_send.send, mmu_units[unit_idx].frompreempt[k]);

                RecvCommitToFIFOF#(GlobalPortID) preq_bridge <- mkRecvCommitToFIFOF;
                mkConnection(mmu_units[unit_idx].preempt_request[k], preq_bridge.recv);
                mkConnection(toGet(preq_bridge.fifof), toPut(preempt_request[port_base + k]));

                RecvCommitToFIFOF#(StreamID) unblk_bridge <- mkRecvCommitToFIFOF;
                mkConnection(mmu_units[unit_idx].unblock_token_out[k], unblk_bridge.recv);
                mkConnection(toGet(unblk_bridge.fifof), toPut(unblock_tokens[port_base + k]));
            end

            rule update_activity_mmu;
                active_mmu[unit_idx] <= mmu_units[unit_idx].get_activity;
            endrule
        end
    end

    Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, PMU_IFC)) pmus <- mkCPMUGrid;
    Vector#(NUM_PMUS, Reg#(NodeState)) active_pmu <- replicateM(mkRegU);
    Vector#(NUM_PMUS, ReconfigurablePMU_3META_COMPUTE) pmu_units = newVector;
    Integer pmu_index_base = mmu_index_base + valueOf(NUM_MMUS_PORTS);
    for (Integer i = 0; i < valueOf(NUM_PMUS_X); i = i + 1) begin
        for (Integer j = 0; j < valueOf(NUM_PMUS_Y); j = j + 1) begin
            Integer unit_idx = i * valueOf(NUM_PMUS_Y) + j;
            Integer port_base = pmu_index_base + unit_idx * valueOf(NUM_PORTS);
            pmu_units[unit_idx] <- mkReconfigurablePMU_3META_COMPUTE(fromInteger(i), fromInteger(j));

            Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outs = takeAt(port_base, outputs);
            Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) ic_ins = takeAt(port_base, inputs_ic);
            Vector#(NUM_PORTS, FIFOFToSendCommit#(ChannelMessage)) in_send <- replicateM(mkFIFOFToSendCommitChannelMessage);
            Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessage)) out_recv <- replicateM(mkFIFOFToRecvCommitChannelMessage);

            for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1) begin
                mkConnection(toGet(ic_ins[k]), toPut(in_send[k].fifof));
                mkConnection(in_send[k].send, pmu_units[unit_idx].recvs[k]);
                mkConnection(pmu_units[unit_idx].sends[k], out_recv[k].recv);
                mkConnection(toGet(out_recv[k].fifof), toPut(outs[k]));

                let to_pre_bridge <- mkFIFOFToRecvCommitChannelMessage;
                mkConnection(pmu_units[unit_idx].topreempt[k], to_pre_bridge.recv);
                mkConnection(toGet(to_pre_bridge.fifof), toPut(topreempt[port_base + k]));

                let from_pre_send <- mkFIFOFToSendCommitChannelMessage;
                mkConnection(toGet(frompreempt[port_base + k]), toPut(from_pre_send.fifof));
                mkConnection(from_pre_send.send, pmu_units[unit_idx].frompreempt[k]);

                RecvCommitToFIFOF#(GlobalPortID) preq_bridge <- mkRecvCommitToFIFOF;
                mkConnection(pmu_units[unit_idx].preempt_request[k], preq_bridge.recv);
                mkConnection(toGet(preq_bridge.fifof), toPut(preempt_request[port_base + k]));

                RecvCommitToFIFOF#(StreamID) unblk_bridge <- mkRecvCommitToFIFOF;
                mkConnection(pmu_units[unit_idx].unblock_token_out[k], unblk_bridge.recv);
                mkConnection(toGet(unblk_bridge.fifof), toPut(unblock_tokens[port_base + k]));
            end

            rule update_activity_pmu;
                active_pmu[unit_idx] <= pmu_units[unit_idx].get_activity;
            endrule
        end
    end

    Vector#(NUM_META, Reg#(NodeState)) active_meta <- replicateM(mkRegU);
    Vector#(NUM_META, ReconfigurableMETA_CHAIN_3) meta_units = newVector;
    Integer meta_index_base = pmu_index_base + valueOf(NUM_PMUS_PORTS);
    for (Integer i = 0; i < valueOf(NUM_META_X); i = i + 1) begin
        for (Integer j = 0; j < valueOf(NUM_META_Y); j = j + 1) begin
            Integer unit_idx = i * valueOf(NUM_META_Y) + j;
            Integer port_base = meta_index_base + unit_idx * valueOf(NUM_PORTS);
            meta_units[unit_idx] <- mkReconfigurableMETA_CHAIN_3;

            Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outs = takeAt(port_base, outputs);
            Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) ic_ins = takeAt(port_base, inputs_ic);
            Vector#(NUM_PORTS, FIFOFToSendCommit#(ChannelMessage)) in_send <- replicateM(mkFIFOFToSendCommitChannelMessage);
            Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessage)) out_recv <- replicateM(mkFIFOFToRecvCommitChannelMessage);

            for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1) begin
                mkConnection(toGet(ic_ins[k]), toPut(in_send[k].fifof));
                mkConnection(in_send[k].send, meta_units[unit_idx].recvs[k]);
                mkConnection(meta_units[unit_idx].sends[k], out_recv[k].recv);
                mkConnection(toGet(out_recv[k].fifof), toPut(outs[k]));

                let to_pre_bridge <- mkFIFOFToRecvCommitChannelMessage;
                mkConnection(meta_units[unit_idx].topreempt[k], to_pre_bridge.recv);
                mkConnection(toGet(to_pre_bridge.fifof), toPut(topreempt[port_base + k]));

                let from_pre_send <- mkFIFOFToSendCommitChannelMessage;
                mkConnection(toGet(frompreempt[port_base + k]), toPut(from_pre_send.fifof));
                mkConnection(from_pre_send.send, meta_units[unit_idx].frompreempt[k]);

                RecvCommitToFIFOF#(GlobalPortID) preq_bridge <- mkRecvCommitToFIFOF;
                mkConnection(meta_units[unit_idx].preempt_request[k], preq_bridge.recv);
                mkConnection(toGet(preq_bridge.fifof), toPut(preempt_request[port_base + k]));

                RecvCommitToFIFOF#(StreamID) unblk_bridge <- mkRecvCommitToFIFOF;
                mkConnection(meta_units[unit_idx].unblock_token_out[k], unblk_bridge.recv);
                mkConnection(toGet(unblk_bridge.fifof), toPut(unblock_tokens[port_base + k]));
            end

            rule update_activity_meta;
                active_meta[unit_idx] <= meta_units[unit_idx].get_activity;
            endrule
        end
    end

    function getReconfigureCOMPUTE_DIRECT(ReconfigurableCOMPUTE_DIRECT x);
        ReconfigurableCOMPUTE_DIRECT ifc = x;
        return ifc.reconfigure;
    endfunction
    function getReconfigureIO_3META(ReconfigurableIO_3META x);
        ReconfigurableIO_3META ifc = x;
        return ifc.reconfigure;
    endfunction
    function getReconfigureMATMUL_0PRE_0POST(ReconfigurableMATMUL_0PRE_0POST x);
        ReconfigurableMATMUL_0PRE_0POST ifc = x;
        return ifc.reconfigure;
    endfunction
    function getReconfigurePMU_3META_COMPUTE(ReconfigurablePMU_3META_COMPUTE x);
        ReconfigurablePMU_3META_COMPUTE ifc = x;
        return ifc.reconfigure;
    endfunction
    function getReconfigureMETA_CHAIN_3(ReconfigurableMETA_CHAIN_3 x);
        ReconfigurableMETA_CHAIN_3 ifc = x;
        return ifc.reconfigure;
    endfunction

    // Scheduling Logic
    FIFONto1_IFC#(TOTAL_PORTS, StreamID) unblock_tokens_arbiter <- mkAllPortStreamIDArbiter;
    for (Int#(32) i = 0; i < fromInteger(valueOf(TOTAL_PORTS)); i = i + 1) begin
        mkConnection(unblock_tokens_arbiter.inputs[i], unblock_tokens[i]);
    end 
    FIFONto1_IFC#(TOTAL_PORTS, StreamID) lookup_request_arbiter <- mkAllPortStreamIDArbiter;
    for (Int#(32) i = 0; i < fromInteger(valueOf(TOTAL_PORTS)); i = i + 1) begin
        mkConnection(lookup_request_arbiter.inputs[i], lookup_request[i]);
    end 

    // Build the scheduler
    Scheduler#(TMul#(NUM_SCALAR_PCUS_X, NUM_SCALAR_PCUS_Y), NUM_ENTRIES_SCALAR_PCU, ReconfigurableCOMPUTE_DIRECT_Config, ReconfigurableCOMPUTE_DIRECT_State) scalar_scheduler <- mkScheduler(
        unblock_tokens_arbiter.out,
        active_scalar,
        map(getReconfigureCOMPUTE_DIRECT, scalar_units),
        lookup_request_arbiter.out,
        lookup_response, 
        invalidate_target,
        valueOf(SCALAR_PCU_UNIT_X_OFFSET),
        valueOf(NUM_COMPUTE_TYPES),
        valueOf(NUM_X_RESOURCES),
        valueOf(NUM_SCALAR_PCUS_X),
        0,  // unit_y_offset (scalar units start at y=0)
        ComputeType_CU
    );

    Scheduler#(TMul#(NUM_MMUS_X, NUM_MMUS_Y), NUM_ENTRIES_MMU, ReconfigurableMATMUL_0PRE_0POST_Config, ReconfigurableMATMUL_0PRE_0POST_State) mmu_scheduler <- mkScheduler(
        unblock_tokens_arbiter.out,
        active_mmu,
        map(getReconfigureMATMUL_0PRE_0POST, mmu_units),
        lookup_request_arbiter.out,
        lookup_response,
        invalidate_target,
        valueOf(MMU_UNIT_X_OFFSET),
        valueOf(NUM_COMPUTE_TYPES),
        valueOf(NUM_X_RESOURCES),
        valueOf(NUM_MMUS_X),
        0,  // unit_y_offset (mmu units start at y=0)
        ComputeType_MMU
    );

    Scheduler#(TMul#(NUM_PMUS_X, NUM_PMUS_Y), NUM_ENTRIES_PMU, ReconfigurablePMU_3META_COMPUTE_Config, ReconfigurablePMU_3META_COMPUTE_State) pmu_scheduler <- mkScheduler(
        unblock_tokens_arbiter.out,
        active_pmu,
        map(getReconfigurePMU_3META_COMPUTE, pmu_units),
        lookup_request_arbiter.out,
        lookup_response,
        invalidate_target,
        valueOf(PMU_UNIT_X_OFFSET),
        valueOf(NUM_COMPUTE_TYPES),
        valueOf(NUM_X_RESOURCES),
        valueOf(NUM_PMUS_X),
        0,  // unit_y_offset (pmu units start at y=0)
        ComputeType_PMU
    );

    Scheduler#(TMul#(NUM_IO_X, NUM_IO_Y), NUM_ENTRIES_IO, ReconfigurableIO_3META_Config, ReconfigurableIO_3META_State) io_scheduler <- mkScheduler(
        unblock_tokens_arbiter.out,
        active_io,
        map(getReconfigureIO_3META, io_units),
        lookup_request_arbiter.out,
        lookup_response,
        invalidate_target,
        valueOf(IO_UNIT_X_OFFSET),
        valueOf(NUM_COMPUTE_TYPES),
        valueOf(NUM_X_RESOURCES),
        valueOf(NUM_IO_X),
        0,  // unit_y_offset (io units start at y=0 in this fabric)
        ComputeType_IO
    );

    Scheduler#(TMul#(NUM_META_X, NUM_META_Y), NUM_ENTRIES_META, ReconfigurableMETA_CHAIN_3_Config, ReconfigurableMETA_CHAIN_3_State) meta_scheduler <- mkScheduler(
        unblock_tokens_arbiter.out,
        active_meta,
        map(getReconfigureMETA_CHAIN_3, meta_units),
        lookup_request_arbiter.out,
        lookup_response,
        invalidate_target,
        valueOf(META_UNIT_X_OFFSET),
        valueOf(NUM_COMPUTE_TYPES),
        valueOf(NUM_X_RESOURCES),
        valueOf(NUM_META_X),
        0,  // unit_y_offset (meta units start at y=0)
        ComputeType_MU
    );

    // Instruction Loading
    InstructionDecoder#(AnyGroupConfig, 
    TAdd#(
        TAdd#(TAdd#(NUM_ENTRIES_SCALAR_PCU, NUM_ENTRIES_MMU), TAdd#(NUM_ENTRIES_PMU, NUM_ENTRIES_IO)), NUM_ENTRIES_META)) i_reader <- mkInstructionDecoder;

    mkAutoFSM(
        seq
            while (i_reader.hasMore()) action 
                let instr <- i_reader.readInstruction();
                case (instr) matches
                    tagged Tag_COMPUTE_DIRECT .cfg: begin
                        scalar_scheduler.write_config(cfg, cfg.ready);
                    end
                    tagged Tag_MATMUL_0PRE_0POST .cfg: begin
                        mmu_scheduler.write_config(cfg, cfg.ready);
                    end
                    tagged Tag_PMU_3META_COMPUTE .cfg: begin
                        pmu_scheduler.write_config(cfg, cfg.ready);
                    end
                    tagged Tag_IO_3META .cfg: begin
                        io_scheduler.write_config(cfg, cfg.ready);
                    end
                    tagged Tag_META_CHAIN_3 .cfg: begin
                        meta_scheduler.write_config(cfg, cfg.ready);
                    end
                endcase
                $display("Writing config: ", fshow(instr));
            endaction
            while (!p_table.is_initialized()) noAction;
            scalar_scheduler.start();
            mmu_scheduler.start();
            pmu_scheduler.start();
            io_scheduler.start();
            meta_scheduler.start();
            $display("Started execution.");
            while (True) noAction;
        endseq 
    );

endmodule