// End must retain untouched spares, including when allocation overlaps close.
// Exercise exact and partial pages, then lend every SRAM page to a client.
// Output-only tests miss this leak: all data can drain while capacity shrinks.
import Vector::*;
import FIFOF::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;
import PMUTypes::*;
import GetPut::*;

module mkPMUReleaseOnEndCapacityTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkFIFOF);
    GlobalPortID gid = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid gid);
    let rmu <- mkMemoryUnit(ins, outs, my_id, 1, 0, 0, replicate(False));
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) stream <- mkReg(0);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) ends <- mkReg(0);
    Reg#(UInt#(32)) refs <- mkReg(0);
    Reg#(Bool) collect <- mkReg(False);
    Reg#(UInt#(32)) leases <- mkReg(0);
    Reg#(Bit#(TOTAL_VP_SPACE)) leased_vps <- mkReg(0);

    function UInt#(32) length(UInt#(32) n);
        case (n % 4)
            0: return 7;
            1: return 8;
            2: return 9;
            default: return 24;
        endcase
    endfunction
    function ReconfigurableMemoryUnitConfig cfg(Bool probe);
        return tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
            passthrough: False, rank: probe ? 2 : maxBound,
            data_input_idx: 0, token_input_idx: 1, token_output_idx: 0, data_output_idx: 1,
            storage_limit: 8192, evict_priority: tagged Invalid,
            accum_rank: probe ? tagged Valid 4 : tagged Invalid,
            repeat_cfg: RepeatConfig { count: 0, rank: 0, promotes: False },
            parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False };
    endfunction
    rule tick;
        cycle <= cycle + 1;
        if (cycle == 100000) $fatal(1, "FAIL capacity timeout stream=%0d received=%0d ends=%0d", stream, received, ends);
    endrule
    rule credits;
        rmu.offchip_read_credit_grant(True);
        rmu.offchip_write_credit_grant(True);
    endrule
    rule loopback;
        ChannelMessage cm = unpack(outs[0].first);
        outs[0].deq;
        ins[1].enq(pack(cm));
        if (cm.body matches tagged Tag_Data .d) refs <= refs + 1;
    endrule
    rule consume;
        ChannelMessage cm = unpack(outs[1].first);
        outs[1].deq;
        if (cm.body matches tagged Tag_Data {.data, .st, .*}
            &&& data matches tagged Tag_Tile .tile) begin
            if (tile != extend(pack(stream * 100 + received))
                || st != (received + 1 == length(stream) ? 3 : 0))
                $fatal(1, "FAIL capacity payload/stop stream=%0d tile=%0d", stream, received);
            received <= received + 1;
        end else if (cm.body matches tagged Tag_EndToken) begin
            if (received != length(stream)) $fatal(1, "FAIL capacity premature End");
            ends <= ends + 1;
        end else $fatal(1, "FAIL capacity unexpected output");
    endrule
    rule request (collect);
        rmu.pmu_in_req_space[3].put(pack(msgReqSpace(2, 0)));
    endrule
    rule response;
        let raw <- rmu.pmu_out_rsp_space[3].get();
        PMURspSpaceMsg rsp = unpack(raw);
        if (rsp.body matches tagged Valid .space) begin
            if (space.loc.x != 1 || space.loc.y != 0 || leased_vps[space.loc.vp] == 1)
                $fatal(1, "FAIL duplicate or nonlocal lease");
            leased_vps <= leased_vps | (1 << space.loc.vp);
            leases <= leases + 1;
        end
    endrule
    mkAutoFSM(seq
        await(cycle > 2000);
        rmu.set_new_config(tagged Valid cfg(False));
        while (stream < 32) seq
            action sent <= 0; received <= 0; endaction
            while (sent < length(stream)) action
                Tile t = extend(pack(stream * 100 + sent));
                StopToken st = sent + 1 == length(stream) ? 3 : 0;
                ins[0].enq(pack(ChannelMessage { body: tagged Tag_Data tuple3(tagged Tag_Tile t, st, 0), id: gid }));
                sent <= sent + 1;
            endaction
            // Alternate immediate End and a gap long enough to allocate both spares.
            if ((stream / 4) % 2 == 1) delay(100);
            ins[0].enq(pack(ChannelMessage { body: tagged Tag_EndToken, id: gid }));
            await(ends == stream + 1);
            delay(32);
            stream <= stream + 1;
        endseq
        delay(100);
        // Accum mode can promote its resident prefetch when the client drains
        // the ordinary spare slot, making all SRAM capacity observable.
        rmu.set_new_config(tagged Valid cfg(True));
        collect <= True;
        delay(5000);
        action
            if (leases != fromInteger(valueOf(SETS)) || refs != 32 || ends != 32)
                $fatal(1, "FAIL release-on-End capacity leases=%0d expected=%0d refs=%0d ends=%0d", leases, valueOf(SETS), refs, ends);
            $display("PASS release-on-End capacity: 32 streams, lengths 7/8/9/24, all %0d SRAM pages reclaimed; cycles=%0d", leases, cycle);
        endaction
    endseq);
endmodule
