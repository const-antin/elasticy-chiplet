import TestBase::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import OffChipCredit::*;
import Reconfigurable_Any::*;
import Types::*;
import Parameters::*;
import Configs::*;
import FIFOF::*;
import FIFO::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Vector::*;
import Connectable::*;
import CommitIfc::*;
import HandshakeTypes::*;
import InterconnectTypes::*;
import FShow::*;
import GetPut::*;

// [timeout_minutes=60]
module mkIsolatedPMUTest(Test);

    // C PMU grid (needed for BDPI tick)
    // Unit under test
    OffChipCreditHubIfc oc_hub <- mkOffChipCreditMultiBypass;
    let pmu_unit <- mkReconfigurablePMU_3META_COMPUTE(
        Location { x: 0, y: 0 }, Location { x: 0, y: 0 }, 0,
        oc_hub,
        0
    );

    // FIFO bridges to recvs/sends
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) inputs <- replicateM(mkPipelineFIFOF());
    Vector#(NUM_PORTS, FIFOF#(DataWithPTarget)) outputs <- replicateM(mkPipelineFIFOF());

    FIFOF#(ChannelMessage) loopback_tmp <- mkFIFOF();

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        mkConnection(inputs[i], pmu_unit.recvs[i]);
        mkConnection(outputs[i], pmu_unit.sends[i]);
    end

    let test_sid = StreamID { id: 0, compute_type: ComputeType_PMU };

    Reg#(UInt#(32)) gen_ctr <- mkReg(0);
    Reg#(UInt#(32)) recv_ctr <- mkReg(0);
    UInt#(32) num_tiles = 128;

    // ====== (c) Port 1: forward output request to input, relay response back ======

    rule drain_port1_request (pmu_unit.public_output_handshakes[1].has_next_request_to_scheduler());
        let rq <- pmu_unit.public_output_handshakes[1].get_next_request_to_scheduler();
        $display("Port 1 output request: ", fshow(rq));
        if (rq matches tagged Tag_Request .req) begin
            inputs[1].enq(ChannelMessage {
                body: tagged Tag_Request ChannelMessageRequestType { location: req.location, ctr: req.ctr },
                id: req.request_id,
                ctr: 0
            });
        end
    endrule

    rule handle_port1_response (pmu_unit.get_port_responses[1].has_port_response());
        let resp <- pmu_unit.get_port_responses[1].get_port_response();
        $display("Port 1 input response: ", fshow(resp));
        pmu_unit.public_output_handshakes[1].put_response(resp);
    endrule

    // ====== (d) Port 0: drain output request, give any response ======

    FIFOF#(ResponseChannel) response_fifo <- mkFIFOF();
    rule drain_port0_request;
        let rq <- pmu_unit.public_output_handshakes[0].get_next_request_to_scheduler();
        $display("Port 0 output request: ", fshow(rq));
        if (rq matches tagged Tag_Request .req) begin
            response_fifo.enq(tagged Tag_Response Response { request: req, location: Location { x: 0, y: 0 } });
        end
    endrule

    rule put_port0_response;
        response_fifo.deq;
        pmu_unit.public_output_handshakes[0].put_response(response_fifo.first);
    endrule 

    // ====== Token loopback: port 1 output -> port 1 input ======

    rule tk_loopback;
        let out = outputs[1].first;
        outputs[1].deq;
        $display("tk_loopback: ", fshow(out.data));
        loopback_tmp.enq(out.data);
    endrule

    rule tk_loopback_tmp;
        let out = loopback_tmp.first;
        loopback_tmp.deq;
        $display("tk_loopback_tmp: ", fshow(out));
        inputs[1].enq(out);
    endrule

    // ====== Drain unblock tokens on all ports ======

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule drop_unblock (pmu_unit.unblock_token_out_fifo[i].notEmpty);
            pmu_unit.unblock_token_out_fifo[i].deq;
        endrule
    end

    // ====== Test FSM ======

    mkAutoFSM(
        seq
            // Step 1: Reconfigure with Bufferize config
            action
                let _ <- pmu_unit.reconfigure_me(ReconfigurablePMU_3META_COMPUTE_Config {
                    pmu1: tagged Valid tagged Tag_Bufferize BufferizeConfig {
                        rank: 1,
                        data_input_idx: 0,
                        token_input_idx: 1,
                        token_output_idx: 1,
                        data_output_idx: 0,
                        storage_limit: 4096,
                        prevLocation: tagged Invalid
                    },
                    mu1: tagged Invalid,
                    mu2: tagged Invalid,
                    mu3: tagged Invalid,
                    cu1: tagged Invalid,
                    id: test_sid,
                    ready: True,
                    targets: replicate(tagged Valid GlobalPortID { sid: test_sid, pid: 0 })
                }, 0);
                $display("Reconfigured PMU unit");
            endaction

            // Step 2: (a) Send Tag_Divider into every input
            action
                for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
                    inputs[i].enq(ChannelMessage {
                        body: tagged Tag_Divider,
                        id: GlobalPortID { sid: test_sid, pid: fromInteger(i) },
                        ctr: 0
                    });
                end
                $display("Sent dividers to all inputs");
            endaction

            // Step 2b: Send Tag_Request on port 0 to move InputHandshake from Paused -> Active
            action
                inputs[0].enq(ChannelMessage {
                    body: tagged Tag_Request ChannelMessageRequestType { location: Location { x: 0, y: 0 }, ctr: 0 },
                    id: GlobalPortID { sid: test_sid, pid: 0 },
                    ctr: 0
                });
                $display("Sent Tag_Request on port 0");
            endaction

            // Drain the response from port 0's input handshake (toss it)
            action
                let resp <- pmu_unit.get_port_responses[0].get_port_response();
                $display("Drained port 0 input response (discarded): ", fshow(resp));
            endaction

            // Step 3: (b) Send data tiles and drain results
            par
                while (gen_ctr < num_tiles)
                    seq
                        action
                            Tile data = extend(pack(gen_ctr));
                            StopToken st = gen_ctr + 1 == num_tiles ? 2 : 1;
                            EndToken endt = 0;
                            inputs[0].enq(ChannelMessage {
                                body: tagged Tag_Data tuple3(tagged Tag_Tile data, st, endt),
                                id: GlobalPortID { sid: test_sid, pid: 0 },
                                ctr: 0
                            });
                            gen_ctr <= gen_ctr + 1;
                            $display("generated tile %0d", gen_ctr);
                        endaction
                    endseq
                while (recv_ctr < num_tiles)
                    seq
                        action
                            let out = outputs[0].first;
                            outputs[0].deq;
                            recv_ctr <= recv_ctr + 1;
                            $display("received tile %0d: ", recv_ctr, fshow(out.data));
                        endaction
                    endseq
            endpar
        endseq
    );
endmodule
