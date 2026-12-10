import TestBase::*;
import StmtFSM::*;
import Vector::*;
import FIFOF::*;
import Types::*;
import InterconnectTypes::*;
import Parameters::*;
import NeighborInterconnect::*;
import Configs::*;
import ReconfigurableMemoryUnit::*;
import OffChipCredit::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import CommitToFIFO_DataPTarget::*;
import HandshakeTypes::*;
import Connectable::*;
// [timeout_minutes=60]
module mkSimpleMemorySystemTest(Test);
    
    Vector#(NUM_PMUS_X, Vector#(NUM_PMUS_Y, Vector#(NUM_PORTS, FIFOF#(ChannelMessage)))) mmu_in <- replicateM(replicateM(replicateM(mkFIFOF)));
    Vector#(NUM_PMUS_X, Vector#(NUM_PMUS_Y, Vector#(NUM_PORTS, FIFOF#(ChannelMessage)))) mmu_out <- replicateM(replicateM(replicateM(mkFIFOF)));
    
    NeighborInterconnectIfc#(NUM_PMUS_X, NUM_PMUS_Y) neighbor_interconnect <- mkNeighborInterconnect_PMUGrid;

    Vector#(NUM_PMUS_X, Vector#(NUM_PMUS_Y, Reg#(Maybe#(GlobalPortID)))) my_id <- replicateM(replicateM(mkReg(tagged Invalid)));
    
    Vector#(NUM_PMUS_X, Vector#(NUM_PMUS_Y, MemoryUnit)) mmu_units = newVector;
    
    Vector#(NUM_PMUS_X, Vector#(NUM_PMUS_Y, FIFOF#(ChannelMessage))) neighbor_in <- replicateM(replicateM(mkFIFOF));
    Vector#(NUM_PMUS_X, Vector#(NUM_PMUS_Y, SendCommitToFIFOF#(DataWithPTarget))) neighborOutAdapter <- replicateM(replicateM(mkFIFOFToSendCommitDataWithPTarget));

    for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PMUS_Y)); i = i + 1) begin
        for (Int#(32) j = 0; j < fromInteger(valueOf(NUM_PMUS_X)); j = j + 1) begin
            mkConnection(neighbor_interconnect.get[i][j], neighbor_in[i][j]);
            mkConnection(neighborOutAdapter[i][j].send, neighbor_interconnect.recv[i][j]);
        end
    end

    for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PMUS_Y)); i = i + 1) begin
        for (Int#(32) j = 0; j < fromInteger(valueOf(NUM_PMUS_X)); j = j + 1) begin
            mmu_units[i][j] <- mkMemoryUnit(mmu_in[i][j], mmu_out[i][j], my_id[i][j], i, j, 0, neighbor_in[i][j], neighborOutAdapter[i][j].fifof, replicate(False));

            // Every PMU always gets its off-chip credits (no bandwidth contention to arbitrate).
            (* no_implicit_conditions, fire_when_enabled *)
            rule grant_offchip_credits;
                mmu_units[i][j].offchip_read_credit_grant(True);
                mmu_units[i][j].offchip_write_credit_grant(True);
            endrule
        end
    end

    rule buf_feedback;
        let {data, st, endt, tst} = mmu_out[0][0][1].first.body.Tag_Data;
        mmu_in[0][0][1].enq(ChannelMessage { body: tagged Tag_Data tuple4(data, st, endt, tst), id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }});
        mmu_out[0][0][1].deq;
    endrule 

    Reg#(UInt#(32)) received_output <- mkReg(0);
    rule display_output;
        let received = mmu_out[0][0][0].first;
        $display("received_output: ", fshow(received));
        received_output <= received_output + 1;
        mmu_out[0][0][0].deq;
    endrule 

    let fsm <- mkAutoFSM(
        seq 
            action 
                let x <- mmu_units[0][0].set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
                    passthrough: False,
                    rank: 1,
                    data_input_idx: 0,
                    token_input_idx: 1,
                    token_output_idx: 1,
                    data_output_idx: 0,
                    storage_limit: 2, accum_reduces_t_st_level: False, token_promotes_t_st_level: False,
                    evict_priority: tagged Invalid, accum_rank: tagged Invalid,
                    repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: True },
                    parallel: tagged Invalid
                });
                my_id[0][0] <= tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };
            endaction 
            repeat(50) 
                action 
                    let msg = ChannelMessage { body: tagged Tag_Data tuple4(tagged Tag_Tile 0, 0, 0, 0), id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }};
                    mmu_in[0][0][0].enq(msg);
                endaction 
            action 
                let msg = ChannelMessage { body: tagged Tag_Data tuple4(tagged Tag_Tile 0, 5, 0, 0), id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }};
                mmu_in[0][0][0].enq(msg);
            endaction 
            await(received_output == 51);
            test_success();
        endseq 
    );
endmodule 