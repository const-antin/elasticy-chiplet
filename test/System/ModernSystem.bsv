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
import TestBase::*;

typedef 10 NUM_ENTRIES;
typedef 5 NUM_DEPTH;
typedef 6 NUM_RESOURCES;

function UInt#(TLog#(NUM_ENTRIES)) idToStorageLocation(GlobalPortID x);
    return truncate(x.sid.id);
endfunction

function GlobalPortID storageLocationToId(UInt#(TLog#(NUM_ENTRIES)) x); 
    return GlobalPortID {sid: StreamID {id: extend(x), compute_type: ComputeType_MU}, pid: 0};
endfunction

function UInt#(32) locationToLinear(XLoc x, YLoc y); 
    UInt#(32) x_val = extend(unpack(pack(x)));
    UInt#(32) y_val = extend(unpack(pack(y)));
    return y_val * 2 + (x_val - 1);
endfunction

(* synthesize *)
module mkMetaPreemptionTable(MultiPortPreemptionTable_IFC#(NUM_ENTRIES, NUM_DEPTH, NUM_RESOURCES, NUM_PORTS));
    let p <- mkMultiPortPreemptionTable(idToStorageLocation, storageLocationToId, locationToLinear);
    return p;
endmodule

module mkModernSystemTest (Test);

    // 2x3 meta unit layout: (1,0), (2,0), (1,1), (2,1), (1,2), (2,2)
    // Preemption table at (0,0)

    Vector#(NUM_PORTS, InterconnectIfc#(3, 3)) interconnect <- replicateM(mkInterconnect_3x3_5);
    
    Vector#(6, ReconfigurableMETA_CHAIN_3) scus <- replicateM(mkReconfigurableMETA_CHAIN_3_synth);
    
    MultiPortPreemptionTable_IFC#(10, 5, 6, NUM_PORTS) preemption_table <- mkMetaPreemptionTable;

    
    FIFOF#(GlobalPortID) unblock_token_in <- mkPipelineFIFOF();
    Vector#(6, Reg#(NodeState)) activity_in <- replicateM(mkConfigRegU);
    
    Vector#(TMul#(6, NUM_PORTS), FIFOF#(GlobalPortID)) request_from_ic <- replicateM(mkPipelineFIFOF());
    FIFONto1_IFC#(TMul#(6, NUM_PORTS), GlobalPortID) request_from_ic_n <- mkFIFONto1_TMul_6_NUM_PORTS_GlobalPortID;
    for (Integer i = 0; i < 6 * fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
        mkConnection(request_from_ic[i], request_from_ic_n.inputs[i]);
    end
    
    FIFOF#(Tuple3#(XLoc, YLoc, GlobalPortID)) request_to_preemption_table <- mkPipelineFIFOF();
    Vector#(NUM_PORTS, FIFOF#(Tuple3#(XLoc, YLoc, GlobalPortID))) request_to_preemption_table_ports <- replicateM(mkPipelineFIFOF());
    
    Reg#(Maybe#(GlobalPortID)) request_broadcast_to_nodes <- mkReg(tagged Invalid);
    
    Reg#(Maybe#(Entry)) lookup_response <- mkDReg(tagged Invalid);

    Reg#(Maybe#(StreamID)) invalidate_target <- mkDReg(tagged Invalid);

    function get_reconfigure_me(ReconfigurableMETA_CHAIN_3 x); 
        return x.reconfigure_me;
    endfunction 

    // Scheduler for 6 meta units in 2x3 layout
    // unit_base_offset=1 (x starts at 1), num_resource_types=1 (only meta), 
    // num_x_resources_total=3 (interconnect width), num_x_for_this_type=2 (2 columns)
    Scheduler#(6, 10, ReconfigurableMETA_CHAIN_3_Config) scheduler <- mkScheduler(
        unblock_token_in,
        activity_in,
        map(get_reconfigure_me, scus),
        request_from_ic_n.out,
        request_to_preemption_table,
        request_broadcast_to_nodes,
        invalidate_target,
        1,
        1,
        3,
        2,
        0,  // unit_y_offset (Meta units start at y=0)
        ComputeType_MU
    );

    Vector#(6, Vector#(NUM_PORTS, RoutingTranslator)) routing_translators = newVector;
    
    for (Integer i = 0; i < 6; i = i + 1) begin 
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin 
            let translator <- mkRoutingTranslator(
                request_from_ic[i * fromInteger(valueOf(NUM_PORTS)) + j], lookup_response, invalidate_target);
            routing_translators[i][j] = translator;
        end
    end

    // Map unit index to (x, y) coordinates
    // Unit 0 -> (1,0), Unit 1 -> (2,0), Unit 2 -> (1,1), Unit 3 -> (2,1), Unit 4 -> (1,2), Unit 5 -> (2,2)
    function XLoc getX(Integer i) = fromInteger(1 + (i % 2));
    function YLoc getY(Integer i) = fromInteger(i / 2);

    // Wire all 4 ports for each of the 6 meta units
    // Create bridges outside the loop to avoid type inference issues
    for (Integer i = 0; i < 6; i = i + 1) begin 
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin 
            XLoc x = getX(i);
            YLoc y = getY(i);
            
            // Connect sends - for now just port 0 (can be enhanced later to use all 4 ports)
            // Use the same pattern as Fabric.bsv: SendCommit -> RecvCommitToFIFOF -> FIFOF
            mkConnection(scus[i].sends[j], routing_translators[i][j].put);        
            // RoutingTranslator to Interconnect (single connection)
            mkConnection(routing_translators[i][j].get, interconnect[j].put[y][x]);
            
            // Interconnect to Compute Groups - connect port 0 (all 4 ports can send, but only port 0 receives)
            // Use the same pattern as Fabric.bsv: Get -> FIFOF -> FIFOFToSendCommit -> RecvCommit
            mkConnection(interconnect[j].get[y][x], scus[i].recvs[j]);
        end 
    end

    // Preemption Table connects to Interconnect at (0, 0)
    for (Integer i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
        mkConnection(preemption_table.from_preempt[i], interconnect[i].put[0][0]);
        mkConnection(interconnect[i].get[0][0], preemption_table.into_preempt[i]);
        mkConnection(preemption_table.preempt_request[i], request_to_preemption_table_ports[i]);
    end

    rule request_to_preemption_table_fanout;
        let request = request_to_preemption_table.first();
        request_to_preemption_table.deq();
        for (Integer i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
            request_to_preemption_table_ports[i].enq(request);
        end
    endrule

    InstructionDecoder#(AnyGroupConfig, 32) i_reader <- mkInstructionDecoder_AnyGroupConfig_32;

    let fsm <- mkAutoFSM(
        seq
            while (i_reader.hasMore()) action 
                let instr <- i_reader.readInstruction();
                case (instr) matches
                    tagged Tag_META_CHAIN_3 .cfg: begin
                        scheduler.write_config(cfg, cfg.ready);
                    end
                endcase
                $display("Programmed instruction: ", fshow(instr));
            endaction
            while (!preemption_table.is_initialized()) noAction;
            scheduler.start();
            $display("Started execution.");
            while (True) noAction;
        endseq 
    );

    Reg#(Maybe#(Entry)) next_entry <- mkReg(tagged Invalid);
    for (Integer i = 0; i < 6; i = i + 1) begin 
        for (Integer j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin 
            let x = getX(i);
            let y = getY(i);
            rule pass_lookup_response_unit_port;
                let configuration <- scus[i].get_configurations[j].get_configuration();
                $display("Put lookup response for unit ", i, " port ", j, ": ", fshow(configuration));
                lookup_response <= tagged Valid Entry {id: configuration, x: x, y: y};
                if (next_entry matches tagged Invalid) begin 
                    next_entry <= tagged Valid Entry {id: configuration, x: x, y: y};
                end
            endrule 
        end 
    end

    // let put_data_in_after_lookup <- mkAutoFSM(
    //     seq 
    //         while (!isValid(next_entry)) noAction;
    //         action                 
    //             $display("Putting data in after lookup: ", fshow(next_entry.Valid));
    //             interconnect.put[1][0].put(
    //                 DataWithTarget {
    //                     data: ChannelMessage {
    //                         body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 0), 
    //                         id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0}}, 
    //                         x: next_entry.Valid.x, 
    //                         y: next_entry.Valid.y});
    //         endaction 
    //         while (True) noAction;
    //     endseq 
    // );

    rule save_activity;
        for (Integer i = 0; i < 6; i = i + 1) begin 
            activity_in[i] <= scus[i].get_activity();
        end
    endrule 
endmodule 