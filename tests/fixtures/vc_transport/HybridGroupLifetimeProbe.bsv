import Types::*;
import Parameters::*;
import Vector::*;
import Configs::*;
import Reconfigurable_Any::*;
import Reconfigurable_COMPUTE_DIRECT::*;
import HandshakeTypes::*;
import GetPut::*;
import CommitIfc::*;
import FIFOF::*;

function ReconfigurableCOMPUTE_DIRECT_Config counter_config(UInt#(16) stream);
    return ReconfigurableCOMPUTE_DIRECT_Config {
        cu1: tagged Invalid, cu2: tagged Invalid,
        mu1: tagged Valid tagged Tag_Counter CounterConfig {
            input_idx: tagged Invalid, output_idx: 0, max: 1 },
        id: StreamID { id: truncate(stream), compute_type: ComputeType_CU },
        ready: True, targets: replicate(tagged Invalid),
        placement: tagged Valid Location { x: 1, y: 1 }, order_index: 0 };
endfunction

// Real Counter retirement + real scheduler with two ready configurations.
// Removing detect_done/apply/is_finished lifetime guards releases too early.
(* synthesize *)
module mkHybridGroupLifetimeProbe(Empty);
    let dut <- mkReconfigurableCOMPUTE_DIRECT(Location { x: 1, y: 1 });
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(UInt#(8)) applied <- mkReg(0);
    Reg#(Bool) saw_finished <- mkReg(False);
    rule tick;
        cycle <= cycle + 1;
    endrule
    rule verdict (cycle == 260);
        if (applied != 2 || !saw_finished) begin
            $display("FAIL group progress applied=%0d finished=%0d", applied, saw_finished);
            $finish(1);
        end
        $display("PASS mkHybridGroupLifetimeProbe"); $finish(0);
    endrule
    rule config0 (cycle == 0); dut.write_config(counter_config(0), True); endrule
    rule config1 (cycle == 1); dut.write_config(counter_config(1), True); endrule
    rule start (cycle == 2); dut.start(); endrule
`ifndef LIFETIME_BASELINE
    rule drive;
        // Enqueue configs and start while transport is busy; only applying
        // the selected config needs idle. First config may apply at cycle 3.
        dut.transport_idle(cycle >= 3 &&
            (applied == 0 || (cycle >= 120 && applied == 1) || cycle >= 220));
    endrule
`endif
    rule observe_applied (dut.reconfig_applied());
        applied <= applied + 1;
        $display("APPLIED %0d at cycle %0d", applied + 1, cycle);
        if (applied == 1 && cycle < 120) begin
            $display("FAIL group reused before transport cleanup"); $finish(1);
        end
    endrule
    rule observe_finished (applied != 0 && dut.is_finished());
        saw_finished <= True;
        if (cycle < 220) begin
            $display("FAIL group finished before transport cleanup"); $finish(1);
        end
    endrule
endmodule

// Port 3's ordinary FIFO is filled by unmatched payload. A control request
// entering on port 3 targets handshake port 1 and must still wake its config.
(* synthesize *)
module mkHybridGroupControlProbe(Empty);
    Location here = Location { x: 1, y: 1 };
    let dut <- mkReconfigurableCOMPUTE_DIRECT(here);
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(UInt#(8)) accepted <- mkReg(0);
    Reg#(Bool) blocked <- mkReg(False);
    Reg#(Bool) sent <- mkReg(False);
    Reg#(Bool) applied <- mkReg(False);
    Reg#(Bool) responded <- mkReg(False);
    FIFOF#(ChannelMessageBits) ordinary <- mkSizedFIFOF(8);
    RequestType request = RequestType {
        request_id: GlobalPortID { sid: StreamID { id: 7, compute_type: ComputeType_CU }, pid: 1 },
        location: Location { x: 3, y: 2 }, requester_port: 2, ctr: 39,
        target_location: here };
    rule tick;
        cycle <= cycle + 1;
    endrule
    rule verdict (cycle == 200);
        if (!blocked || accepted == 0 || !applied || !responded) begin
            $display("FAIL control bypass blocked=%0d accepted=%0d applied=%0d responded=%0d",
                blocked, accepted, applied, responded);
            $finish(1);
        end
        $display("PASS mkHybridGroupControlProbe"); $finish(0);
    endrule
    rule configure (cycle == 0);
        let cfg = counter_config(7);
        cfg.ready = False;
        cfg.mu1 = tagged Valid tagged Tag_Counter CounterConfig {
            input_idx: tagged Valid 1, output_idx: 1, max: 1 };
        dut.write_config(cfg, False);
    endrule
    rule start (cycle == 1); dut.start(); endrule
`ifndef LIFETIME_BASELINE
    rule drive; dut.transport_idle(True); endrule
`endif
    rule fill_unrelated (cycle >= 5 && cycle < 8);
        ordinary.enq(pack(ChannelMessage {
            id: GlobalPortID { sid: StreamID { id: 9, compute_type: ComputeType_CU }, pid: 3 },
            body: tagged Tag_EndToken }));
    endrule
    rule present_ordinary;
        dut.recvs[3].datain(ordinary.first);
    endrule
    rule accept_ordinary (ordinary.notEmpty && dut.recvs[3].accept());
        ordinary.deq;
        accepted <= accepted + 1;
    endrule
    rule observe_fill (cycle == 20 && ordinary.notEmpty && !dut.recvs[3].accept());
        blocked <= True;
    endrule
    rule request_control (cycle >= 40 && !sent);
`ifdef LIFETIME_BASELINE
        ordinary.enq(pack(ChannelMessage {
            id: request.request_id,
            body: tagged Tag_Request ChannelMessageRequestType {
                location: request.location, ctr: request.ctr,
                requester_port: request.requester_port,
                target_location: request.target_location } }));
        sent <= True;
`else
        dut.scheduler_requests[3].put(tagged Tag_Request request);
        sent <= True;
`endif
    endrule
    rule observe_apply (dut.reconfig_applied()); applied <= True; endrule
    rule response;
        let reply <- dut.get_port_responses[1].get_port_response();
        case (reply) matches
            tagged Tag_Response .r: begin
                if (r.request != request || r.location != here || !blocked) begin
                    $display("FAIL control identity or missing stalled ingress"); $finish(1);
                end
                responded <= True;
            end
            default: begin $display("FAIL control wrong response"); $finish(1); end
        endcase
    endrule
endmodule
