import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Connectable::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import OffChipCredit::*;
import Reconfigurable_Any::*;
import TestBase::*;
import HandshakeTypes::*;
import InterconnectTypes::*;

module mkPMUTest(Test);

    OffChipCreditHubIfc oc_hub <- mkOffChipCreditMultiBypass;
    let pmu_unit <- mkReconfigurablePMU_3META_COMPUTE(
        Location { x: 0, y: 0 },
        Location { x: 1, y: 0 },
        0,
        oc_hub,
        0
    );

    Vector#(NUM_PORTS, FIFOFToSendCommit#(ChannelMessageBits)) input_adapters <- replicateM(mkFIFOFToSendCommit);
    Vector#(NUM_PORTS, RecvCommitToFIFOF#(DataWithPTarget)) output_adapters <- replicateM(mkRecvCommitToFIFOF);

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        mkConnection(input_adapters[i].send, pmu_unit.recvs[i]);
        mkConnection(pmu_unit.sends[i], output_adapters[i].recv);
    end

    Reg#(ChannelMessage) data_message <- mkRegU;

    mkAutoFSM(
        seq
            action
                let cfg = ReconfigurablePMU_3META_COMPUTE_Config {
                    pmu1: tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
                        passthrough: False,
                        rank: 1,
                        data_input_idx: 0,
                        token_input_idx: 1,
                        token_output_idx: 1,
                        data_output_idx: 0,
                        storage_limit: 1024, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
                    },
                    mu1: tagged Invalid,
                    mu2: tagged Invalid,
                    mu3: tagged Invalid,
                    cu1: tagged Invalid,
                    id: StreamID { id: 0, compute_type: ComputeType_PMU },
                    ready: False,
                    targets: replicate(tagged Invalid)
                };
                cfg.targets[0] = tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };
                cfg.targets[1] = tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 1 };
                pmu_unit.reconfigure_me(cfg);
            endaction
            input_adapters[0].fifof.enq(pack(ChannelMessage { body: tagged Tag_Data tuple4(tagged Tag_Tile 0, 0, 0, 0), id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }}));
            input_adapters[0].fifof.enq(pack(ChannelMessage { body: tagged Tag_Data tuple4(tagged Tag_Tile 0, 1, 0, 0), id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }}));
            action
                let dpt = output_adapters[1].fifof.first;
                output_adapters[1].fifof.deq;
                ChannelMessage msg = unpack(dpt.data);
                let x = msg.body;
                data_message <= ChannelMessage { body: x, id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 1 }};
                $display("output: ", fshow(msg.body));
            endaction
            action
                $display("data_message: ", fshow(data_message));
                input_adapters[1].fifof.enq(pack(data_message));
            endaction
            repeat (5)
                action
                    let dpt = output_adapters[0].fifof.first;
                    output_adapters[0].fifof.deq;
                    ChannelMessage msg = unpack(dpt.data);
                    $display("output (data): ", fshow(msg.body));
                endaction
            repeat(50) noAction();
            test_success();
        endseq
    );

endmodule
