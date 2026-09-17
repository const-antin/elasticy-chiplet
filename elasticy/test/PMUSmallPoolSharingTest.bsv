import CommitIfc::*;
import Vector::*;
import FIFOF::*;
import StmtFSM::*;
import GetPut::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import BSV_PMU::*;

module mkPMUSmallPoolSharingTest(Empty);
    let pmu <- mkBSV_PMU(0, 0, replicate(False), 0);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Vector#(5, Reg#(VPReference)) hosted <- replicateM(mkRegU);
    Reg#(UInt#(3)) i <- mkReg(0);
    Reg#(Bool) feeding <- mkReg(False);
    Reg#(UInt#(4)) sent <- mkReg(0);
    Reg#(Bool) sent_end <- mkReg(False);
    Reg#(Bool) draining <- mkReg(False);
    Reg#(UInt#(4)) received <- mkReg(0);
    Reg#(Bool) local_end <- mkReg(False);
    FIFOF#(ChannelMessageBits) tokens <- mkFIFOF;
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0};
    rule tick; cycle <= cycle + 1; endrule
    rule watchdog (cycle > 20000); $fatal(1, "FAIL: sharing timeout sent=%0d received=%0d", sent, received); endrule
    rule credits;
        pmu.offchip_read_credit_grant(True);
        pmu.offchip_write_credit_grant(True);
    endrule
    rule feed (feeding && !sent_end);
        ChannelMessage m = ChannelMessage {id: gid, body: tagged Tag_EndToken};
        if (sent < 8)
            m.body = tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(sent)), sent == 7 ? 4 : (sent % 2 == 1 ? 1 : 0), 0);
        pmu.data_in.datain(pack(m));
    endrule
    rule advance (feeding && !sent_end && pmu.data_in.accept);
        if (sent < 8) sent <= sent + 1;
        else sent_end <= True;
    endrule
    rule capture (pmu.token_out.dataout matches tagged Valid .b);
        tokens.enq(b); pmu.token_out.ack;
    endrule
    rule send_token; pmu.token_in.datain(tokens.first); endrule
    rule token_accepted (pmu.token_in.accept); tokens.deq; endrule
    rule consume (draining &&& pmu.data_out.dataout matches tagged Valid .b);
        ChannelMessage m = unpack(b); pmu.data_out.ack;
        if (m.body matches tagged Tag_Data {.d, .st, .tst} &&& d matches tagged Tag_Tile .t) begin
            if (t != zeroExtend(pack(received)) || received >= 8 || local_end
                || st != (received == 7 ? 4 : (received % 2 == 1 ? 1 : 0)) || tst != 0)
                $fatal(1, "FAIL: local payload/boundary at %0d", received);
            received <= received + 1;
        end else if (m.body matches tagged Tag_EndToken) begin
            if (received != 8 || local_end) $fatal(1, "FAIL: local End");
            local_end <= True;
        end else $fatal(1, "FAIL: unexpected local message");
    endrule
    mkAutoFSM(seq
        await(cycle > 1000);
        action
            pmu.reconfigure(tagged Valid 1, tagged Valid 4, tagged Invalid, 0, 1, False, tagged Invalid, False, False, False);
            pmu.configure_small_chunk(True, 4, 1, 2);
        endaction
        delay(20);
        for (i <= 0; i < 5; i <= i + 1) seq
            if (i == 4) feeding <= True;
            pmu.in_req_space[0].put(pack(msgReqSpace(1, 0)));
            action
                let bits <- pmu.out_rsp_space[0].get;
                PMURspSpaceMsg r = unpack(bits);
                if (r.body matches tagged Valid .s) hosted[i] <= s.loc;
                else $fatal(1, "FAIL: pool hid free neighbor capacity at loan %0d", i);
            endaction
            action
                PMUTaggedTile t = unpack(0); t.t = 100 + zeroExtend(pack(i));
                pmu.noc_in.put(pack(msgStore(1, 0, vpRefToLoc(hosted[i], 0), t, tagged Invalid, 0, 0, True, 4)));
            endaction
            delay(4);
        endseq
        await(sent_end);
        delay(30);
        // These reads must complete while our own output remains blocked.
        for (i <= 0; i < 5; i <= i + 1) seq
            pmu.in_req_data[0].put(pack(msgReqLoad(1, 0, vpRefToLoc(hosted[i], 0), 0, 0)));
            action
                let bits <- pmu.noc_out.get; PMUNocMsg m = unpack(bits);
                if (!m.is_load || m.body.data.t != 100 + zeroExtend(pack(i)) || isValid(m.body.next))
                    $fatal(1, "FAIL: hosted read under local backpressure at loan %0d", i);
            endaction
        endseq
        draining <= True;
        await(local_end);
        delay(20);
        action
            pmu.reconfigure(tagged Valid 1, tagged Valid 4, tagged Invalid, 0, 1, False, tagged Invalid, False, False, False);
            pmu.configure_small_chunk(False, 0, 1, 2);
        endaction
        // Releasing/reconfiguring the private pool must preserve hosted pages.
        for (i <= 0; i < 5; i <= i + 1) seq
            pmu.in_req_data[0].put(pack(msgReqLoad(1, 0, vpRefToLoc(hosted[i], 0), 0, 0)));
            action
                let bits <- pmu.noc_out.get; PMUNocMsg m = unpack(bits);
                if (!m.is_load || m.body.data.t != 100 + zeroExtend(pack(i)) || isValid(m.body.next))
                    $fatal(1, "FAIL: hosted page lost after pool release at loan %0d", i);
            endaction
        endseq
        $display("PASS: five neighbor loans, reads under blocked local output, private release, and hosted data after reconfiguration");
        $finish(0);
    endseq);
endmodule
