import SpecialFIFOs::*;
import PMUSpillPort::*;
import PMUTypes::*;
import Connectable::*;
import ReconfigurableMemoryUnit::*;
import Reconfigurable_IO_3META_PMU::*;
import Reconfigurable_Any::*;
import AddressStream::*;
import Configs::*;
import Parameters::*;
import Types::*;
import Vector::*;
import GetPut::*;
import FIFOF::*;
import StmtFSM::*;
import HandshakeTypes::*;
import InterconnectTypes::*;
import CommitIfc::*;

// Native IO-PSG with unchanged 1024-frame SRAM per PMU. Borrow existing
// neighbor pages, block output, verify plateau, then drain all contexts.
(* synthesize *)
module mkIOPrefetchTwoNeighborsTest(Empty);
    let dut <- mkReconfigurableIO_3META_PMU(Location {x:1,y:0}, Location {x:1,y:0}, 4'b1100);
    Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits)) peer_in<-replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits)) peer_out<-replicateM(mkPipelineFIFOF);
    Reg#(Maybe#(GlobalPortID)) peer_id<-mkReg(tagged Invalid);
    let peer<-mkMemoryUnit(peer_in,peer_out,peer_id,0,0,0,unpack(4'b1000));
    mkConnection(dut.spill_port.bfs_out_req_space[2],peer.pmu_in_req_space[3]);
    mkConnection(peer.pmu_out_req_space[3],dut.spill_port.bfs_in_req_space[2]);
    mkConnection(dut.spill_port.bfs_out_rsp_space[2],peer.pmu_in_rsp_space[3]);
    mkConnection(peer.pmu_out_rsp_space[3],dut.spill_port.bfs_in_rsp_space[2]);
    mkConnection(dut.spill_port.bfs_out_dealloc[2],peer.pmu_in_dealloc[3]);
    mkConnection(peer.pmu_out_dealloc[3],dut.spill_port.bfs_in_dealloc[2]);
    mkConnection(dut.spill_port.bfs_out_upd[2],peer.pmu_in_upd[3]);
    mkConnection(peer.pmu_out_upd[3],dut.spill_port.bfs_in_upd[2]);
    mkConnection(dut.spill_port.bfs_out_req_data[2],peer.pmu_in_req_data[3]);
    mkConnection(peer.pmu_out_req_data[3],dut.spill_port.bfs_in_req_data[2]);
    mkConnection(dut.spill_port.bfs_out_accum_ack[2],peer.pmu_in_accum_ack[3]);
    mkConnection(peer.pmu_out_accum_ack[3],dut.spill_port.bfs_in_accum_ack[2]);
    Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits)) peer2_in<-replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits)) peer2_out<-replicateM(mkPipelineFIFOF);
    Reg#(Maybe#(GlobalPortID)) peer2_id<-mkReg(tagged Invalid);
    let peer2<-mkMemoryUnit(peer2_in,peer2_out,peer2_id,2,0,0,unpack(4'b0100));
    mkConnection(dut.spill_port.bfs_out_req_space[3],peer2.pmu_in_req_space[2]);
    mkConnection(peer2.pmu_out_req_space[2],dut.spill_port.bfs_in_req_space[3]);
    mkConnection(dut.spill_port.bfs_out_rsp_space[3],peer2.pmu_in_rsp_space[2]);
    mkConnection(peer2.pmu_out_rsp_space[2],dut.spill_port.bfs_in_rsp_space[3]);
    mkConnection(dut.spill_port.bfs_out_dealloc[3],peer2.pmu_in_dealloc[2]);
    mkConnection(peer2.pmu_out_dealloc[2],dut.spill_port.bfs_in_dealloc[3]);
    mkConnection(dut.spill_port.bfs_out_upd[3],peer2.pmu_in_upd[2]);
    mkConnection(peer2.pmu_out_upd[2],dut.spill_port.bfs_in_upd[3]);
    mkConnection(dut.spill_port.bfs_out_req_data[3],peer2.pmu_in_req_data[2]);
    mkConnection(peer2.pmu_out_req_data[2],dut.spill_port.bfs_in_req_data[3]);
    mkConnection(dut.spill_port.bfs_out_accum_ack[3],peer2.pmu_in_accum_ack[2]);
    mkConnection(peer2.pmu_out_accum_ack[2],dut.spill_port.bfs_in_accum_ack[3]);
    rule route_stores;
        let b<-dut.spill_port.bfs_noc_out.get;
        PMUNocMsg m=unpack(b);
        if(m.hdr.target_x==0) peer.pmu_noc_in.put(b);
        else if(m.hdr.target_x==2) peer2.pmu_noc_in.put(b);
        else $fatal(1,"unexpected neighbor destination");
    endrule
    mkConnection(peer.pmu_noc_out,dut.spill_port.bfs_noc_in);
    mkConnection(peer2.pmu_noc_out,dut.spill_port.bfs_noc_in);
    rule grant_peer;
        peer.offchip_read_credit_grant(True);peer.offchip_write_credit_grant(True);
        peer2.offchip_read_credit_grant(True);peer2.offchip_write_credit_grant(True);
    endrule
    rule reject_offchip;
        if(peer2.offchip_read_credit_wanted || peer2.offchip_write_credit_wanted || peer.offchip_read_credit_wanted || peer.offchip_write_credit_wanted
            || dut.spill_port.offchip_read_credit_wanted || dut.spill_port.offchip_write_credit_wanted)
            $fatal(1,"unexpected off-chip spill/reload");
    endrule
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) use_meta <- mkReg(False);
    Reg#(Bool) response_stalls <- mkReg(False);
    Reg#(Bool) output_stalls <- mkReg(False);
    Reg#(Bool) started <- mkReg(False);
    Reg#(Bool) a_connected <- mkReg(False);
    Reg#(Maybe#(UInt#(32))) a_end <- mkReg(tagged Invalid);
    Reg#(Bool) b_read_before_a_end <- mkReg(False);
    Reg#(Bool) checked_hold <- mkReg(False);
    Vector#(3, Reg#(UInt#(32))) requests <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) received <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) ends <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) first_read <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) last_read <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) first_out <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) last_out <- replicateM(mkReg(0));
    FIFOF#(AddressRequest) memory <- mkSizedFIFOF(4);

    function UInt#(32) lengthFor(UInt#(2) k);
        return k == 0 ? 1024 : (k == 1 ? 4096 : 1024);
    endfunction

    function ReconfigurableIO_3META_PMU_Config configFor(UInt#(2) k);
        PortID input_port = k == 1 ? 3 : (k == 2 ? 1 : 0);
        PortID pmu_port = input_port;
        PortID output_port = zeroExtend(k) + 1;
        AddressStreamCfg c = defaultAddressStreamCfg();
        c.direction = tagged Read {output_idx: input_port};
        c.shape[7] = lengthFor(k); c.stride[7] = 512;
        c.base = (zeroExtend(k) + 1) * 2097152; c.bits_per_beat = 4096;
        BufferizeConfig b = unpack(0);
        b.data_input_idx = pmu_port; b.data_output_idx = k == 1 && use_meta ? 3 : output_port;
        b.token_input_idx = 0; b.token_output_idx = 0;
        b.rank = 1; b.storage_limit = 8192;
        b.passthrough = True;
        b.repeat_cfg = RepeatConfig {count: 1, rank: 1, promotes: False};
        Vector#(NUM_PORTS, Maybe#(TargetLoc)) targets = replicate(tagged Invalid);
        targets[output_port] = tagged Valid TargetLoc {
            gpid: GlobalPortID {sid: StreamID {id: 41 + zeroExtend(k), compute_type: ComputeType_PMU}, pid: zeroExtend(k)},
            location: Location {x: 2 + unpack(zeroExtend(pack(k))), y: 1}};
        return ReconfigurableIO_3META_PMU_Config {
            io1: tagged Valid tagged Tag_AddressStream c,
            pmu1: tagged Valid tagged Tag_Bufferize b,
            // B also changes the metadata pipeline and physical input lane.
            mu1: k == 1 && use_meta ? tagged Valid tagged Tag_RepeatStatic RepeatStaticConfig {
                input_idx: 3, output_idx: 2, num_repeats: 1} : tagged Invalid,
            mu2: tagged Invalid, mu3: tagged Invalid,
            id: StreamID {id: zeroExtend(k), compute_type: ComputeType_IO},
            ready: True, targets: targets,
            placement: tagged Valid Location {x:1,y:0}, order_index: zeroExtend(k)};
    endfunction

    rule tick;
        cycle <= cycle + 1;
        if (cycle == 240000) $fatal(1, "IO double buffer timeout");
    endrule

    rule credits;
        dut.offchip_read_credit_grant(dut.offchip_read_credit_wanted);
        dut.offchip_write_credit_grant(dut.offchip_write_credit_wanted);
        // Input transport is immediately quiescent: isolate local turnover.
        // Output remains independently busy until A's final End is accepted.
        Bool idle = !a_connected || isValid(a_end);
        dut.context_transport_idle(True, idle);
    endrule

    rule watchdog (cycle > 120000); $fatal(1,"neighbor capacity timeout"); endrule
    rule read_memory (started);
        let req <- dut.memory_requests.get;
        UInt#(2) k = truncate((req.address / 2097152) - 1);
        if (req.write || req.bits != 4096 || k > 2
            || req.address != (zeroExtend(k)+1)*2097152 + zeroExtend(requests[k])*512
            || requests[k] >= lengthFor(k))
            $fatal(1, "wrong/duplicate memory request");
        memory.enq(req);
        requests[k] <= requests[k]+1;
        if (requests[k] == 0) first_read[k] <= cycle;
        last_read[k] <= cycle;
        if (k == 1 && !isValid(a_end)) b_read_before_a_end <= True;
        let trace_ticks <- $time;
        $display("DB_READ cycle=%0d config=%0d index=%0d", trace_ticks/10, k, requests[k]);
    endrule
    function Tile pattern(UInt#(64) address);
        Vector#(TDiv#(SizeOf#(Tile),64), Bit#(64)) words = newVector;
        for (Integer i=0; i<valueOf(TDiv#(SizeOf#(Tile),64)); i=i+1)
            words[i] = pack(address) ^ fromInteger((11400714819323198485 * (i+1)) % 18446744073709551616);
        return pack(words);
    endfunction

    rule reply_memory (!response_stalls || cycle % 5 != 1);
        let req = memory.first;
        memory.deq;
        dut.memory_responses.put(pattern(req.address));
        UInt#(2) k = truncate((req.address / 2097152)-1);
        let trace_ticks <- $time;
        $display("MIB_RESPONSE cycle=%0d config=%0d",trace_ticks/10,k);
    endrule

    for (Integer p = 0; p < valueOf(NUM_PORTS); p = p + 1) begin
        FIFOF#(RequestChannel) handshake_requests <- mkFIFOF;
        rule capture_handshake;
            let rq <- dut.public_output_handshakes[p].get_next_request_to_scheduler;
            handshake_requests.enq(rq);
        endrule
        rule reply_handshake;
            let rq = handshake_requests.first;
            handshake_requests.deq;
            if (rq matches tagged Tag_Request .r) begin
                dut.public_output_handshakes[p].put_response(tagged Tag_Response Response {
                    request: r, location: r.target_location});
                if (r.request_id.sid.id == 41) a_connected <= True;
                if (r.request_id.sid.id == 42) begin
                    if (!isValid(a_end) || cycle < fromMaybe(0, a_end))
                        $fatal(1, "B output reconfigured before A transport closed");
                end
            end
        endrule
        rule consume (started && cycle >= 30000 && (!output_stalls || cycle%17>=3));
            let out = dut.sends[p].dataout;
            ChannelMessage cm = unpack(out.data);
            UInt#(2) k = truncate(cm.id.sid.id - 41);
            // Check destination, per-context lane and strict context order.
            if (cm.id.sid.id < 41 || cm.id.sid.id > 43
                || cm.id.sid.compute_type != ComputeType_PMU
                || cm.id.pid != zeroExtend(k) || fromInteger(p) != k+1
                || out.x != 2 + unpack(zeroExtend(pack(k))) || out.y != 1
                || (k > 0 && ends[k-1] != 1) || ends[k] != 0)
                $fatal(1, "mixed SID/target/order or data after End");
            dut.sends[p].ack;
            let trace_ticks <- $time;
            case (cm.body) matches
                tagged Tag_Data {.data, .st, .tst}: begin
                    Tile expected = pattern((UInt#(64)'(zeroExtend(k))+1)*2097152 + zeroExtend(received[k])*512);
                    StopToken expected_st = (received[k]+1 == lengthFor(k) ? 1 : 0) + (k == 1 && use_meta ? 1 : 0);
                    if (data != tagged Tag_Tile expected || st != expected_st || tst != 0
                        || received[k] >= lengthFor(k))
                        $fatal(1, "payload/stop/count mismatch config=%0d index=%0d st=%0d", k, received[k], st);
                    if (received[k] == 0) first_out[k] <= cycle;
                    last_out[k] <= cycle;
                    received[k] <= received[k]+1;
                    $display("DB_OUT cycle=%0d config=%0d index=%0d", trace_ticks/10, k, received[k]);
                end
                tagged Tag_EndToken: begin
                    if (received[k] != lengthFor(k)) $fatal(1, "early End");
                    ends[k] <= ends[k]+1;
                    if (k == 0) a_end <= tagged Valid cycle;
                    $display("DB_END cycle=%0d config=%0d", trace_ticks/10, k);
                end
                default: $fatal(1, "unexpected output message");
            endcase
        endrule
    end

    rule check_blocked_window (cycle == 29000);
        if (dut.is_finished || received[0] != 0 || ends[0] != 0)
            $fatal(1, "premature completion during blocked output");
        if (!b_read_before_a_end || requests[1] == 0 || requests[1] >= 4096)
            $fatal(1, "B did not backpressure at full distributed PMU");
        if (requests[2] != 0) $fatal(1, "third configuration overwrote live bank");
        if(requests[1]!=2048 || cycle-last_read[1]<1000 || memory.notEmpty)
            $fatal(1,"unstable or incorrect full-capacity plateau");
        dut.spill_port.print_pmu_stats;peer.print_stats;peer2.print_stats;
        checked_hold <= True;
        $display("MIB_HOLD cycle=%0d a_reads=%0d b_reads=%0d c_reads=%0d", cycle, requests[0], requests[1], requests[2]);
    endrule

    mkAutoFSM(seq
        action
            let s <- $test$plusargs("meta"); use_meta <= s;
            let l <- $test$plusargs("response-stalls"); response_stalls <= l;
            let o <- $test$plusargs("output-stalls"); output_stalls <= o;
            $display("MIB_WIDTH tile_bits=%0d message_bits=%0d config_bits=%0d physical_frames=1024 lanes=%0d",
                valueOf(SizeOf#(Tile)),valueOf(SizeOf#(ChannelMessage)),
                valueOf(SizeOf#(ReconfigurableIO_3META_PMU_Config)),valueOf(NUM_PORTS));
            if (valueOf(SizeOf#(Tile)) != 4096) $fatal(1,"test requires true 512-byte tiles");
        endaction
        dut.write_config(configFor(0), True);
        dut.write_config(configFor(1), True);
        dut.write_config(configFor(2), True);
        dut.start;
        started <= True;
        await(dut.is_finished);
        action
            if (!checked_hold) $fatal(1, "test completed before hold assertion");
            for (Integer k = 0; k < 3; k = k+1) begin
                if (ends[k] != 1 || received[k] != lengthFor(fromInteger(k))
                    || requests[k] != lengthFor(fromInteger(k)))
                    $fatal(1, "missing output or End at completion");
                $display("MIB_BENCH_COUNTER_INTERVAL config=%0d read_start=%0d read_end=%0d output_start=%0d output_end=%0d",
                    k, first_read[k], last_read[k], first_out[k], last_out[k]);
            end
            $display("PASS IO_PMU_SHARED_STORAGE meta=%0d cycles=%0d overlap=%0d", pack(use_meta), cycle, pack(b_read_before_a_end));
        endaction
        delay(3000);
        dut.spill_port.print_pmu_stats;peer.print_stats;peer2.print_stats;
        $finish(0);
    endseq);
endmodule
