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

// Every other PMU in the NoC domain issues one update. The shared network withholds responses until it has delivered
// every request and allowed all writes to finish. An owner must release its
// execution slot despite blocked
// response traffic, or its blocked input prevents that network from advancing.
module mkPMUAccumContentionTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkFIFOF);
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(ins, outs, my_id, 0, 0, 0, replicate(False));
    // Standalone-PMU counts omit MMU buffer endpoints. Cover every occupied
    // memory-mesh coordinate as well, including those embedded buffers.
    Vector#(TMul#(NEIGHBOR_WIDTH, NEIGHBOR_HEIGHT), Tuple2#(PMUCoord, PMUCoord))
        mesh_endpoints = replicate(tuple2(0, 0));
    Integer endpoint_count = 0;
    for (Integer x = 0; x < valueOf(NEIGHBOR_WIDTH); x = x + 1)
        for (Integer y = 0; y < valueOf(NEIGHBOR_HEIGHT); y = y + 1)
            if ((y % 2 == 0 && y < valueOf(NEIGHBOR_HEIGHT) - 1)
                || (y % 2 == 1 && x % 3 != 2)
                || (y == valueOf(NEIGHBOR_HEIGHT) - 1 && x % 3 == 1)) begin
                mesh_endpoints[endpoint_count] = tuple2(fromInteger(x), fromInteger(y));
                endpoint_count = endpoint_count + 1;
            end
    Reg#(Bool) all_endpoints <- mkReg(False);
    Reg#(Bit#(TMul#(NEIGHBOR_WIDTH, NEIGHBOR_HEIGHT))) seen_acks <- mkReg(0);
    UInt#(32) request_count = all_endpoints ? fromInteger(endpoint_count - 1)
        : fromInteger(valueOf(NUM_PMUS_X) * valueOf(NUM_PMUS_Y) - 1);
    function Tuple2#(PMUCoord, PMUCoord) requesterCoords(UInt#(32) requester);
        Bit#(TLog#(TMul#(NEIGHBOR_WIDTH, NEIGHBOR_HEIGHT))) index = truncate(pack(requester));
        return all_endpoints ? mesh_endpoints[index]
            : tuple2(unpack(truncate(pack(requester / fromInteger(valueOf(NUM_PMUS_Y))))),
                     unpack(truncate(pack(requester % fromInteger(valueOf(NUM_PMUS_Y))))));
    endfunction
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) response_release <- mkReg(0);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) request_start <- mkReg(0);
    Reg#(UInt#(32)) request_end <- mkReg(0);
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
            match {.ex, .ey} = requesterCoords(requester);
            UInt#(32) target_x = zeroExtend(ack.hdr.target_x);
            UInt#(32) target_y = zeroExtend(ack.hdr.target_y);
            UInt#(32) target_index = target_x * fromInteger(valueOf(NEIGHBOR_HEIGHT)) + target_y;
            Bit#(TMul#(NEIGHBOR_WIDTH, NEIGHBOR_HEIGHT)) target_bit = 1 << target_index;
            Bool target_valid = !all_endpoints
                ? ack.hdr.target_x == ex && ack.hdr.target_y == ey
                : target_x < fromInteger(valueOf(NEIGHBOR_WIDTH))
                    && target_y < fromInteger(valueOf(NEIGHBOR_HEIGHT))
                    && target_index != 0 && (seen_acks & target_bit) == 0
                    && ((target_y % 2 == 0 && target_y < fromInteger(valueOf(NEIGHBOR_HEIGHT) - 1))
                        || (target_y % 2 == 1 && target_x % 3 != 2)
                        || (target_y == fromInteger(valueOf(NEIGHBOR_HEIGHT) - 1) && target_x % 3 == 1));
            seen_acks <= seen_acks | target_bit;
            if (ack.operation != NocAccumAck || !target_valid
                    || ack.body.data.st != 2 || ack.body.data.t_st != 0
                    || isValid(ack.body.next) || received >= request_count) begin
                $display("MISMATCH ack=%0d target=(%0d,%0d) st=%0d", received, ack.hdr.target_x, ack.hdr.target_y, ack.body.data.st);
                errors <= errors + 1;
            end
            received <= received + 1;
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
    // All commits must have completed while replies were withheld. A bounded
    // drain interval distinguishes buffered completions from an engine that
    // resumes executing requests only when the network accepts its first ack.
    rule completion_deadline (response_release != 0
            && cycle == response_release + 2 * request_count + 16 && received != request_count);
        $display("FAIL owner retained execution behind blocked replies: received=%0d", received);
        $finish(1);
    endrule
    rule watchdog (cycle == 10000);
        $display("FAIL contention timeout sent=%0d received=%0d errors=%0d", sent, received, errors);
        $finish(1);
    endrule
    mkAutoFSM(seq
        action
            let enabled <- $test$plusargs("all_endpoints");
            all_endpoints <= enabled;
        endaction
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
            request_start <= cycle;
            // Compare the same external stall schedule despite ingress backpressure.
            let fixed_release <- $test$plusargs("fixed_release");
            if (fixed_release)
                response_release <= cycle + 13 * request_count;
        endaction
        while (sent < request_count) action
            UInt#(32) requester = sent + 1;
            match {.ox, .oy} = requesterCoords(requester);
            Tile addend = 1 << sent;
            PMUNocMsg request = msgStore(ox, oy, fromMaybe(?, lease),
                PMUTaggedTile { t: addend, st: 0, t_st: 0, et: 0 },
                tagged Invalid, 0, 0, False, 4);
            request.operation = NocAccumUpdate;
            rmu.pmu_noc_in.put(pack(request));
            sent <= sent + 1;
        endaction
        action
            request_end <= cycle;
            let fixed_release <- $test$plusargs("fixed_release");
            if (!fixed_release)
                response_release <= cycle + 12 * request_count;
        endaction
        await(received == request_count);
        rmu.pmu_in_req_data[0].put(pack(msgReqLoad(0, 1, fromMaybe(?, lease), 0, 0)));
        await(readbacks == 1);
        delay(50);
        action
            rmu.print_stats();
            $display("CONTENTION_TIMING request_start=%0d request_end=%0d release=%0d admission_cycles=%0d",
                request_start, request_end, response_release, request_end - request_start);
            if (errors != 0 || received != request_count || readbacks != 1) $display("FAIL contention sent=%0d received=%0d errors=%0d", sent, received, errors);
            else $display("PASS contention sent=%0d received=%0d readbacks=1 cycles=%0d", sent, received, cycle);
        endaction
    endseq);
endmodule
