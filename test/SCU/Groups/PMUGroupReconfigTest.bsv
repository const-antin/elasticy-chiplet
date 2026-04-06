package PMUGroupReconfigTest;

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

// PMU Group reconfiguration test:
//
// (a) Single PMU inside a ReconfigurablePMU_3META_COMPUTE group
// (b) Send Tag_Divider into every input to initialise the handshakes
// (c) Token output (port 1) loops back into token input (port 1)
//     with full handshake request/response handling
// (d) Data output (port 0) goes to a "printer" rule that applies
//     backpressure (dequeues every 3rd cycle)
// (e) Reconfigure to config B mid-stream; drain the old pipeline
//     (Tag_Inner / Tag_Data with True flag) into intermediate buffers;
//     forward the Tag_Terminate on the token feedback path
// (f) Config B: store fresh data, dequeue all outputs
// (g) Reconfigure back to config A; restore saved state + preempted
//     pipeline data + dividers
// (h) Verify the remaining config-A data drains correctly

module mkPMUGroupReconfigTest(Test);

    // ===================== Hardware =====================
    OffChipCreditHubIfc oc_hub <- mkOffChipCreditMultiBypass;
    let pmu_unit <- mkReconfigurablePMU_3META_COMPUTE(
        Location { x: 0, y: 0 }, Location { x: 0, y: 0 }, 0,
        oc_hub,
        0
    );

    // FIFO bridges: inputs → recvs, sends → outputs
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage))  inputs  <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(DataWithPTarget)) outputs <- replicateM(mkSizedFIFOF(32));

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        mkConnection(inputs[i],  pmu_unit.recvs[i]);
        mkConnection(outputs[i], pmu_unit.sends[i]);
    end

    // Token loopback staging FIFO (port 1 out → port 1 in)
    FIFOF#(ChannelMessage) loopback_tmp <- mkFIFOF;

    // Intermediate buffers for preempted config-A state
    Reg#(Maybe#(ChannelMessage)) saved_state_a <- mkReg(tagged Invalid);
    FIFOF#(ChannelMessage) saved_p0 <- mkSizedFIFOF(128);
    FIFOF#(ChannelMessage) saved_p1 <- mkSizedFIFOF(128);

    // ===================== Control =====================
    let sid_a = StreamID { id: 0, compute_type: ComputeType_PMU };
    let sid_b = StreamID { id: 5, compute_type: ComputeType_PMU };

    Reg#(UInt#(32)) gen_ctr_a  <- mkReg(0);
    Reg#(UInt#(32)) recv_ctr_a <- mkReg(0);
    Reg#(UInt#(32)) gen_ctr_b  <- mkReg(0);
    Reg#(UInt#(32)) recv_ctr_b <- mkReg(0);
    Reg#(UInt#(32)) cycle_ctr  <- mkReg(0);

    Reg#(Bool) draining       <- mkReg(False);
    Reg#(Bool) drain_save     <- mkReg(True);
    Reg#(Bool) printer_active <- mkReg(False);

    UInt#(32) num_tiles_a = 8;
    UInt#(32) num_tiles_b = 4;

    // ===================== Configurations =====================
    // Config A: rank-1 Bufferize on the PMU, nothing on MU/CU stages
    let cfg_a = ReconfigurablePMU_3META_COMPUTE_Config {
        pmu1: tagged Valid tagged Tag_Bufferize BufferizeConfig {
            rank: 1,
            data_input_idx:  0,
            token_input_idx: 1,
            token_output_idx: 1,
            data_output_idx: 0,
            storage_limit: 4096,
            prevLocation: tagged Invalid
        },
        mu1: tagged Invalid, mu2: tagged Invalid,
        mu3: tagged Invalid, cu1: tagged Invalid,
        id: sid_a, ready: True,
        targets: replicate(tagged Valid GlobalPortID { sid: sid_a, pid: 0 })
    };

    // Config B: same shape, different stream ID
    let cfg_b = ReconfigurablePMU_3META_COMPUTE_Config {
        pmu1: tagged Valid tagged Tag_Bufferize BufferizeConfig {
            rank: 1,
            data_input_idx:  0,
            token_input_idx: 1,
            token_output_idx: 1,
            data_output_idx: 0,
            storage_limit: 4096,
            prevLocation: tagged Invalid
        },
        mu1: tagged Invalid, mu2: tagged Invalid,
        mu3: tagged Invalid, cu1: tagged Invalid,
        id: sid_b, ready: True,
        targets: replicate(tagged Valid GlobalPortID { sid: sid_b, pid: 0 })
    };

    // ===================== Always-on rules =====================

    rule tick_cycle;
        cycle_ctr <= cycle_ctr + 1;
    endrule

    // ---------- (c) Port 1 handshake: forward request → input, relay response ----------

    rule fwd_p1_request (pmu_unit.public_output_handshakes[1].has_next_request_to_scheduler());
        let rq <- pmu_unit.public_output_handshakes[1].get_next_request_to_scheduler();
        $display("[HSK-P1] Out request: ", fshow(rq));
        if (rq matches tagged Tag_Request .req)
            inputs[1].enq(ChannelMessage {
                body: tagged Tag_Request ChannelMessageRequestType {
                    location: req.location, ctr: req.ctr },
                id: req.request_id, ctr: 0
            });
    endrule

    rule fwd_p1_response (pmu_unit.get_port_responses[1].has_port_response());
        let resp <- pmu_unit.get_port_responses[1].get_port_response();
        $display("[HSK-P1] In response: ", fshow(resp));
        pmu_unit.public_output_handshakes[1].put_response(resp);
    endrule

    // ---------- Port 0 handshake: auto-accept with location (0,0) ----------

    FIFOF#(ResponseChannel) resp_p0 <- mkFIFOF;

    rule fwd_p0_request;
        let rq <- pmu_unit.public_output_handshakes[0].get_next_request_to_scheduler();
        $display("[HSK-P0] Out request: ", fshow(rq));
        if (rq matches tagged Tag_Request .req)
            resp_p0.enq(tagged Tag_Response Response {
                request: req, location: Location { x: 0, y: 0 } });
    endrule

    rule fwd_p0_response;
        resp_p0.deq;
        pmu_unit.public_output_handshakes[0].put_response(resp_p0.first);
    endrule

    // ---------- Token loopback — normal mode ----------

    rule tk_loop_normal (!draining &&& outputs[1].notEmpty);
        let out = outputs[1].first; outputs[1].deq;
        $display("[TK] ", fshow(out.data.body));
        loopback_tmp.enq(out.data);
    endrule

    // ---------- Token loopback — drain mode ----------
    // Tag_Terminate MUST be forwarded so the InputHandshake can
    // transition Preempting → Resuming.

    rule tk_drain_fwd_terminate (draining &&& outputs[1].notEmpty
                                 &&& outputs[1].first.data.body matches tagged Tag_Terminate ._);
        let out = outputs[1].first; outputs[1].deq;
        $display("[DRAIN-TK] Forwarding Tag_Terminate");
        loopback_tmp.enq(out.data);
    endrule

    rule tk_drain_save_inner (draining &&& outputs[1].notEmpty
                              &&& outputs[1].first.data.body matches tagged Tag_Inner ._);
        let out = outputs[1].first; outputs[1].deq;
        if (drain_save) begin
            $display("[DRAIN-TK] Saving Tag_Inner");
            saved_p1.enq(out.data);
        end else
            $display("[DRAIN-TK] Discarding Tag_Inner");
    endrule

    rule tk_drain_save_data (draining &&& outputs[1].notEmpty
                             &&& outputs[1].first.data.body matches tagged Tag_Data ._);
        let out = outputs[1].first; outputs[1].deq;
        if (drain_save) begin
            $display("[DRAIN-TK] Saving Tag_Data");
            saved_p1.enq(out.data);
        end else
            $display("[DRAIN-TK] Discarding Tag_Data");
    endrule

    rule tk_drain_drop_divider (draining &&& outputs[1].notEmpty
                                &&& outputs[1].first.data.body matches tagged Tag_Divider);
        outputs[1].deq;
        $display("[DRAIN-TK] Dropping Tag_Divider");
    endrule

    rule tk_drain_drop_other (draining &&& outputs[1].notEmpty
            &&& !(outputs[1].first.data.body matches tagged Tag_Terminate ._)
            &&& !(outputs[1].first.data.body matches tagged Tag_Inner ._)
            &&& !(outputs[1].first.data.body matches tagged Tag_Data ._)
            &&& !(outputs[1].first.data.body matches tagged Tag_Divider));
        outputs[1].deq;
        $display("[DRAIN-TK] Dropping other: ", fshow(outputs[1].first.data.body));
    endrule

    // Stage 2: loopback staging FIFO → port 1 input
    rule tk_loop_fwd;
        loopback_tmp.deq;
        inputs[1].enq(loopback_tmp.first);
        $display("[TK-FWD] ", fshow(loopback_tmp.first.body));
    endrule

    // ---------- Drain unblock tokens on every port ----------

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule drop_unblock (pmu_unit.unblock_token_out_fifo[i].notEmpty);
            pmu_unit.unblock_token_out_fifo[i].deq;
        endrule
    end

    // ---------- (d) Printer with backpressure (port 0) ----------

    rule printer_bp (printer_active &&& !draining
                     &&& outputs[0].notEmpty &&& (cycle_ctr % 3 == 0));
        let out = outputs[0].first; outputs[0].deq;
        recv_ctr_a <= recv_ctr_a + 1;
        $display("[PRINTER] #%0d: ", recv_ctr_a, fshow(out.data.body));
    endrule

    // ---------- Drain port 0 during reconfiguration ----------

    rule drain_p0 (draining &&& outputs[0].notEmpty);
        let out = outputs[0].first; outputs[0].deq;
        let msg = out.data;
        case (msg.body) matches
            tagged Tag_State .st: begin
                if (drain_save) begin
                    $display("[DRAIN-P0] Saving Tag_State");
                    saved_state_a <= tagged Valid msg;
                end else
                    $display("[DRAIN-P0] Discarding Tag_State");
            end
            tagged Tag_Inner .inner: begin
                if (drain_save) begin
                    $display("[DRAIN-P0] Saving Tag_Inner");
                    saved_p0.enq(msg);
                end else
                    $display("[DRAIN-P0] Discarding Tag_Inner");
            end
            tagged Tag_Data .d: begin
                if (drain_save) begin
                    $display("[DRAIN-P0] Saving Tag_Data");
                    saved_p0.enq(msg);
                end else
                    $display("[DRAIN-P0] Discarding Tag_Data");
            end
            default:
                $display("[DRAIN-P0] Dropping: ", fshow(msg.body));
        endcase
    endrule

    // ---------- Drain unused ports 2 & 3 ----------

    for (Integer i = 2; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule drain_unused (outputs[i].notEmpty);
            outputs[i].deq;
        endrule
    end

    // ===================== Test FSM =====================

    mkAutoFSM(seq

        // ==========================================================
        // Phase 1 — (a)(b) Configure with config A; send dividers
        // ==========================================================
        action
            $display("===== Phase 1: Configure PMU with config A =====");
            let _ <- pmu_unit.reconfigure_me(cfg_a, 0);
        endaction

        action
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
                inputs[i].enq(ChannelMessage {
                    body: tagged Tag_Divider,
                    id: GlobalPortID { sid: sid_a, pid: fromInteger(i) },
                    ctr: 0
                });
            $display("Sent dividers to all inputs");
        endaction

        // Activate port 0 input: Tag_Request moves Paused → Active
        action
            inputs[0].enq(ChannelMessage {
                body: tagged Tag_Request ChannelMessageRequestType {
                    location: Location { x: 0, y: 0 }, ctr: 0 },
                id: GlobalPortID { sid: sid_a, pid: 0 },
                ctr: 0
            });
        endaction

        action
            let resp <- pmu_unit.get_port_responses[0].get_port_response();
            $display("Port 0 active. Response: ", fshow(resp));
        endaction

        // ==========================================================
        // Phase 2 — Store tiles; (d) printer drains with backpressure
        // ==========================================================
        printer_active <= True;

        action $display("===== Phase 2: Store %0d tiles (rank=1) =====", num_tiles_a); endaction

        while (gen_ctr_a < num_tiles_a)
            action
                Tile data = extend(pack(gen_ctr_a));
                StopToken st = (gen_ctr_a + 1 == num_tiles_a) ? 2 : 1;
                inputs[0].enq(ChannelMessage {
                    body: tagged Tag_Data tuple3(tagged Tag_Tile data, st, 0),
                    id: GlobalPortID { sid: sid_a, pid: 0 },
                    ctr: 0
                });
                gen_ctr_a <= gen_ctr_a + 1;
                $display("[GEN-A] Tile %0d (st=%0d)", gen_ctr_a, st);
            endaction

        // Let the printer receive a few tiles before we preempt
        action $display("===== Phase 3: Waiting for printer (backpressure) ====="); endaction

        while (recv_ctr_a < 3) noAction;

        action $display("Printer received %0d tiles so far", recv_ctr_a); endaction

        // ==========================================================
        // Phase 4 — (e) Reconfigure to B; drain config A's state
        // ==========================================================
        action
            $display("===== Phase 4: Reconfigure to config B =====");
            printer_active <= False;
            draining       <= True;
            drain_save     <= True;
            let _ <- pmu_unit.reconfigure_me(cfg_b, 0);
        endaction

        // Port 0 InputHandshake is now Preempting.
        // Send Tag_Terminate so it moves Preempting → Resuming.
        action
            inputs[0].enq(ChannelMessage {
                body: tagged Tag_Terminate ChannelMessageRequestType {
                    location: Location { x: 0, y: 0 }, ctr: 0 },
                id: GlobalPortID { sid: sid_a, pid: 0 },
                ctr: 0
            });
            $display("Sent Tag_Terminate on port 0");
        endaction

        // Port 1: the output handshake emits Tag_Terminate which is
        // forwarded by tk_drain_fwd_terminate → loopback → input.
        // This moves port 1 InputHandshake Preempting → Resuming.
        repeat(40) noAction;

        // Dividers move every InputHandshake Resuming → Paused
        action
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
                inputs[i].enq(ChannelMessage {
                    body: tagged Tag_Divider,
                    id: GlobalPortID { sid: sid_b, pid: fromInteger(i) },
                    ctr: 0
                });
            $display("Sent dividers for config B");
        endaction

        // Wait for the pipeline to flush all old data
        repeat(128) noAction;

        action
            draining <= False;
            $display("Drain complete.");
        endaction

        // ==========================================================
        // Phase 5 — (f) Config B: store fresh data, dequeue all
        // ==========================================================
        action $display("===== Phase 5: Config B — store & dequeue ====="); endaction

        action
            inputs[0].enq(ChannelMessage {
                body: tagged Tag_Request ChannelMessageRequestType {
                    location: Location { x: 0, y: 0 }, ctr: 0 },
                id: GlobalPortID { sid: sid_b, pid: 0 },
                ctr: 0
            });
        endaction

        action
            let resp <- pmu_unit.get_port_responses[0].get_port_response();
            $display("Port 0 active for B. Response: ", fshow(resp));
        endaction

        par
            // Producer
            while (gen_ctr_b < num_tiles_b)
                action
                    Tile data = extend(pack(gen_ctr_b + 100));
                    StopToken st = (gen_ctr_b + 1 == num_tiles_b) ? 2 : 1;
                    inputs[0].enq(ChannelMessage {
                        body: tagged Tag_Data tuple3(tagged Tag_Tile data, st, 0),
                        id: GlobalPortID { sid: sid_b, pid: 0 },
                        ctr: 0
                    });
                    gen_ctr_b <= gen_ctr_b + 1;
                    $display("[GEN-B] Tile %0d", gen_ctr_b);
                endaction

            // Consumer (no backpressure)
            while (recv_ctr_b < num_tiles_b)
                action
                    let out = outputs[0].first; outputs[0].deq;
                    recv_ctr_b <= recv_ctr_b + 1;
                    $display("[RECV-B] #%0d: ", recv_ctr_b, fshow(out.data.body));
                endaction
        endpar

        action $display("Config B done: sent %0d, received %0d", gen_ctr_b, recv_ctr_b); endaction

        // ==========================================================
        // Phase 6 — (g) Reconfigure back to config A, restore state
        // ==========================================================
        action
            $display("===== Phase 6: Reconfigure back to config A =====");
            draining   <= True;
            drain_save <= False;   // discard config B drain data
            let _ <- pmu_unit.reconfigure_me(cfg_a, 0);
        endaction

        // Port 0: Tag_Terminate (Preempting → Resuming)
        action
            inputs[0].enq(ChannelMessage {
                body: tagged Tag_Terminate ChannelMessageRequestType {
                    location: Location { x: 0, y: 0 }, ctr: 0 },
                id: GlobalPortID { sid: sid_b, pid: 0 },
                ctr: 0
            });
            $display("Sent Tag_Terminate on port 0");
        endaction

        // Wait for port 1 Tag_Terminate to propagate via loopback
        repeat(40) noAction;

        // Restore config A state: send Tag_State into port 0
        // (InputHandshake is Resuming, so data passes through)
        if (isValid(saved_state_a))
            action
                inputs[0].enq(fromMaybe(?, saved_state_a));
                saved_state_a <= tagged Invalid;
                $display("[RESTORE] Sent Tag_State on input 0");
            endaction

        // Re-inject preempted Tag_Inner / Tag_Data from port 0
        while (saved_p0.notEmpty)
            action
                inputs[0].enq(saved_p0.first);
                saved_p0.deq;
                $display("[RESTORE] Re-injected p0 data");
            endaction

        // Re-inject preempted tokens from port 1
        while (saved_p1.notEmpty)
            action
                inputs[1].enq(saved_p1.first);
                saved_p1.deq;
                $display("[RESTORE] Re-injected p1 token");
            endaction

        // Dividers finalise all InputHandshakes (Resuming → Paused)
        action
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
                inputs[i].enq(ChannelMessage {
                    body: tagged Tag_Divider,
                    id: GlobalPortID { sid: sid_a, pid: fromInteger(i) },
                    ctr: 0
                });
            $display("Sent dividers for restored config A");
        endaction

        // Wait for apply_state and PMU to resume
        repeat(128) noAction;

        action draining <= False; endaction

        // Activate port 0 for the restored config
        action
            inputs[0].enq(ChannelMessage {
                body: tagged Tag_Request ChannelMessageRequestType {
                    location: Location { x: 0, y: 0 }, ctr: 0 },
                id: GlobalPortID { sid: sid_a, pid: 0 },
                ctr: 0
            });
        endaction

        action
            let resp <- pmu_unit.get_port_responses[0].get_port_response();
            $display("Port 0 active for restored A. Response: ", fshow(resp));
        endaction

        // ==========================================================
        // Phase 7 — (h) Verify remaining config-A data drains
        // ==========================================================
        action $display("===== Phase 7: Verify remaining data ====="); endaction

        printer_active <= True;

        while (recv_ctr_a < num_tiles_a) noAction;

        action
            $display("===== TEST PASSED =====");
            $display("Config A: %0d / %0d tiles received", recv_ctr_a, num_tiles_a);
            $display("Config B: %0d / %0d tiles received", recv_ctr_b, num_tiles_b);
            test_success();
        endaction

    endseq);

endmodule

endpackage
