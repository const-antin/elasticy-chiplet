import CommitIfc::*;
import Vector::*;
import FIFOF::*;
import StmtFSM::*;
import GetPut::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import BSV_PMU::*;
import TestBase::*;

// A blocked local consumer must not pin port B and prevent this PMU from
// answering a different PMU's read. The local consumer waits for that answer.
module mkPMUNeighborBlockedLocalReadTest(Test);
    let pmu <- mkBSV_PMU(0, 0, replicate(False), 0);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(VPReference) remote <- mkRegU;
    Reg#(Bool) feeding <- mkReg(False);
    Reg#(UInt#(8)) index <- mkReg(0);
    Reg#(Bool) remote_sent <- mkReg(False);
    Reg#(UInt#(32)) sent_at <- mkReg(0);
    FIFOF#(ChannelMessageBits) tokens <- mkFIFOF;
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0};
    rule tick; cycle <= cycle + 1; endrule
    rule credits;
        pmu.offchip_read_credit_grant(True);
        pmu.offchip_write_credit_grant(True);
    endrule
    rule feed (feeding);
        ChannelMessage cm = ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(index)), index == 15 ? 1 : 0, 0), id: gid};
        pmu.data_in.datain(pack(cm));
    endrule
    rule advance_feed (feeding && pmu.data_in.accept);
        begin
            index <= index + 1;
            if (index == 15) feeding <= False;
        end
    endrule
    rule capture_token (pmu.token_out.dataout matches tagged Valid .b);
        tokens.enq(b);
        pmu.token_out.ack;
    endrule
    rule send_token;
        pmu.token_in.datain(tokens.first);
    endrule
    rule advance_token (pmu.token_in.accept);
        tokens.deq;
    endrule
    // Intentionally no ack of local data_out. Progress of the remote read
    // must be independent of this backpressure.
    rule receive_remote (remote_sent);
        let bits <- pmu.noc_out.get;
        PMUNocMsg m = unpack(bits);
        if (!m.is_load || m.body.data.t != 123 || isValid(m.body.next))
            $fatal(1, "FAIL incorrect hosted response");
        $display("PASS remote read under blocked local consumer: latency=%0d", cycle - sent_at);
        $finish(0);
    endrule
    rule timeout (remote_sent && cycle > sent_at + 1000);
        $fatal(1, "FAIL hosted remote read blocked by local consumer for 1000 cycles");
    endrule
    rule watchdog (cycle > 10000); $fatal(1, "FAIL setup timeout index=%0d feeding=%0d", index, feeding); endrule
    mkAutoFSM(seq
        await(cycle > 1000);
        $display("SETUP initialized");
        pmu.reconfigure(tagged Valid 1, tagged Valid 4, tagged Invalid, 0, 0, False, tagged Invalid, False, False, False);
         $display("SETUP configured");
        delay(10);
        pmu.in_req_space[0].put(pack(msgReqSpace(1, 0)));
        action
            let bits <- pmu.out_rsp_space[0].get;
            PMURspSpaceMsg r = unpack(bits);
            if (r.body matches tagged Valid .s) begin remote <= s.loc; $display("SETUP allocated"); end
            else $fatal(1, "FAIL allocation");
        endaction
        action
            PMUTaggedTile t = unpack(0); t.t = 123;
            pmu.noc_in.put(pack(msgStore(1, 0, vpRefToLoc(remote, 0), t, tagged Invalid, 0, 0, True, 4)));
        endaction
        delay(10);
        feeding <= True;
        $display("SETUP feeding");
        await(!feeding);
        $display("SETUP stored16");
        delay(100);
        action
            pmu.in_req_data[0].put(pack(msgReqLoad(1, 0, vpRefToLoc(remote, 0), 0, 0)));
            remote_sent <= True;
            sent_at <= cycle;
        endaction
        await(False);
    endseq);
endmodule
