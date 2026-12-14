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

// Regression test for non-prefetched order=0 (network-fed Bufferize) +
// prefetched order=1 (Self IO reader) sharing the same IO_3META_PMU tile.
//
// Scenario:
// - order=0: pure network-fed Bufferize (io1 = Invalid, pmu1 = Bufferize, 960 tiles = 120 sets).
// - order=1: prefetched Self IO reader (length = 512 tiles = 64 sets, full Tile beats).
// - order=1 prefetches ahead into pmu1 while order=0 waits to send its input.
// - order=0 then streams 960 tiles while output drain is held back until >=952 tiles
//   are injected, forcing pmu1 to hit local SRAM pressure (freelist <= 8), tail-drop
//   order=1's prefetched pages, and rewind order=1 without deadlocking or corrupting data.
// - Finally order=0 drains completely and order=1 re-reads its rewound pages and finishes
//   with 100% exact payloads, stop tokens, and EndTokens.
(* synthesize *)
module mkIOPmuNonPrefetchOrder0Test(Empty);
    let dut <- mkReconfigurableIO_3META_PMU(Location {x:1,y:0}, Location {x:0,y:2}, 0);

    UInt#(32) order0Len = 960;
    UInt#(32) order0DrainThresh = 952;
    UInt#(32) order1Len = 512;
    UInt#(64) order1Base = 2097152;

    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) started <- mkReg(False);

    // Order 0 network input state (port 0)
    Reg#(Bool) in0_requested <- mkReg(False);
    Reg#(Bool) in0_connected <- mkReg(False);
    Reg#(UInt#(32)) sent0 <- mkReg(0);
    Reg#(Bool) end0_sent <- mkReg(False);
    Reg#(UInt#(32)) first_in0 <- mkReg(0);

    // Output handshake / completion tracking
    Reg#(Bool) out0_connected <- mkReg(False);
    Reg#(Maybe#(UInt#(32))) out0_end <- mkReg(tagged Invalid);
    Vector#(2, Reg#(UInt#(32))) received <- replicateM(mkReg(0));
    Vector#(2, Reg#(UInt#(32))) ends <- replicateM(mkReg(0));
    Vector#(2, Reg#(UInt#(32))) first_out <- replicateM(mkReg(0));
    Vector#(2, Reg#(UInt#(32))) last_out <- replicateM(mkReg(0));

    // Order 1 off-chip memory model (supports rewind / re-read of dropped tail pages)
    FIFOF#(Tuple2#(AddressRequest, UInt#(32))) memory <- mkSizedFIFOF(256);
    Reg#(UInt#(32)) total_reads1 <- mkReg(0);
    Reg#(UInt#(32)) first_read1 <- mkReg(0);
    Reg#(UInt#(32)) last_read1 <- mkReg(0);
    Reg#(UInt#(64)) max_read_addr1 <- mkReg(0);
    Reg#(Bool) rewind_seen <- mkReg(False);

    GlobalPortID owner0 = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0};

    function Tile pattern0(UInt#(32) idx);
        Vector#(TDiv#(SizeOf#(Tile),64), Bit#(64)) words = newVector;
        for (Integer i = 0; i < valueOf(TDiv#(SizeOf#(Tile),64)); i = i + 1)
            words[i] = (zeroExtend(pack(idx)) ^ 64'hA5A5_5A5A_1234_5678)
                ^ fromInteger((11400714819323198485 * (i + 1)) % 18446744073709551616);
        return pack(words);
    endfunction

    function Tile pattern1(UInt#(64) address);
        Vector#(TDiv#(SizeOf#(Tile),64), Bit#(64)) words = newVector;
        for (Integer i = 0; i < valueOf(TDiv#(SizeOf#(Tile),64)); i = i + 1)
            words[i] = pack(address) ^ fromInteger((11400714819323198485 * (i + 1)) % 18446744073709551616);
        return pack(words);
    endfunction

    function ReconfigurableIO_3META_PMU_Config config0();
        BufferizeConfig b = unpack(0);
        b.data_input_idx = 0;
        b.data_output_idx = 1;
        b.token_input_idx = tagged Invalid;
        b.token_output_idx = tagged Invalid;
        b.rank = 1;
        b.storage_limit = 1024;
        b.passthrough = True;
        b.repeat_cfg = RepeatConfig {count: 1, rank: 1, promotes: False};
        Vector#(NUM_PORTS, Maybe#(TargetLoc)) targets = replicate(tagged Invalid);
        targets[1] = tagged Valid TargetLoc {
            gpid: GlobalPortID {sid: StreamID {id: 41, compute_type: ComputeType_PMU}, pid: 0},
            location: Location {x: 2, y: 1}};
        return ReconfigurableIO_3META_PMU_Config {
            io1: tagged Invalid,
            pmu1: tagged Valid tagged Tag_Bufferize b,
            mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
            id: StreamID {id: 0, compute_type: ComputeType_IO},
            ready: True, targets: targets,
            placement: tagged Valid Location {x:1,y:0}, order_index: 0};
    endfunction

    function ReconfigurableIO_3META_PMU_Config config1();
        AddressStreamCfg c = defaultAddressStreamCfg();
        c.direction = tagged Read {output_idx: 2};
        c.shape[7] = order1Len;
        c.stride[7] = 512;
        c.start = tagged Self;
        c.base = order1Base;
        c.bits_per_beat = fromInteger(valueOf(SizeOf#(Tile)));
        BufferizeConfig b = unpack(0);
        b.data_input_idx = 2;
        b.data_output_idx = 2;
        b.token_input_idx = tagged Invalid;
        b.token_output_idx = tagged Invalid;
        b.rank = 1;
        b.storage_limit = 32'h80000000 | 1024;
        b.passthrough = True;
        b.repeat_cfg = RepeatConfig {count: 1, rank: 1, promotes: False};
        Vector#(NUM_PORTS, Maybe#(TargetLoc)) targets = replicate(tagged Invalid);
        targets[2] = tagged Valid TargetLoc {
            gpid: GlobalPortID {sid: StreamID {id: 42, compute_type: ComputeType_PMU}, pid: 1},
            location: Location {x: 3, y: 1}};
        return ReconfigurableIO_3META_PMU_Config {
            io1: tagged Valid tagged Tag_AddressStream c,
            pmu1: tagged Valid tagged Tag_Bufferize b,
            mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
            id: StreamID {id: 1, compute_type: ComputeType_IO},
            ready: True, targets: targets,
            placement: tagged Valid Location {x:1,y:0}, order_index: 1};
    endfunction

    rule tick;
        cycle <= cycle + 1;
    endrule

    rule timeout (cycle == 40000);
        $fatal(1, "Non-prefetch order=0 timeout sent0=%0d end0_sent=%0d reads1=%0d rec0=%0d rec1=%0d ends=%0d,%0d rewind=%0d",
            sent0, end0_sent, total_reads1, received[0], received[1], ends[0], ends[1], rewind_seen);
    endrule

    rule credits;
        dut.offchip_read_credit_grant(dut.offchip_read_credit_wanted);
        dut.offchip_write_credit_grant(dut.offchip_write_credit_wanted);
        Bool idle = !out0_connected || isValid(out0_end);
        dut.context_transport_idle(True, idle);
    endrule

    // Wait until order=1 has prefetched well ahead into pmu1 before connecting order=0.
    rule request_in0 (started && !in0_requested && (total_reads1 >= 256 || cycle >= 600));
        dut.scheduler_requests[0].put(tagged Tag_Request RequestType {
            request_id: owner0, location: Location {x:0,y:0}, ctr: 0,
            requester_port: 0, target_location: Location {x:1,y:0}});
        in0_requested <= True;
    endrule

    rule response_in0;
        let r <- dut.get_port_responses[0].get_port_response;
        if (r matches tagged Tag_Response .rsp) begin
            if (rsp.request.request_id != owner0) $fatal(1, "order=0 input owner mismatch");
            in0_connected <= True;
        end else $fatal(1, "order=0 input handshake rejected");
    endrule

    rule offer_in0 (in0_connected && !end0_sent);
        ChannelMessage cm = ChannelMessage {id: owner0, body: tagged Tag_EndToken};
        if (sent0 < order0Len) begin
            StopToken st = (sent0 + 1 == order0Len) ? 1 : 0;
            cm.body = tagged Tag_Data tuple3(tagged Tag_Tile pattern0(sent0), st, 0);
        end
        dut.recvs[0].datain(pack(cm));
    endrule

    rule accept_in0 (in0_connected && !end0_sent && dut.recvs[0].accept);
        if (sent0 < order0Len) begin
            if (sent0 == 0) first_in0 <= cycle;
            sent0 <= sent0 + 1;
        end else begin
            end0_sent <= True;
            in0_connected <= False;
        end
    endrule

    rule read_memory (started);
        let req <- dut.memory_requests.get;
        UInt#(64) limit = order1Base + zeroExtend(order1Len) * 512;
        if (req.write || req.bits != fromInteger(valueOf(SizeOf#(Tile)))
            || req.address < order1Base || req.address >= limit
            || ((req.address - order1Base) % 512) != 0)
            $fatal(1, "invalid memory request addr=%0d bits=%0d write=%0d", req.address, req.bits, req.write);
        if (total_reads1 == 0) first_read1 <= cycle;
        if (total_reads1 > 0 && req.address <= max_read_addr1) rewind_seen <= True;
        if (req.address > max_read_addr1) max_read_addr1 <= req.address;
        last_read1 <= cycle;
        total_reads1 <= total_reads1 + 1;
        memory.enq(tuple2(req, cycle + 20));
    endrule

    rule reply_memory (tpl_2(memory.first) <= cycle);
        let req = tpl_1(memory.first);
        memory.deq;
        dut.memory_responses.put(pattern1(req.address));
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
                if (r.request_id.sid.id == 41) out0_connected <= True;
            end
        endrule

        // Delay order=0 output drain (port 1) until >=952 tiles have been injected so
        // order=0 must allocate >100 local sets and collide with order=1's prefetched pages.
        Bool allow_drain = (p != 1) || (sent0 >= order0DrainThresh);
        rule consume (started && allow_drain);
            let out = dut.sends[p].dataout;
            ChannelMessage cm = unpack(out.data);
            UInt#(2) k = truncate(cm.id.sid.id - 41);
            if (cm.id.sid.id < 41 || cm.id.sid.id > 42
                || cm.id.sid.compute_type != ComputeType_PMU
                || cm.id.pid != zeroExtend(k) || fromInteger(p) != k + 1
                || out.x != 2 + unpack(zeroExtend(pack(k))) || out.y != 1
                || (k == 1 && ends[0] != 1) || ends[k] != 0)
                $fatal(1, "mixed SID/target/order or data after End p=%0d sid=%0d", p, cm.id.sid.id);
            dut.sends[p].ack;
            case (cm.body) matches
                tagged Tag_Data {.data, .st, .tst}: begin
                    UInt#(32) expLen = (k == 0) ? order0Len : order1Len;
                    Tile expected = (k == 0)
                        ? pattern0(received[0])
                        : pattern1(order1Base + zeroExtend(received[1]) * 512);
                    StopToken expected_st = (received[k] + 1 == expLen) ? 1 : 0;
                    if (data != tagged Tag_Tile expected || st != expected_st || tst != 0
                        || received[k] >= expLen)
                        $fatal(1, "payload/stop/count mismatch config=%0d index=%0d st=%0d exp=%0d",
                            k, received[k], st, expected_st);
                    if (received[k] == 0) first_out[k] <= cycle;
                    last_out[k] <= cycle;
                    received[k] <= received[k] + 1;
                end
                tagged Tag_EndToken: begin
                    UInt#(32) expLen = (k == 0) ? order0Len : order1Len;
                    if (received[k] != expLen) $fatal(1, "early End config=%0d rec=%0d exp=%0d", k, received[k], expLen);
                    ends[k] <= ends[k] + 1;
                    if (k == 0) out0_end <= tagged Valid cycle;
                end
                default: $fatal(1, "unexpected output message");
            endcase
        endrule
    end

    mkAutoFSM(seq
        dut.write_config(config0(), True);
        dut.write_config(config1(), True);
        dut.start;
        started <= True;
        await(dut.is_finished);
        action
            if (!end0_sent || sent0 != order0Len)
                $fatal(1, "order=0 input did not complete sent0=%0d end0_sent=%0d", sent0, end0_sent);
            if (ends[0] != 1 || received[0] != order0Len || ends[1] != 1 || received[1] != order1Len)
                $fatal(1, "incomplete outputs rec0=%0d end0=%0d rec1=%0d end1=%0d",
                    received[0], ends[0], received[1], ends[1]);
            if (!(first_read1 < first_in0))
                $fatal(1, "order=1 did not prefetch ahead before order=0 input started (read1=%0d in0=%0d)",
                    first_read1, first_in0);
            if (!rewind_seen || total_reads1 <= order1Len)
                $fatal(1, "expected order=1 tail-drop and rewind under order=0 SRAM pressure (reads1=%0d rewind=%0d)",
                    total_reads1, rewind_seen);
            $display("NON_PREFETCH_INTERVAL order0 in_start=%0d out_start=%0d out_end=%0d order1 read_start=%0d read_end=%0d reads=%0d out_start=%0d out_end=%0d",
                first_in0, first_out[0], last_out[0], first_read1, last_read1, total_reads1, first_out[1], last_out[1]);
            $display("PASS IO_PMU_NON_PREFETCH_ORDER0 cycles=%0d order0_tiles=%0d order1_tiles=%0d order1_reads=%0d rewind_seen=%0d",
                cycle, received[0], received[1], total_reads1, pack(rewind_seen));
        endaction
        delay(20);
        $finish(0);
    endseq);
endmodule
