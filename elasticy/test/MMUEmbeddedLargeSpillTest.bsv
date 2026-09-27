package MMUEmbeddedLargeSpillTest;
import Vector::*;
import FIFOF::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import PMUSpillPort::*;
import Configs::*;
import GetPut::*;
import StmtFSM::*;
import Connectable::*;
import CommitIfc::*;
import InterconnectTypes::*;
import HandshakeTypes::*;
import Reconfigurable_Any::*;
import Reconfigurable_MATMUL_2BUF_1BUF::*;

// One 2304-tile unit exceeds borrower+lender local capacity. The first
// embedded PMU stores/reads it, the second hosts loans, and the third bypasses.
// No new bandwidth: grants exercise the existing fallback interface directly.
(* synthesize *)
module mkMMUEmbeddedLargeSpillTest(Empty);
    Vector#(3, Location) locations = newVector;
    locations[0] = Location { x: 0, y: 0 };
    locations[1] = Location { x: 1, y: 0 };
    locations[2] = Location { x: 2, y: 0 };
    Vector#(3, Bit#(4)) flags = newVector;
    Vector#(4, Bool) east = replicate(False); east[3] = True;
    Vector#(4, Bool) west = replicate(False); west[2] = True;
    flags[0] = pack(east); flags[1] = pack(west); flags[2] = 0;
    let mmu <- mkReconfigurableMATMUL_2BUF_1BUF_WithNeighbors(
        Location { x: 0, y: 0 }, locations, flags);
    let borrower = mmu.spill_ports[0]; let lender = mmu.spill_ports[1];
    mkConnection(borrower.bfs_out_req_space[3], lender.bfs_in_req_space[2]);
    mkConnection(lender.bfs_out_rsp_space[2], borrower.bfs_in_rsp_space[3]);
    mkConnection(lender.bfs_out_req_space[2], borrower.bfs_in_req_space[3]);
    mkConnection(borrower.bfs_out_rsp_space[3], lender.bfs_in_rsp_space[2]);
    mkConnection(borrower.bfs_out_dealloc[3], lender.bfs_in_dealloc[2]);
    mkConnection(lender.bfs_out_dealloc[2], borrower.bfs_in_dealloc[3]);
    mkConnection(borrower.bfs_out_upd[3], lender.bfs_in_upd[2]);
    mkConnection(lender.bfs_out_upd[2], borrower.bfs_in_upd[3]);
    mkConnection(borrower.bfs_out_req_data[3], lender.bfs_in_req_data[2]);
    mkConnection(lender.bfs_out_req_data[2], borrower.bfs_in_req_data[3]);
    Reg#(UInt#(32)) remote_writes <- mkReg(0);
    Reg#(UInt#(32)) remote_reads <- mkReg(0);
    rule borrower_noc;
        let bits <- borrower.bfs_noc_out.get;
        lender.bfs_noc_in.put(bits);
        PMUNocMsg message = unpack(bits);
        if (message.operation == NocData && !message.is_load)
            remote_writes <= remote_writes + 1;
    endrule
    rule lender_noc;
        let bits <- lender.bfs_noc_out.get;
        borrower.bfs_noc_in.put(bits);
        PMUNocMsg message = unpack(bits);
        if (message.operation == NocData && message.is_load)
            remote_reads <= remote_reads + 1;
    endrule
    rule borrower_neighbor;
        let packet = borrower.neighbor_out.dataout;
        lender.neighbor_in.datain(packet.data);
    endrule
    rule borrower_neighbor_ack(lender.neighbor_in.accept); borrower.neighbor_out.ack; endrule
    rule lender_neighbor;
        let packet = lender.neighbor_out.dataout;
        borrower.neighbor_in.datain(packet.data);
    endrule
    rule lender_neighbor_ack(borrower.neighbor_in.accept); lender.neighbor_out.ack; endrule
    rule credits;
        for (Integer i = 0; i < 3; i = i + 1) begin
            mmu.spill_ports[i].offchip_read_credit_grant(True);
            mmu.spill_ports[i].offchip_write_credit_grant(True);
        end
    endrule
    StreamID sid = StreamID { id: 7, compute_type: ComputeType_MMU };
    GlobalPortID gid = GlobalPortID { sid: sid, pid: 0 };
    Location sink = Location { x: 1, y: 1 };
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(Bool) feeding <- mkReg(False);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(Bool) source_end <- mkReg(False);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(Bool) output_end <- mkReg(False);
    rule tick; cycle <= cycle + 1; endrule
    rule watchdog(cycle > 1000000);
        $fatal(1, "FAIL embedded large spill timeout sent=%0d received=%0d remote=%0d", sent, received, remote_writes);
    endrule
    rule configuration(mmu.reconfig_applied);
        configured <= True;
        $display("ENDPOINT_CONFIG_APPLIED");
    endrule
    rule activate_source(mmu.get_port_responses[0].has_port_response);
        let response <- mmu.get_port_responses[0].get_port_response;
        if (response matches tagged Tag_Response .r) feeding <= True;
        else $fatal(1, "FAIL embedded large spill source rejected");
    endrule
    FIFOF#(RequestType) output_requests <- mkFIFOF;
    rule output_request(mmu.public_output_handshakes[0].has_next_request_to_scheduler);
        let request <- mmu.public_output_handshakes[0].get_next_request_to_scheduler;
        if (request matches tagged Tag_Request .r) output_requests.enq(r);
    endrule
    rule output_response;
        mmu.public_output_handshakes[0].put_response(tagged Tag_Response Response {
            request: output_requests.first, location: sink });
        output_requests.deq;
    endrule
    rule source(feeding && !source_end);
        ChannelMessage cm = ChannelMessage { id: gid, body: tagged Tag_EndToken };
        if (sent < 2304)
            cm.body = tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(sent)), sent == 2303 ? 1 : 0, 0);
        mmu.recvs[0].datain(pack(cm));
    endrule
    rule source_ack(feeding && !source_end && mmu.recvs[0].accept);
        if (sent < 2304) sent <= sent + 1;
        else source_end <= True;
    endrule
    rule consume;
        let packet = mmu.sends[0].dataout;
        ChannelMessage cm = unpack(packet.data);
        mmu.sends[0].ack;
        if (cm.body matches tagged Tag_Data {.data, .st, .tst} &&& data matches tagged Tag_Tile .tile) begin
            if (tile != zeroExtend(pack(received)) || received >= 2304 || output_end
                || st != (received == 2303 ? 1 : 0) || tst != 0)
                $fatal(1, "FAIL embedded large spill payload/boundary index=%0d", received);
            received <= received + 1;
        end else if (cm.body matches tagged Tag_EndToken) begin
            if (received != 2304 || output_end) $fatal(1, "FAIL embedded large spill End count");
            output_end <= True;
        end else $fatal(1, "FAIL embedded large spill unexpected output");
    endrule
    mkAutoFSM(seq
        action
            ReconfigurableMATMUL_2BUF_1BUF_Config cfg = unpack(0);
            BufferizeConfig buffer = unpack(0);
            buffer.rank = 1; buffer.data_input_idx = 0; buffer.data_output_idx = 0;
            buffer.token_input_idx = 0; buffer.token_output_idx = 0;
            buffer.storage_limit = 1; buffer.size_hint = 2304;
            buffer.repeat_cfg = RepeatConfig { count: 1, rank: 1, promotes: False };
            cfg.pmu1 = tagged Valid (tagged Tag_Bufferize buffer);
            cfg.id = sid; cfg.ready = True;
            cfg.placement = tagged Valid Location { x: 0, y: 0 };
            cfg.targets[0] = tagged Valid TargetLoc { location: sink, gpid: gid };
            mmu.write_config(cfg, True);
        endaction
        mmu.start();
        await(configured);
        mmu.scheduler_requests[0].put(tagged Tag_Request RequestType {
            request_id: gid, location: sink, ctr: 0, requester_port: 0,
            target_location: Location { x: 0, y: 0 } });
        await(output_end && source_end);
        delay(300);
        action
            if (remote_writes == 0 || remote_reads == 0) $fatal(1, "FAIL embedded large spill never used neighbor NoC");
            borrower.print_pmu_stats(); lender.print_pmu_stats();
            $display("PASS embedded 2304 tile spill payload/stop/End neighbor_stores=%0d neighbor_reads=%0d", remote_writes, remote_reads);
            $finish(0);
        endaction
    endseq);
endmodule
endpackage
