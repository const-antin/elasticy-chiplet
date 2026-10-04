import Vector::*;
import FIFOF::*;
import StmtFSM::*;
import GetPut::*;
import Configs::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import ReconfigurableMemoryUnit::*;

// Test-only migration stimulus. A calibration run (PMU_MIGRATION_PATCH_CYCLE=0)
// records actual physical tail-copy and mapping-visibility cycles through an
// observer build. A measured run sends the real public NEXT_SET update at the
// calibrated absolute cycle. The external witness must prove tail-copy <
// update-applied-to-SRAM < mapping-visible-offchip before declaring race coverage.
// No cycle guessed from grants, and no production arbitration changes.
import "BDPI" function ActionValue#(Bit#(32)) pmu_migration_patch_cycle();
module mkPMULinkMigrationTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkFIFOF);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0};
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(ins, outs, id, 0, 0, 0, replicate(False));
    Vector#(3, Reg#(VPStorageLoc)) pages <- replicateM(mkRegU);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) reserved <- mkReg(0);
    Reg#(Bool) lease_pending <- mkReg(False);
    Reg#(UInt#(32)) index <- mkReg(0);
    Reg#(UInt#(32)) local_received <- mkReg(0);
    Reg#(UInt#(32)) remote_received <- mkReg(0);
    Reg#(UInt#(32)) read_grants <- mkReg(0);
    Reg#(UInt#(32)) write_grants <- mkReg(0);
    Reg#(UInt#(32)) patch_cycle <- mkReg(0);
    Reg#(Bool) patch_cycle_read <- mkReg(False);
    Reg#(Bool) patch_sent <- mkReg(False);
    rule read_patch_cycle (!patch_cycle_read);
        let value <- pmu_migration_patch_cycle;
        patch_cycle <= unpack(value);
        patch_cycle_read <= True;
    endrule
    rule send_patch (patch_cycle_read && patch_cycle != 0 && cycle == patch_cycle);
        VPStorageLoc tail = pages[0];
        tail.idx = fromInteger(valueOf(FRAMES_PER_SET) - 1);
        rmu.pmu_in_upd[0].put(pack(msgUpdNext(0, 1, tail, vpLocToRef(pages[2]), 0, 0)));
        patch_sent <= True;
        $display("MIGRATION_STIMULUS cycle=%0d tail_vp=%0d tail_idx=%0d next_vp=%0d",
                 cycle, tail.vp, tail.idx, pages[2].vp);
    endrule
    UInt#(32) frames = fromInteger(valueOf(FRAMES_PER_SET));

    rule tick; cycle <= cycle + 1; endrule
    rule watchdog (cycle == 50000);
        $fatal(1, "FAIL pending neighbor timeout local=%0d remote=%0d reads=%0d writes=%0d",
               local_received, remote_received, read_grants, write_grants);
    endrule
    rule credits;
        Bool rd = rmu.offchip_read_credit_wanted;
        Bool wr = rmu.offchip_write_credit_wanted;
        rmu.offchip_read_credit_grant(rd);
        rmu.offchip_write_credit_grant(wr);
        if (rd) read_grants <= read_grants + 1;
        if (wr) write_grants <= write_grants + 1;
    endrule
    rule reserve (cycle > 2000 && reserved < fromInteger(valueOf(SETS)) && !lease_pending);
        rmu.pmu_in_req_space[0].put(pack(msgReqSpace(0, 1)));
        lease_pending <= True;
    endrule
    rule collect_lease;
        let raw <- rmu.pmu_out_rsp_space[0].get;
        PMURspSpaceMsg rsp = unpack(raw);
        if (rsp.body matches tagged Valid .space) begin
            Bit#(2) slot = truncate(pack(reserved));
            if (reserved < 3) pages[slot] <= vpRefToLoc(space.loc, 0);
            reserved <= reserved + 1;
            lease_pending <= False;
        end else $fatal(1, "FAIL lease denied");
    endrule
    rule return_token;
        ins[1].enq(outs[0].first);
        outs[0].deq;
    endrule
    rule check_local;
        ChannelMessage cm = unpack(outs[1].first); outs[1].deq;
        if (cm.body matches tagged Tag_Data {.d, .st, .tst} &&& d matches tagged Tag_Tile .tile) begin
            if (local_received >= frames + 1 || tile != zeroExtend(pack(local_received + 100))
                    || st != (local_received == frames ? 1 : 0) || tst != 0)
                $fatal(1, "FAIL local pressure readback index=%0d", local_received);
            local_received <= local_received + 1;
        end else $fatal(1, "FAIL unexpected local output");
    endrule
    rule check_remote;
        let raw <- rmu.pmu_noc_out.get;
        PMUNocMsg m = unpack(raw);
        VPStorageLoc tail = pages[0]; tail.idx = truncate(frames - 1);
        if (!m.is_load || m.operation != NocData || remote_received >= 2)
            $fatal(1, "FAIL migration unexpected remote reply");
        if (remote_received == 0) begin
            if (m.body.loc != tail || m.body.data.t != zeroExtend(pack(frames))
                    || m.body.data.st != 0 || m.body.data.t_st != 3 || m.body.data.et != 0
                    || m.body.next != tagged Valid pages[2])
                $fatal(1, "FAIL migration lost successor or tail payload");
        end else if (m.body.loc != pages[2] || m.body.data.t != 900
                || m.body.data.st != 2 || m.body.data.t_st != 3 || m.body.data.et != 0
                || isValid(m.body.next))
            $fatal(1, "FAIL migration successor payload");
        remote_received <= remote_received + 1;
    endrule
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule req; let x <- rmu.pmu_out_req_space[d].get; endrule
        if (d != 0) begin rule rsp; let x <- rmu.pmu_out_rsp_space[d].get; endrule end
        rule dealloc; let x <- rmu.pmu_out_dealloc[d].get; endrule
        rule upd; let x <- rmu.pmu_out_upd[d].get; endrule
        rule load; let x <- rmu.pmu_out_req_data[d].get; endrule
    end
    mkAutoFSM(seq
        await(reserved == fromInteger(valueOf(SETS)));
        for (index <= 0; index < 2 * frames; index <= index + 1) action
            Bit#(2) slot = truncate(pack(index / frames));
            VPStorageLoc loc = pages[slot];
            loc.idx = truncate(index % frames);
            Bool last = index % frames + 1 == frames;
            // Page0's last payload is committed, but its close is withheld.
            Bool eos = last && slot == 1;
            rmu.pmu_noc_in.put(pack(msgStore(0, 1, loc,
                PMUTaggedTile {t: zeroExtend(pack(index + 1)), st: eos ? 2 : 0,
                               t_st: last ? 3 : 0, et: 0}, tagged Invalid, 0, 0, eos, 2)));
        endaction
        action
            // This third lease remains non-evictable (rank0) and is the valid
            // successor named by the public update.
            rmu.pmu_noc_in.put(pack(msgStore(0, 1, pages[2],
                PMUTaggedTile {t: 900, st: 2, t_st: 3, et: 0},
                tagged Invalid, 0, 0, True, 0)));
        endaction
        delay(100);
        id <= tagged Valid gid;
        rmu.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {
            size_hint: 0, passthrough: False, rank: 1,
            data_input_idx: 0, token_input_idx: 1, token_output_idx: 0, data_output_idx: 1,
            storage_limit: 65535, evict_priority: tagged Valid 0, accum_rank: tagged Invalid,
            repeat_cfg: RepeatConfig {count: 0, rank: 0, promotes: False},
            parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False });
        for (index <= 0; index < frames + 1; index <= index + 1)
            ins[0].enq(pack(ChannelMessage {body: tagged Tag_Data tuple3(
                tagged Tag_Tile zeroExtend(pack(index + 100)), index == frames ? 1 : 0, 0), id: gid}));
        await(local_received == frames + 1);
        if (patch_cycle == 0) seq
            delay(64);
            action
                rmu.print_stats();
                $display("MIGRATION_CALIBRATION_COMPLETE cycles=%0d writes=%0d tail_vp=%0d next_vp=%0d",
                         cycle, write_grants, pages[0].vp, pages[2].vp);
            endaction
        endseq else seq
            await(patch_sent);
            action
                VPStorageLoc tail = pages[0]; tail.idx = truncate(frames - 1);
                PMUReqDataMsg request = msgReqLoad(0, 1, tail, 0, 0);
                request.body.frame_limit = 1;
                rmu.pmu_in_req_data[0].put(pack(request));
            endaction
            await(remote_received == 1);
            action
                PMUReqDataMsg request = msgReqLoad(0, 1, pages[2], 0, 0);
                request.body.frame_limit = 1;
                rmu.pmu_in_req_data[0].put(pack(request));
            endaction
            await(remote_received == 2);
            delay(64);
            action
                rmu.print_stats();
                if (read_grants == 0 || write_grants < 2 * frames)
                    $fatal(1, "FAIL migration missing physical offchip coverage");
                $display("PASS migration successor local=%0d remote=%0d reads=%0d writes=%0d cycles=%0d",
                         local_received, remote_received, read_grants, write_grants, cycle);
            endaction
        endseq
    endseq);
endmodule
