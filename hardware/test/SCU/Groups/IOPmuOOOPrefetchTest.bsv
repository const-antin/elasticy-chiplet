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

// Verifies both rules of OOO prefetching in the real IO+PMU group:
// (a) When indexes are known (+no-delay), prefetching stays strictly in-order (A -> B -> C).
// (b) When B (RandomAddressReader / IndexedPulse) waits for its index, C (LinearAddressReader / Self)
//     prefetches ahead into PMU write-side, B preempts C as soon as B's index arrives,
//     C resumes after B, and output remains 100% in-order (A -> B -> C).
(* synthesize *)
module mkIOPmuOOOPrefetchTest(Empty);
    let dut <- mkReconfigurableIO_3META_PMU(Location {x:1,y:0}, Location {x:0,y:2}, 0);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) no_delay <- mkReg(False);
    Reg#(Bool) started <- mkReg(False);
    Reg#(Bool) a_connected <- mkReg(False);
    Reg#(Maybe#(UInt#(32))) a_end <- mkReg(tagged Invalid);
    Vector#(3, Reg#(UInt#(32))) requests <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) received <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) ends <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) first_read <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) last_read <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) first_out <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) last_out <- replicateM(mkReg(0));
    FIFOF#(Tuple2#(AddressRequest, UInt#(32))) memory <- mkSizedFIFOF(256);

    function UInt#(32) lengthFor(UInt#(2) k);
        return k == 0 ? 512 : (k == 1 ? 512 : 1024);
    endfunction

    function ReconfigurableIO_3META_PMU_Config configFor(UInt#(2) k);
        PortID input_port = k == 1 ? 3 : (k == 2 ? 1 : 0);
        PortID pmu_port = input_port;
        PortID output_port = zeroExtend(k) + 1;
        AddressStreamCfg c = defaultAddressStreamCfg();
        c.direction = tagged Read {output_idx: input_port};
        c.shape[7] = lengthFor(k);
        c.stride[7] = 512;
        if (k == 1 && !no_delay)
            c.start = tagged IndexedPulse{input_idx:2, scale:zeroExtend(lengthFor(k))*512, trigger_rank:0};
        else
            c.start = tagged Self;
        c.base = (zeroExtend(k) + 1) * 2097152;
        c.bits_per_beat = fromInteger(valueOf(SizeOf#(Tile)));
        BufferizeConfig b = unpack(0);
        b.data_input_idx = pmu_port;
        b.data_output_idx = output_port;
        b.token_input_idx = 0;
        b.token_output_idx = 0;
        b.rank = 1;
        b.storage_limit = 32'h80000000 | 1024;
        b.passthrough = True;
        b.repeat_cfg = RepeatConfig {count: 1, rank: 1, promotes: False};
        Vector#(NUM_PORTS, Maybe#(TargetLoc)) targets = replicate(tagged Invalid);
        targets[output_port] = tagged Valid TargetLoc {
            gpid: GlobalPortID {sid: StreamID {id: 41 + zeroExtend(k), compute_type: ComputeType_PMU}, pid: zeroExtend(k)},
            location: Location {x: 2 + unpack(zeroExtend(pack(k))), y: 1}};
        return ReconfigurableIO_3META_PMU_Config {
            io1: tagged Valid tagged Tag_AddressStream c,
            pmu1: tagged Valid tagged Tag_Bufferize b,
            mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
            id: StreamID {id: zeroExtend(k), compute_type: ComputeType_IO},
            ready: True, targets: targets,
            placement: tagged Valid Location {x:1,y:0}, order_index: zeroExtend(k)};
    endfunction

    rule tick;
        cycle <= cycle + 1;
        if (cycle == 30000) $fatal(1, "OOO prefetch timeout");
    endrule

    rule credits;
        dut.offchip_read_credit_grant(dut.offchip_read_credit_wanted);
        dut.offchip_write_credit_grant(dut.offchip_write_credit_wanted);
        Bool idle = !a_connected || isValid(a_end);
        dut.context_transport_idle(True, idle);
    endrule

    // Only Config B (order=1, IndexedPulse) needs a trigger on port 2.
    Reg#(UInt#(2)) trigger_index <- mkReg(0);
    Reg#(Bool) trigger_requested <- mkReg(False);
    Reg#(Bool) trigger_connected <- mkReg(False);
    GlobalPortID bOwner = GlobalPortID{sid:StreamID{id:1, compute_type:ComputeType_IO}, pid:2};
    UInt#(32) bTriggerCycle = no_delay ? 0 : 1200;

    rule trigger_request(started && !no_delay && cycle >= bTriggerCycle && !trigger_requested);
        dut.scheduler_requests[2].put(tagged Tag_Request RequestType{
            request_id:bOwner, location:Location{x:0,y:0}, ctr:0,
            requester_port:2, target_location:Location{x:1,y:0}});
        trigger_requested <= True;
    endrule
    rule trigger_response;
        let r <- dut.get_port_responses[2].get_port_response;
        if (r matches tagged Tag_Response .rsp) begin
            if (rsp.request.request_id != bOwner) $fatal(1, "B trigger owner mismatch");
            trigger_connected <= True;
        end else $fatal(1, "B trigger rejected");
    endrule
    rule trigger_offer(trigger_connected);
        ChannelMessage cm = ChannelMessage{id:bOwner, body:tagged Tag_EndToken};
        if (trigger_index == 0)
            cm.body = tagged Tag_Data tuple3(tagged Tag_Tile 0, 1, 0);
        dut.recvs[2].datain(pack(cm));
    endrule
    rule trigger_accept(trigger_connected && dut.recvs[2].accept);
        if (trigger_index == 1) begin
            trigger_connected <= False;
        end else trigger_index <= trigger_index + 1;
    endrule

    rule read_memory (started);
        let req <- dut.memory_requests.get;
        UInt#(2) k = truncate((req.address / 2097152) - 1);
        if (req.write || req.bits != fromInteger(valueOf(SizeOf#(Tile))) || k > 2
            || req.address != (zeroExtend(k)+1)*2097152 + zeroExtend(requests[k])*512
            || requests[k] >= lengthFor(k))
            $fatal(1, "wrong/duplicate memory request k=%0d req=%0d", k, requests[k]);
        memory.enq(tuple2(req, cycle + 40));
        requests[k] <= requests[k] + 1;
        if (requests[k] == 0) first_read[k] <= cycle;
        last_read[k] <= cycle;
        let trace_ticks <- $time;
        $display("DB_READ cycle=%0d config=%0d index=%0d", trace_ticks/10, k, requests[k]);
    endrule

    function Tile pattern(UInt#(64) address);
        Vector#(TDiv#(SizeOf#(Tile),64), Bit#(64)) words = newVector;
        for (Integer i=0; i<valueOf(TDiv#(SizeOf#(Tile),64)); i=i+1)
            words[i] = pack(address) ^ fromInteger((11400714819323198485 * (i+1)) % 18446744073709551616);
        return pack(words);
    endfunction

    rule reply_memory (tpl_2(memory.first) <= cycle);
        let req = tpl_1(memory.first);
        memory.deq;
        dut.memory_responses.put(pattern(req.address));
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
            end
        endrule
        rule consume (started);
            let out = dut.sends[p].dataout;
            ChannelMessage cm = unpack(out.data);
            UInt#(2) k = truncate(cm.id.sid.id - 41);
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
                    StopToken expected_st = (received[k]+1 == lengthFor(k) ? ((k == 1 && !no_delay) ? 2 : 1) : 0);
                    if (data != tagged Tag_Tile expected || st != expected_st || tst != 0
                        || received[k] >= lengthFor(k))
                        $fatal(1, "payload/stop/count mismatch config=%0d index=%0d st=%0d exp=%0d", k, received[k], st, expected_st);
                    if (received[k] == 0) first_out[k] <= cycle;
                    last_out[k] <= cycle;
                    received[k] <= received[k] + 1;
                    $display("DB_OUT cycle=%0d config=%0d index=%0d", trace_ticks/10, k, received[k]);
                end
                tagged Tag_EndToken: begin
                    if (received[k] != lengthFor(k)) $fatal(1, "early End");
                    ends[k] <= ends[k] + 1;
                    if (k == 0) a_end <= tagged Valid cycle;
                    $display("DB_END cycle=%0d config=%0d", trace_ticks/10, k);
                end
                default: $fatal(1, "unexpected output message");
            endcase
        endrule
    end

    mkAutoFSM(seq
        action
            let s <- $test$plusargs("no-delay"); no_delay <= s;
        endaction
        dut.write_config(configFor(0), True);
        dut.write_config(configFor(1), True);
        dut.write_config(configFor(2), True);
        dut.start;
        started <= True;
        await(dut.is_finished);
        action
            for (Integer k = 0; k < 3; k = k+1) begin
                if (ends[k] != 1 || received[k] != lengthFor(fromInteger(k))
                    || requests[k] != lengthFor(fromInteger(k)))
                    $fatal(1, "missing output or End at completion");
                $display("OOO_INTERVAL config=%0d read_start=%0d read_end=%0d out_start=%0d out_end=%0d",
                    k, first_read[k], last_read[k], first_out[k], last_out[k]);
            end
            if (no_delay) begin
                if (!(last_read[0] < first_read[1] && last_read[1] < first_read[2]))
                    $fatal(1, "Rule (a) failed: expected strict in-order prefetch when indexes known");
            end else begin
                if (!(first_read[2] < first_read[1]))
                    $fatal(1, "Rule (b) failed: expected C to prefetch ahead while B waited");
                if (!(last_read[1] < last_read[2]))
                    $fatal(1, "Rule (b) failed: expected B to preempt C and finish before C");
            end
            $display("PASS IO_PMU_OOO_PREFETCH no_delay=%0d cycles=%0d", pack(no_delay), cycle);
        endaction
        delay(20);
        $finish(0);
    endseq);
endmodule
