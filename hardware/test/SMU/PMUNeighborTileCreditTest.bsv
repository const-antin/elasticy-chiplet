import Vector::*;
import FIFOF::*;
import StmtFSM::*;
import GetPut::*;
import Configs::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import ReconfigurableMemoryUnit::*;

// Exhaust SRAM through public leases, fill two evictable pages, then require
// local stores to evict them. No output may escape before write credits arrive.
// Read both original virtual pages afterward to check payloads and metadata.
module mkPMUNeighborTileCreditTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkFIFOF);
    FIFOF#(ChannelMessageBits) no <- mkFIFOF;
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0};
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(ins, outs, id, 0, 0, 0, replicate(False));
    Vector#(2, Reg#(VPStorageLoc)) pages <- replicateM(mkRegU);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) reserved <- mkReg(0);
    Reg#(Bool) lease_pending <- mkReg(False);
    Reg#(UInt#(32)) index <- mkReg(0);
    Reg#(UInt#(32)) pressure_start <- mkReg(0);
    Reg#(Bool) released <- mkReg(False);
    Reg#(UInt#(32)) period <- mkReg(16);
    Reg#(Bool) registered_grants <- mkReg(False);
    Reg#(Bool) delayed_grant <- mkReg(False);
    Reg#(Bool) delayed_read_grant <- mkReg(False);
    Reg#(UInt#(32)) read_start <- mkReg(0);
    Reg#(Bool) reads_released <- mkReg(False);
    Reg#(UInt#(32)) blocked_read_wants <- mkReg(0);
    Reg#(UInt#(32)) write_grants <- mkReg(0);
    Reg#(UInt#(32)) read_grants <- mkReg(0);
    Reg#(UInt#(32)) blocked_wants <- mkReg(0);
    Reg#(UInt#(32)) local_received <- mkReg(0);
    Reg#(UInt#(32)) remote_received <- mkReg(0);
    UInt#(32) frames = fromInteger(valueOf(FRAMES_PER_SET));

    rule tick;
        cycle <= cycle + 1;
    endrule
    rule watchdog (cycle == 30000);
        $fatal(1, "FAIL eviction credit timeout local=%0d remote=%0d", local_received, remote_received);
    endrule
    rule release_credits (pressure_start != 0 && cycle == pressure_start + 400);
        if (blocked_wants < 32) $fatal(1, "FAIL eviction did not request blocked credits");
        released <= True;
    endrule
    rule release_read_credits (read_start != 0 && cycle == read_start + 400);
        if (blocked_read_wants < 32) $fatal(1, "FAIL neighbor reader did not request owner credits");
        reads_released <= True;
    endrule
    rule credits;
        Bool requested = released && cycle % period == 0 && rmu.offchip_write_credit_wanted;
        delayed_grant <= requested;
        Bool grant = registered_grants ? delayed_grant : requested;
        rmu.offchip_write_credit_grant(grant);
        Bool read_requested = reads_released && cycle % period == 0 && rmu.offchip_read_credit_wanted;
        delayed_read_grant <= read_requested;
        Bool read_grant = registered_grants ? delayed_read_grant : read_requested;
        rmu.offchip_read_credit_grant(read_grant);
        if (grant) write_grants <= write_grants + 1;
        if (read_grant) read_grants <= read_grants + 1;
        if (read_start != 0 && !reads_released && rmu.offchip_read_credit_wanted)
            blocked_read_wants <= blocked_read_wants + 1;
        if (pressure_start != 0 && !released && rmu.offchip_write_credit_wanted)
            blocked_wants <= blocked_wants + 1;
    endrule
    rule reserve (cycle > 2000 && reserved < fromInteger(valueOf(SETS)) && !lease_pending);
        rmu.pmu_in_req_space[0].put(pack(msgReqSpace(0, 1)));
        lease_pending <= True;
    endrule
    rule collect_lease;
        let raw <- rmu.pmu_out_rsp_space[0].get;
        PMURspSpaceMsg rsp = unpack(raw);
        if (rsp.body matches tagged Valid .space) begin
            Bit#(1) slot = truncate(pack(reserved));
            if (reserved < 2) pages[slot] <= vpRefToLoc(space.loc, 0);
            reserved <= reserved + 1;
            lease_pending <= False;
        end else $fatal(1, "FAIL lease denied");
    endrule
    rule return_token;
        if (!released) $fatal(1, "FAIL eviction completed without write credits");
        ins[1].enq(outs[0].first);
        outs[0].deq;
    endrule
    rule check_local;
        ChannelMessage cm = unpack(outs[1].first); outs[1].deq;
        if (cm.body matches tagged Tag_Data {.d, .st, .tst} &&& d matches tagged Tag_Tile .tile) begin
            if (local_received >= frames + 1 || tile != zeroExtend(pack(local_received + 100))
                    || st != (local_received == frames ? 1 : 0) || tst != 0)
                $fatal(1, "FAIL local readback index=%0d", local_received);
            local_received <= local_received + 1;
        end else $fatal(1, "FAIL unexpected local output");
    endrule
    rule check_remote (cycle >= read_start + 600);
        let raw <- rmu.pmu_noc_out.get;
        if (remote_received >= read_grants) $fatal(1,"FAIL remote response without its own tile credit");
        if (!reads_released) $fatal(1, "FAIL neighbor off-chip read completed without owner credits");
        PMUNocMsg m = unpack(raw);
        UInt#(32) i = remote_received % frames;
        if (!m.is_load || m.operation != NocData || remote_received >= 2 * frames
                || m.body.data.t != zeroExtend(pack(remote_received + 1))
                || m.body.data.st != (i + 1 == frames ? 2 : 0)
                || m.body.data.t_st != (i + 1 == frames ? 3 : 0)
                || m.body.data.et != 0 || isValid(m.body.next) != (i + 1 < frames))
            $fatal(1, "FAIL evicted readback index=%0d", remote_received);
        remote_received <= remote_received + 1;
    endrule
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule req; let x <- rmu.pmu_out_req_space[d].get; endrule
        if (d != 0) begin rule rsp; let x <- rmu.pmu_out_rsp_space[d].get; endrule end
        rule dealloc; let x <- rmu.pmu_out_dealloc[d].get; endrule
        rule upd; let x <- rmu.pmu_out_upd[d].get; endrule
        rule load; let x <- rmu.pmu_out_req_data[d].get; endrule
    end
    rule drain_no; no.deq; endrule
    mkAutoFSM(seq
        action
            let fast <- $test$plusargs("fast");
            period <= fast ? 1 : 16;
            let registered_arg <- $test$plusargs("registered");
            registered_grants <= registered_arg;
        endaction
        await(reserved == fromInteger(valueOf(SETS)));
        for (index <= 0; index < 2 * frames; index <= index + 1) action
            Bit#(1) slot = truncate(pack(index / frames));
            VPStorageLoc loc = pages[slot];
            loc.idx = truncate(index % frames);
            Bool last = index % frames + 1 == frames;
            rmu.pmu_noc_in.put(pack(msgStore(0, 1, loc,
                PMUTaggedTile {t: zeroExtend(pack(index + 1)), st: last ? 2 : 0,
                               t_st: last ? 3 : 0, et: 0}, tagged Invalid, 0, 0, last, 2)));
        endaction
        delay(100);
        id <= tagged Valid gid;
        rmu.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {
            size_hint: 0, passthrough: False, rank: 1,
            data_input_idx: 0, token_input_idx: 1, token_output_idx: 0, data_output_idx: 1,
            storage_limit: 65535, evict_priority: tagged Valid 0, accum_rank: tagged Invalid,
            repeat_cfg: RepeatConfig {count: 0, rank: 0, promotes: False},
            parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False });
        pressure_start <= cycle;
        for (index <= 0; index < frames + 1; index <= index + 1)
            ins[0].enq(pack(ChannelMessage {body: tagged Tag_Data tuple3(
                tagged Tag_Tile zeroExtend(pack(index + 100)), index == frames ? 1 : 0, 0), id: gid}));
        await(local_received == frames + 1);
        read_start <= cycle;
        rmu.pmu_in_req_data[0].put(pack(msgReqLoad(0, 1, pages[0], 0, 0)));
        await(remote_received == frames);
        rmu.pmu_in_req_data[0].put(pack(msgReqLoad(0, 1, pages[1], 0, 0)));
        await(remote_received == 2 * frames);
        delay(16);
        action
            // Read and write credits both pay per physical tile. Hold the
            // consumer initially to exercise reply backpressure as well.
            rmu.print_stats();
            if (write_grants < 2 * frames || read_grants < 2 * frames)
                $fatal(1, "FAIL missing owner credits writes=%0d reads=%0d", write_grants, read_grants);
            $display("PASS eviction credits local=%0d remote=%0d grants=%0d/%0d period=%0d cycles=%0d",
                     local_received, remote_received, write_grants, read_grants, period, cycle);
        endaction
    endseq);
endmodule
