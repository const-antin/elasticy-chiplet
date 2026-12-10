// GH #84: a borrowed spare page must have exactly one fate. An accumulating
// DUT holds a local prefetch page, lends every other SRAM page to a client on
// E, then borrows its next spare from the peer on W. Promotion returns that
// peer page while the client's pending space request would pass it on. The
// client must never hold a peer page that the DUT has also returned.
// Build with -aggressive-conditions, matching the production PMU model.
import Vector::*;
import FIFOF::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;
import PMUTypes::*;
import GetPut::*;
import Connectable::*;

typedef 8 HELD_PEER_PAGES;

module mkPMUPromoteLeaseRaceTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkFIFOF);
    GlobalPortID gid = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid gid);
    let rmu <- mkMemoryUnit(ins, outs, my_id, 1, 0, 0, unpack(4'b0100));
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) peer_in <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) peer_out <- replicateM(mkFIFOF);
    Reg#(Maybe#(GlobalPortID)) peer_id <- mkReg(tagged Invalid);
    let peer <- mkMemoryUnit(peer_in, peer_out, peer_id, 0, 0, 0, unpack(4'b1000));

    mkConnection(rmu.pmu_out_req_space[2], peer.pmu_in_req_space[3]);
    mkConnection(peer.pmu_out_req_space[3], rmu.pmu_in_req_space[2]);
    mkConnection(rmu.pmu_out_rsp_space[2], peer.pmu_in_rsp_space[3]);
    mkConnection(peer.pmu_out_dealloc[3], rmu.pmu_in_dealloc[2]);
    mkConnection(rmu.pmu_out_upd[2], peer.pmu_in_upd[3]);
    mkConnection(peer.pmu_out_upd[3], rmu.pmu_in_upd[2]);
    mkConnection(rmu.pmu_out_req_data[2], peer.pmu_in_req_data[3]);
    mkConnection(rmu.pmu_out_accum_ack[2], peer.pmu_in_accum_ack[3]);
    mkConnection(peer.pmu_out_req_data[3], rmu.pmu_in_req_data[2]);
    mkConnection(peer.pmu_out_accum_ack[3], rmu.pmu_in_accum_ack[2]);
    mkConnection(rmu.pmu_noc_out, peer.pmu_noc_in);
    mkConnection(peer.pmu_noc_out, rmu.pmu_noc_in);

    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) client_active <- mkReg(False);
    Reg#(UInt#(32)) local_leases <- mkReg(0);
    Reg#(UInt#(32)) peer_leases <- mkReg(0);
    Reg#(UInt#(32)) peer_returns <- mkReg(0);
    Reg#(UInt#(32)) peer_grants <- mkReg(0);
    Reg#(UInt#(32)) failures <- mkReg(0);
    Vector#(HELD_PEER_PAGES, Reg#(Maybe#(VirtualPointer))) held <- replicateM(mkReg(tagged Invalid));

    rule tick;
        cycle <= cycle + 1;
    endrule

    // Count the peer pages lent to the DUT: each may be passed on or returned,
    // never both.
    rule peer_grant;
        let raw <- peer.pmu_out_rsp_space[3].get();
        PMURspSpaceMsg rsp = unpack(raw);
        if (isValid(rsp.body)) peer_grants <= peer_grants + 1;
        rmu.pmu_in_rsp_space[2].put(raw);
    endrule

    // Keep a space request pending at the DUT every cycle, so the grant rule
    // is enabled whenever promotion can be.
    rule client_request (client_active);
        rmu.pmu_in_req_space[3].put(pack(msgReqSpace(2, 0)));
    endrule

    rule client_collect;
        let raw <- rmu.pmu_out_rsp_space[3].get();
        PMURspSpaceMsg rsp = unpack(raw);
        if (rsp.body matches tagged Valid .space) begin
            if (space.loc.x == 1 && space.loc.y == 0)
                local_leases <= local_leases + 1;
            else if (space.loc.x == 0 && space.loc.y == 0) begin
                if (peer_leases < fromInteger(valueOf(HELD_PEER_PAGES)))
                    held[peer_leases] <= tagged Valid space.loc.vp;
                peer_leases <= peer_leases + 1;
                $display("[%0d] CLIENT holds peer vp=%0d", cycle, space.loc.vp);
            end else begin
                $display("FAILED lease from unexpected owner (%0d,%0d)", space.loc.x, space.loc.y);
                failures <= failures + 1;
            end
        end
    endrule

    // Every page the DUT returns to the peer must not be one the client holds.
    rule return_to_peer;
        let raw <- rmu.pmu_out_dealloc[2].get();
        PMUDeallocMsg msg = unpack(raw);
        VirtualPointer vp = msg.body.loc.vp;
        Bool double = False;
        for (Integer i = 0; i < valueOf(HELD_PEER_PAGES); i = i + 1)
            if (held[i] == tagged Valid vp) double = True;
        if (double) begin
            $display("FAILED peer vp=%0d both passed to the client and returned to its host", vp);
            failures <= failures + 1;
        end
        peer_returns <= peer_returns + 1;
        $display("[%0d] DUT returns peer vp=%0d", cycle, vp);
        peer.pmu_in_dealloc[3].put(raw);
    endrule

    rule credits;
        rmu.offchip_read_credit_grant(rmu.offchip_read_credit_wanted);
        rmu.offchip_write_credit_grant(rmu.offchip_write_credit_wanted);
        peer.offchip_read_credit_grant(peer.offchip_read_credit_wanted);
        peer.offchip_write_credit_grant(peer.offchip_write_credit_wanted);
    endrule

    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        if (d != 2) begin
            rule drain_req_space; let _ <- rmu.pmu_out_req_space[d].get(); endrule
            if (d != 3) begin
                rule drain_rsp_space; let _ <- rmu.pmu_out_rsp_space[d].get(); endrule
            end
            rule drain_dealloc; let _ <- rmu.pmu_out_dealloc[d].get(); endrule
            rule drain_upd; let _ <- rmu.pmu_out_upd[d].get(); endrule
            rule drain_req_data; let _ <- rmu.pmu_out_req_data[d].get(); endrule
        end
        if (d != 3) begin
            rule peer_req_space; let _ <- peer.pmu_out_req_space[d].get(); endrule
            rule peer_rsp_space; let _ <- peer.pmu_out_rsp_space[d].get(); endrule
            rule peer_dealloc; let _ <- peer.pmu_out_dealloc[d].get(); endrule
            rule peer_upd; let _ <- peer.pmu_out_upd[d].get(); endrule
            rule peer_req_data; let _ <- peer.pmu_out_req_data[d].get(); endrule
        end
    end

    rule timeout (cycle == 200000);
        $display("FAILED timeout local=%0d peer=%0d returns=%0d", local_leases, peer_leases, peer_returns);
        $finish(1);
    endrule

    mkAutoFSM(seq
        // Let the mapping tables initialize, then configure the accumulator.
        await(cycle > 2000);
        rmu.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
            passthrough: False, rank: 2, data_input_idx: 0, token_input_idx: 1,
            token_output_idx: 0, data_output_idx: 1, storage_limit: 10,
            evict_priority: tagged Valid 4, accum_rank: tagged Valid 4,
            repeat_cfg: RepeatConfig { count: 0, rank: 0, promotes: False },
            parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False });
        // The idle DUT now holds a spare and a prefetched SRAM page.
        delay(500);
        client_active <= True;
        // Every SRAM page except the prefetch goes to the client; the DUT then
        // borrows from the peer. Promotion must return the first borrowed page.
        await(peer_leases >= 4 && peer_returns >= 1 || failures != 0);
        delay(64);
        action
            $display("LEASES local=%0d peer=%0d returns=%0d peer_grants=%0d", local_leases, peer_leases, peer_returns, peer_grants);
            if (failures != 0) $display("FAILED double disposition failures=%0d", failures);
            else if (peer_leases + peer_returns > peer_grants)
                $display("FAILED %0d peer grants had %0d dispositions", peer_grants, peer_leases + peer_returns);
            else if (local_leases != fromInteger(valueOf(SETS)) || peer_returns != 1)
                $display("FAILED coverage local=%0d expected=%0d returns=%0d", local_leases, valueOf(SETS), peer_returns);
            else $display("PASS: promote/lease race local=%0d peer=%0d returns=%0d cycles=%0d",
                          local_leases, peer_leases, peer_returns, cycle);
        endaction
    endseq);
endmodule
