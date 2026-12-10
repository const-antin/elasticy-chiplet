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

// Same physical 1024-frame PMU: A fills it, B must stall and then
// refill freed frames. Three configurations and two pointer wraps.
(* synthesize *)
module mkIOPmuBoundedSharedStorageTest(Empty);
    let dut <- mkReconfigurableIO_3META_PMU(Location {x:1,y:0}, Location {x:0,y:2}, 0);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) three_short <- mkReg(False);
    Reg#(Bool) blocked_context <- mkReg(False);
    Reg#(Bool) small_quota <- mkReg(False);
    Reg#(Bool) linked_prefix <- mkReg(False);
    Reg#(Bool) linked_suffix <- mkReg(False);
    Reg#(Bool) bypass_prefix <- mkReg(False);
    Reg#(Bool) bypass_suffix <- mkReg(False);
    Reg#(Bool) use_meta <- mkReg(False);
    Reg#(Bool) response_stalls <- mkReg(False);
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
        return three_short ? 64 : k == 0 ? (bypass_prefix ? 2 : (linked_prefix ? 32 : (small_quota ? 256 : 1024))) : (k == 1 ? 2048 : 1024);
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
        b.token_input_idx = tagged Invalid; b.token_output_idx = tagged Invalid;
        b.rank = 1; b.storage_limit = 32'h80000000 | ((k == 1 && small_quota) ? 7 : 1024);
        b.passthrough = !((k == 0 && linked_prefix) || (k == 2 && linked_suffix));
        if (!b.passthrough) b.storage_limit = 1024;
        Bool bypass = (k == 0 && bypass_prefix) || (k == 2 && bypass_suffix);
        if (bypass) begin
            input_port = output_port;
            c.direction = tagged Read {output_idx: input_port};
        end
        b.repeat_cfg = RepeatConfig {count: 1, rank: 1, promotes: False};
        Vector#(NUM_PORTS, Maybe#(TargetLoc)) targets = replicate(tagged Invalid);
        targets[output_port] = tagged Valid TargetLoc {
            gpid: GlobalPortID {sid: StreamID {id: 41 + zeroExtend(k), compute_type: ComputeType_PMU}, pid: zeroExtend(k)},
            location: Location {x: 2 + unpack(zeroExtend(pack(k))), y: 1}};
        return ReconfigurableIO_3META_PMU_Config {
            io1: tagged Valid tagged Tag_AddressStream c,
            pmu1: bypass ? tagged Invalid : tagged Valid tagged Tag_Bufferize b,
            // B also changes the metadata pipeline and physical input lane.
            mu1: k == 1 && use_meta ? tagged Valid tagged Tag_RepeatStatic RepeatStaticConfig {
                input_idx: 3, output_idx: 2, num_repeats: 1} : tagged Invalid,
            mu2: tagged Invalid, mu3: tagged Invalid,
            id: StreamID {id: zeroExtend(k), compute_type: ComputeType_IO},
            ready: True, targets: targets,
            placement: tagged Valid Location {x:1,y:0}, order_index: zeroExtend(k) + ((blocked_context && k>0) ? 1 : 0)};
    endfunction

    function ReconfigurableIO_3META_PMU_Config blockedConfig();
        let c=configFor(0);
        c.id=StreamID{id:3,compute_type:ComputeType_IO};
        c.io1=tagged Invalid;c.pmu1=tagged Invalid;
        c.mu1=tagged Valid tagged Tag_Promote PromoteConfig{input_idx:0,output_idx:0,rank:2};
        c.mu2=tagged Invalid;c.mu3=tagged Invalid;
        c.targets=replicate(tagged Invalid);c.ready=False;c.order_index=1;
        return c;
    endfunction

    rule tick;
        cycle <= cycle + 1;
        if (cycle == 50000) $fatal(1, "IO double buffer timeout");
    endrule

    rule credits;
        dut.offchip_read_credit_grant(dut.offchip_read_credit_wanted);
        dut.offchip_write_credit_grant(dut.offchip_write_credit_wanted);
        // Input transport is immediately quiescent: isolate local turnover.
        // Output remains independently busy until A's final End is accepted.
        // The bypass has a shallow output lane. Keep its transport live after
        // accepting its last beat to independently exercise transport retirement.
        Bool idle = !a_connected || (isValid(a_end) &&
            (!bypass_prefix || cycle - fromMaybe(0, a_end) >= 128));
        dut.context_transport_idle(True, idle);
    endrule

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
        rule consume (started && cycle >= 10000);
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

    rule check_blocked_window (cycle == 9000);
        if (dut.is_finished || received[0] != 0 || ends[0] != 0)
            $fatal(1, "premature completion during blocked output");
        if (three_short) begin
            for (Integer i=0; i<3; i=i+1)
                if (requests[i] != 64) $fatal(1, "incomplete three-context prefetch");
        end
        else begin
        if ((!bypass_prefix && (!b_read_before_a_end || requests[1] == 0)) || requests[1] >= 64)
            $fatal(1, "B did not backpressure at full shared PMU");
        if (requests[2] != 0) $fatal(1, "third configuration overwrote live bank");
        end
        if(blocked_context) begin
            // The execution scheduler cannot pass the unrequested context.
            // Nevertheless all three read descriptors must already be loaded.
            if(requests[0]!=64 || requests[1]!=64 || requests[2]!=64)
                $fatal(1,"waiting execution context blocked static read-ahead");
            $display("PASS IO_ASYNC_WAITING_CONTEXT reads=192 output_tiles=0");
            $finish(0);
        end
        checked_hold <= True;
        $display("MIB_HOLD cycle=%0d a_reads=%0d b_reads=%0d c_reads=%0d", cycle, requests[0], requests[1], requests[2]);
    endrule

    mkAutoFSM(seq
        action
            let blocked <- $test$plusargs("blocked-context");blocked_context<=blocked;
            let short_runs <- $test$plusargs("three-short"); three_short <= short_runs || blocked;
            let pre <- $test$plusargs("linked-prefix"); linked_prefix <= pre;
            let post <- $test$plusargs("linked-suffix"); linked_suffix <= post;
            let first_skip <- $test$plusargs("bypass-prefix"); bypass_prefix <= first_skip;
            let skip <- $test$plusargs("bypass-suffix"); bypass_suffix <= skip;
            let q <- $test$plusargs("small-quota"); small_quota <= q || pre || first_skip;
            let s <- $test$plusargs("meta"); use_meta <= s;
            let l <- $test$plusargs("response-stalls"); response_stalls <= l;
            $display("MIB_WIDTH tile_bits=%0d message_bits=%0d config_bits=%0d physical_frames=1024 lanes=%0d",
                valueOf(SizeOf#(Tile)),valueOf(SizeOf#(ChannelMessage)),
                valueOf(SizeOf#(ReconfigurableIO_3META_PMU_Config)),valueOf(NUM_PORTS));
            if (valueOf(SizeOf#(Tile)) != 4096) $fatal(1,"test requires true 512-byte tiles");
        endaction
        dut.write_config(configFor(0), True);
        dut.write_config(configFor(1), True);
        dut.write_config(configFor(2), True);
        if(blocked_context) dut.write_config(blockedConfig(),False);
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
        delay(20);
        $finish(0);
    endseq);
endmodule
