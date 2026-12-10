import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;
import PMUTypes::*;
import GetPut::*;

// Same-address owner throughput with acknowledgements continuously accepted.
// Every requester contributes a distinct bit; final readback checks no updates
// are lost. Compare identical fixtures against serial and pipelined hardware.
module mkPMUAccumPipelineTimingTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkFIFOF);
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(ins, outs, my_id, 0, 0, 0, replicate(False));
    UInt#(32) request_count = fromInteger(valueOf(NUM_PMUS_X) * valueOf(NUM_PMUS_Y) - 1);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) response_release <- mkReg(0);
    Reg#(UInt#(32)) started <- mkReg(0);
    Reg#(UInt#(32)) finished <- mkReg(0);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) errors <- mkReg(0);
    Reg#(UInt#(32)) readbacks <- mkReg(0);
    Reg#(Maybe#(VPStorageLoc)) lease <- mkReg(tagged Invalid);
    rule tick; cycle <= cycle + 1; endrule
    rule credits;
        rmu.offchip_read_credit_grant(True);
        rmu.offchip_write_credit_grant(True);
    endrule
    rule collect_lease;
        let raw <- rmu.pmu_out_rsp_space[0].get;
        PMURspSpaceMsg rsp = unpack(raw);
        if (rsp.body matches tagged Valid .space)
            lease <= tagged Valid vpRefToLoc(space.loc, 0);
        else begin $display("FAIL lease denied"); $finish(1); end
    endrule
    // Keep completions independent of payload traffic, including when held.
    FIFOF#(PMUNocBits) observed <- mkSizedBypassFIFOF(2);
    rule observe_data (response_release != 0 && cycle >= response_release);
        let raw <- rmu.pmu_noc_out.get;
        observed.enq(raw);
    endrule
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule observe_ack (response_release != 0 && cycle >= response_release);
            let raw <- rmu.pmu_out_accum_ack[d].get;
            PMUAccumCompletion c = unpack(raw);
            PMUNocMsg m = msgLoad(c.loc.x, c.loc.y, c.loc,
                PMUTaggedTile {t: 0, st: c.st, t_st: c.t_st, et: c.et},
                c.next, c.target_x, c.target_y);
            m.operation = NocAccumAck;
            observed.enq(pack(m));
        endrule
    end
    rule collect_ack (response_release != 0 && cycle >= response_release);
        let raw = observed.first; observed.deq;
        PMUNocMsg ack = unpack(raw);
        if (ack.operation == NocData) begin
            Tile expected = (1 << request_count) - 1;
            if (!ack.is_load || ack.body.data.t != expected || ack.body.data.st != 2
                    || ack.body.data.t_st != 0 || isValid(ack.body.next) || readbacks != 0) begin
                $display("MISMATCH readback value=%h expected=%h st=%0d", ack.body.data.t, expected, ack.body.data.st);
                errors <= errors + 1;
            end
            readbacks <= readbacks + 1;
        end else begin
            UInt#(32) requester = received + 1;
            PMUCoord ex = unpack(truncate(pack(requester / fromInteger(valueOf(NUM_PMUS_Y)))));
            PMUCoord ey = unpack(truncate(pack(requester % fromInteger(valueOf(NUM_PMUS_Y)))));
            if (ack.operation != NocAccumAck || ack.hdr.target_x != ex || ack.hdr.target_y != ey
                    || ack.body.data.st != 2 || ack.body.data.t_st != 0
                    || isValid(ack.body.next) || received >= request_count) begin
                $display("MISMATCH ack=%0d target=(%0d,%0d) st=%0d", received, ack.hdr.target_x, ack.hdr.target_y, ack.body.data.st);
                errors <= errors + 1;
            end
            received <= received + 1;
            if (received + 1 == request_count) finished <= cycle;
        end
    endrule
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req; let x <- rmu.pmu_out_req_space[d].get; endrule
        if (d != 0) begin rule drain_rsp; let x <- rmu.pmu_out_rsp_space[d].get; endrule end
        rule drain_dealloc; let x <- rmu.pmu_out_dealloc[d].get; endrule
        rule drain_upd; let x <- rmu.pmu_out_upd[d].get; endrule
        rule drain_data; let x <- rmu.pmu_out_req_data[d].get; endrule
    end
    rule drain_nb; nb_out.deq; endrule
    rule watchdog (cycle == 10000);
        $display("FAIL contention timeout sent=%0d received=%0d errors=%0d", sent, received, errors);
        $finish(1);
    endrule
    mkAutoFSM(seq
        delay(2000);
        rmu.pmu_in_req_space[0].put(pack(msgReqSpace(0, 1)));
        await(isValid(lease));
        action
            PMUNocMsg init = msgStore(0, 1, fromMaybe(?, lease),
                PMUTaggedTile { t: 0, st: 2, t_st: 0, et: 0 }, tagged Invalid, 0, 0, True, 4);
            rmu.pmu_noc_in.put(pack(init));
        endaction
        delay(100);
        action
            response_release <= cycle;
            started <= cycle;
        endaction
        while (sent < request_count) action
            UInt#(32) requester = sent + 1;
            PMUCoord ox = unpack(truncate(pack(requester / fromInteger(valueOf(NUM_PMUS_Y)))));
            PMUCoord oy = unpack(truncate(pack(requester % fromInteger(valueOf(NUM_PMUS_Y)))));
            Tile addend = 1 << sent;
            PMUNocMsg request = msgStore(ox, oy, fromMaybe(?, lease),
                PMUTaggedTile { t: addend, st: 0, t_st: 0, et: 0 },
                tagged Invalid, 0, 0, False, 4);
            request.operation = NocAccumUpdate;
            rmu.pmu_noc_in.put(pack(request));
            sent <= sent + 1;
        endaction
        await(received == request_count);
        rmu.pmu_in_req_data[0].put(pack(msgReqLoad(0, 1, fromMaybe(?, lease), 0, 0)));
        await(readbacks == 1);
        delay(50);
        action
            rmu.print_stats();
            if (errors != 0 || received != request_count || readbacks != 1) $display("FAIL contention sent=%0d received=%0d errors=%0d", sent, received, errors);
            else $display("PASS pipeline timing sent=%0d received=%0d readbacks=1 update_cycles=%0d", sent, received, finished - started);
        endaction
    endseq);
endmodule
