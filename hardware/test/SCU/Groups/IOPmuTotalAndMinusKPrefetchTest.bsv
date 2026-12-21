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
import ConfigReg::*;
import StmtFSM::*;
import HandshakeTypes::*;
import InterconnectTypes::*;
import CommitIfc::*;

// Unified 2-PMU (Local IO_3META_PMU (1,0) + Neighbor Donor PMU (0,0) = 2048 total SRAM tiles)
// verification & performance benchmark for:
//   1. Default (+total-k0): `Total` (K = 0) Prefetch -- fills 100% of combined Local + Neighbor
//      SRAM (512 + 1536 = 2048 tiles, 0 off-chip traffic) while output is held, then drains
//      all 2048 tiles in-order at 1.00 tile/cc.
//   2. +minus-k-ooo-removal: `Total - K` (K = 256 tiles = 32 local sets -> 2048 - 256 = 1792
//      tiles) OoO Prefetch + Dynamic `OoO Removal` (tail-drop & rewind) -- while delayed
//      non-prefetched order=0 (960 tiles) is unready, OoO order=1 (2048 tiles) prefetches
//      ahead across local + neighbor SRAM and plateaus at exactly `Total - K = 1792` tiles.
//      When order=0 activates and buffers 960 tiles (> K = 256) under held output, dynamic
//      OoO removal drops order=1's local tail pages and rewinds order=1's issue cursor,
//      after which both order=0 (960) and order=1 (2048) retire 100% bit-exact & in-order.
(* synthesize *)
module mkIOPmuTotalAndMinusKPrefetchTest(Empty);
    let dut <- mkReconfigurableIO_3META_PMU(Location {x:1, y:0}, Location {x:1, y:0}, 4'b0100);

    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) peer_in  <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) peer_out <- replicateM(mkPipelineFIFOF);
    Reg#(Maybe#(GlobalPortID)) peer_id <- mkReg(tagged Invalid);
    let peer <- mkMemoryUnit(peer_in, peer_out, peer_id, 0, 0, 0, unpack(4'b1000));

    // Wire Local(1,0).W[2] <-> Neighbor(0,0).E[3]
    mkConnection(dut.spill_port.bfs_out_req_space[2], peer.pmu_in_req_space[3]);
    mkConnection(peer.pmu_out_req_space[3], dut.spill_port.bfs_in_req_space[2]);
    mkConnection(dut.spill_port.bfs_out_rsp_space[2], peer.pmu_in_rsp_space[3]);
    mkConnection(peer.pmu_out_rsp_space[3], dut.spill_port.bfs_in_rsp_space[2]);
    mkConnection(dut.spill_port.bfs_out_dealloc[2], peer.pmu_in_dealloc[3]);
    mkConnection(peer.pmu_out_dealloc[3], dut.spill_port.bfs_in_dealloc[2]);
    mkConnection(dut.spill_port.bfs_out_upd[2], peer.pmu_in_upd[3]);
    mkConnection(peer.pmu_out_upd[3], dut.spill_port.bfs_in_upd[2]);
    mkConnection(dut.spill_port.bfs_out_req_data[2], peer.pmu_in_req_data[3]);
    mkConnection(peer.pmu_out_req_data[3], dut.spill_port.bfs_in_req_data[2]);
    mkConnection(dut.spill_port.bfs_out_accum_ack[2], peer.pmu_in_accum_ack[3]);
    mkConnection(peer.pmu_out_accum_ack[3], dut.spill_port.bfs_in_accum_ack[2]);
    mkConnection(dut.spill_port.bfs_noc_out, peer.pmu_noc_in);
    mkConnection(peer.pmu_noc_out, dut.spill_port.bfs_noc_in);

    rule grant_credits;
        dut.offchip_read_credit_grant(dut.offchip_read_credit_wanted);
        dut.offchip_write_credit_grant(dut.offchip_write_credit_wanted);
        peer.offchip_read_credit_grant(True);
        peer.offchip_write_credit_grant(True);
    endrule
    rule forbid_offchip;
        if (peer.offchip_read_credit_wanted || peer.offchip_write_credit_wanted
            || dut.spill_port.offchip_read_credit_wanted || dut.spill_port.offchip_write_credit_wanted)
            $fatal(1, "FAIL: unexpected off-chip HBM spill in Total / Total-K SRAM test");
    endrule

    Reg#(Bool) mode_minus_k <- mkReg(False);
    Reg#(UInt#(32)) cycle <- mkConfigReg(0);
    Reg#(Bool) started <- mkReg(False);
    Reg#(Bool) plateau_checked <- mkReg(False);

    // Non-prefetched network input state for order=0 in +minus-k-ooo-removal mode
    Reg#(Bool) in0_requested <- mkReg(False);
    Reg#(Bool) in0_connected <- mkReg(False);
    Reg#(UInt#(32)) sent0 <- mkReg(0);
    Reg#(Bool) end0_sent <- mkReg(False);

    Reg#(Bool) out0_connected <- mkConfigReg(False);
    Reg#(Maybe#(UInt#(32))) out0_end <- mkConfigReg(tagged Invalid);
    Vector#(2, Reg#(UInt#(32))) unique_reqs <- replicateM(mkReg(0));
    Reg#(UInt#(32)) total_reads1 <- mkReg(0);
    Reg#(UInt#(64)) max_addr1 <- mkReg(0);
    Reg#(Bool) rewind_seen <- mkReg(False);
    Vector#(2, Reg#(UInt#(32))) received <- replicateM(mkReg(0));
    Vector#(2, Reg#(UInt#(32))) ends <- replicateM(mkReg(0));
    Vector#(2, Reg#(UInt#(32))) first_out <- replicateM(mkReg(0));
    Vector#(2, Reg#(UInt#(32))) last_out <- replicateM(mkReg(0));
    FIFOF#(AddressRequest) memory <- mkSizedFIFOF(64);

    UInt#(32) len0 = mode_minus_k ? 960 : 512;
    UInt#(32) len1 = mode_minus_k ? 2048 : 1536;
    UInt#(64) base0 = 64'h0020_0000;
    UInt#(64) base1 = 64'h0040_0000;
    GlobalPortID netOwner0 = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0};

    function Tile patternAddr(UInt#(64) address);
        Vector#(TDiv#(SizeOf#(Tile), 64), Bit#(64)) words = newVector;
        for (Integer i = 0; i < valueOf(TDiv#(SizeOf#(Tile), 64)); i = i + 1)
            words[i] = pack(address) ^ fromInteger((11400714819323198485 * (i + 1)) % 18446744073709551616);
        return pack(words);
    endfunction

    function ReconfigurableIO_3META_PMU_Config cfgOrder0(Bool minus_k);
        BufferizeConfig b = unpack(0);
        b.data_input_idx = 0;
        b.data_output_idx = 1;
        b.rank = 1;
        b.passthrough = True;
        b.storage_limit = minus_k ? 8192 : (32'h8000_0000 | 8192);
        b.repeat_cfg = RepeatConfig {count: 1, rank: 1, promotes: False};
        AddressStreamCfg c = defaultAddressStreamCfg();
        c.direction = tagged Read {output_idx: 0};
        c.shape[7] = minus_k ? 960 : 512;
        c.stride[7] = 512;
        c.base = base0;
        c.bits_per_beat = 4096;
        c.prefetch_quota = 0;
        c.ooo_prefetch_quota = tagged Valid 0;
        Vector#(NUM_PORTS, Maybe#(TargetLoc)) targets = replicate(tagged Invalid);
        targets[1] = tagged Valid TargetLoc {
            gpid: GlobalPortID {sid: StreamID {id: 41, compute_type: ComputeType_PMU}, pid: 0},
            location: Location {x: 2, y: 1}};
        return ReconfigurableIO_3META_PMU_Config {
            io1: minus_k ? tagged Invalid : tagged Valid tagged Tag_AddressStream c,
            pmu1: tagged Valid tagged Tag_Bufferize b,
            mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
            id: StreamID {id: 0, compute_type: ComputeType_IO},
            ready: !minus_k,
            targets: targets,
            placement: tagged Valid Location {x: 1, y: 0},
            order_index: 0};
    endfunction

    function ReconfigurableIO_3META_PMU_Config cfgOrder1(Bool minus_k);
        BufferizeConfig b = unpack(0);
        b.data_input_idx = 2;
        b.data_output_idx = 2;
        b.rank = 1;
        b.passthrough = True;
        b.storage_limit = 32'h8000_0000 | 8192;
        b.repeat_cfg = RepeatConfig {count: 1, rank: 1, promotes: False};
        AddressStreamCfg c = defaultAddressStreamCfg();
        c.direction = tagged Read {output_idx: 2};
        c.shape[7] = minus_k ? 2048 : 1536;
        c.stride[7] = 512;
        c.base = base1;
        c.bits_per_beat = 4096;
        c.prefetch_quota = 0;
        c.ooo_prefetch_quota = tagged Valid 0;
        Vector#(NUM_PORTS, Maybe#(TargetLoc)) targets = replicate(tagged Invalid);
        targets[2] = tagged Valid TargetLoc {
            gpid: GlobalPortID {sid: StreamID {id: 42, compute_type: ComputeType_PMU}, pid: 1},
            location: Location {x: 3, y: 1}};
        return ReconfigurableIO_3META_PMU_Config {
            io1: tagged Valid tagged Tag_AddressStream c,
            pmu1: tagged Valid tagged Tag_Bufferize b,
            mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
            id: StreamID {id: 1, compute_type: ComputeType_IO},
            ready: True,
            targets: targets,
            placement: tagged Valid Location {x: 1, y: 0},
            order_index: 1};
    endfunction

    rule tick;
        cycle <= cycle + 1;
        Bool out_idle = !out0_connected || isValid(out0_end);
        dut.context_transport_idle(True, out_idle);
        if (cycle == 80000)
            $fatal(1, "FAIL: Total / Total-K OoO-removal timeout rec0=%0d rec1=%0d reads1=%0d rewind=%0d",
                   received[0], received[1], total_reads1, pack(rewind_seen));
    endrule

    rule read_mem (started);
        let req <- dut.memory_requests.get;
        if (req.write || req.bits != 4096) $fatal(1, "FAIL: bad memory request");
        if (req.address >= base1) begin
            UInt#(32) idx = truncate((req.address - base1) / 512);
            if (idx >= len1) $fatal(1, "FAIL: OOB order=1 read idx=%0d", idx);
            if (total_reads1 > 0 && req.address <= max_addr1)
                rewind_seen <= True;
            if (req.address > max_addr1) max_addr1 <= req.address;
            if (idx + 1 > unique_reqs[1]) unique_reqs[1] <= idx + 1;
            total_reads1 <= total_reads1 + 1;
        end else begin
            UInt#(32) idx = truncate((req.address - base0) / 512);
            if (idx != unique_reqs[0] || idx >= len0) $fatal(1, "FAIL: bad order=0 read idx=%0d", idx);
            unique_reqs[0] <= unique_reqs[0] + 1;
        end
        memory.enq(req);
    endrule

    rule reply_mem;
        let req = memory.first;
        memory.deq;
        dut.memory_responses.put(patternAddr(req.address));
    endrule

    // Verify exact Total (2048) vs Total - K (1792, K=256) plateau before releasing/activating!
    rule check_plateau (started && !plateau_checked && cycle == 9500);
        if (memory.notEmpty) $fatal(1, "FAIL: memory still active at plateau check");
        if (!mode_minus_k) begin
            // K = 0 (`Total` Prefetch): 512 + 1536 = 2048 tiles = 100% of 2-PMU SRAM!
            if (unique_reqs[0] != 512 || unique_reqs[1] != 1536)
                $fatal(1, "FAIL Total (K=0) plateau: got (%0d, %0d), expected (512, 1536) = 2048",
                       unique_reqs[0], unique_reqs[1]);
            $display("PLATEAU_TOTAL_K0 cycle=%0d total_prefetched=%0d (100%% of 2048-tile 2-PMU SRAM)",
                     cycle, unique_reqs[0] + unique_reqs[1]);
        end else begin
            // K = 256 (`Total - K` OoO Prefetch): 128 - 32 = 96 local sets (768) + 128 neighbor sets (1024) = 1792 tiles!
            if (total_reads1 != 1792)
                $fatal(1, "FAIL Total-K (K=256) OoO plateau: got %0d, expected 1792 (2048 - 256)",
                       total_reads1);
            $display("PLATEAU_TOTAL_MINUS_K cycle=%0d ooo_prefetched=%0d reserve_k=256",
                     cycle, total_reads1);
        end
        plateau_checked <= True;
    endrule

    // In +minus-k-ooo-removal mode, connect delayed order=0 input at cycle 10000 and stream 960 tiles (> K=256),
    // forcing dynamic OoO removal (tail-drop + rewind) of ~704 tiles from order=1!
    rule req_in0 (mode_minus_k && plateau_checked && cycle >= 10000 && !in0_requested);
        dut.scheduler_requests[0].put(tagged Tag_Request RequestType {
            request_id: netOwner0, location: Location {x: 0, y: 1}, ctr: 0,
            requester_port: 0, target_location: Location {x: 1, y: 0}});
        in0_requested <= True;
    endrule
    rule rsp_in0 (mode_minus_k);
        let r <- dut.get_port_responses[0].get_port_response;
        if (r matches tagged Tag_Response .*) in0_connected <= True;
        else $fatal(1, "FAIL: order=0 input rejected");
    endrule
    rule offer_in0 (mode_minus_k && in0_connected && !end0_sent);
        ChannelMessage cm = ChannelMessage {id: netOwner0, body: tagged Tag_EndToken};
        if (sent0 < len0) begin
            StopToken st = (sent0 + 1 == len0) ? 1 : 0;
            cm.body = tagged Tag_Data tuple3(tagged Tag_Tile patternAddr(base0 + zeroExtend(sent0) * 512), st, 0);
        end
        dut.recvs[0].datain(pack(cm));
    endrule
    rule accept_in0 (mode_minus_k && in0_connected && !end0_sent && dut.recvs[0].accept);
        if (sent0 < len0) sent0 <= sent0 + 1;
        else begin
            end0_sent <= True;
            in0_connected <= False;
        end
    endrule

    Bool allow_drain = !mode_minus_k ? (plateau_checked && cycle >= 10000)
                                     : (plateau_checked && sent0 >= 952);

    for (Integer p = 0; p < valueOf(NUM_PORTS); p = p + 1) begin
        FIFOF#(RequestChannel) hs_q <- mkFIFOF;
        rule cap_hs;
            let rq <- dut.public_output_handshakes[p].get_next_request_to_scheduler;
            hs_q.enq(rq);
        endrule
        rule rep_hs;
            let rq = hs_q.first; hs_q.deq;
            if (rq matches tagged Tag_Request .r) begin
                dut.public_output_handshakes[p].put_response(tagged Tag_Response Response {
                    request: r, location: r.target_location});
                if (r.request_id.sid.id == 41) out0_connected <= True;
                if (r.request_id.sid.id == 42 && !isValid(out0_end))
                    $fatal(1, "FAIL: order=1 output opened before order=0 completed");
            end
        endrule
        rule consume_out (started && allow_drain);
            let out = dut.sends[p].dataout;
            ChannelMessage cm = unpack(out.data);
            UInt#(1) k = truncate(cm.id.sid.id - 41);
            if (cm.id.sid.id < 41 || cm.id.sid.id > 42 || (k == 1 && ends[0] != 1) || ends[k] != 0)
                $fatal(1, "FAIL: out-of-order context output");
            dut.sends[p].ack;
            UInt#(32) exp_len = (k == 0) ? len0 : len1;
            UInt#(64) exp_base = (k == 0) ? base0 : base1;
            case (cm.body) matches
                tagged Tag_Data {.d, .st, .tst}: begin
                    Tile exp_t = patternAddr(exp_base + zeroExtend(received[k]) * 512);
                    StopToken exp_st = (received[k] + 1 == exp_len) ? 1 : 0;
                    if (d != tagged Tag_Tile exp_t || st != exp_st || tst != 0 || received[k] >= exp_len)
                        $fatal(1, "FAIL: payload/st mismatch order=%0d idx=%0d", k, received[k]);
                    if (received[k] == 0) first_out[k] <= cycle;
                    last_out[k] <= cycle;
                    received[k] <= received[k] + 1;
                end
                tagged Tag_EndToken: begin
                    if (received[k] != exp_len) $fatal(1, "FAIL: premature End order=%0d", k);
                    ends[k] <= 1;
                    if (k == 0) out0_end <= tagged Valid cycle;
                end
                default: $fatal(1, "FAIL: unexpected message");
            endcase
        endrule
    end

    mkAutoFSM(seq
        action
            let mk <- $test$plusargs("minus-k-ooo-removal");
            mode_minus_k <= mk;
            if (valueOf(SizeOf#(Tile)) != 4096) $fatal(1, "requires -D SIM_SCALAR_BITS=16 (4096b Tile)");
        endaction
        dut.write_config(cfgOrder0(mode_minus_k), !mode_minus_k);
        dut.write_config(cfgOrder1(mode_minus_k), True);
        dut.start;
        started <= True;
        await(dut.is_finished);
        action
            if (!plateau_checked || ends[0] != 1 || ends[1] != 1
                || received[0] != len0 || received[1] != len1)
                $fatal(1, "FAIL: incomplete outputs at finish");
            if (mode_minus_k && (!rewind_seen || total_reads1 <= 2048))
                $fatal(1, "FAIL: expected dynamic OoO removal & rewind (reads1=%0d rewind=%0d)",
                       total_reads1, pack(rewind_seen));
            UInt#(32) span0 = last_out[0] - first_out[0] + 1;
            UInt#(32) span1 = last_out[1] - first_out[1] + 1;
            $display("PASS TOTAL_AND_MINUS_K_PREFETCH minus_k=%0d cycles=%0d rec0=%0d/%0dcc rec1=%0d/%0dcc total_reads1=%0d rewind=%0d",
                     pack(mode_minus_k), cycle, received[0], span0, received[1], span1, total_reads1, pack(rewind_seen));
        endaction
        $finish(0);
    endseq);
endmodule
