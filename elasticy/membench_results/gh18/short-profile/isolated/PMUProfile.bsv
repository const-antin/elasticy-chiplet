import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Configs::*;
import Types::*;
import Parameters::*;
import BSV_PMU::*;
import CommitIfc::*;
import PMUTypes::*;
import GetPut::*;
import RegFile::*;

module mkProfileFIFO(FIFOF#(t))
    provisos (Bits#(t, tsz));
    Integer n = 64;
    RegFile#(Bit#(6), t) storage <- mkRegFileFull;
    Reg#(Bit#(6)) rHead <- mkReg(0);
    Reg#(Bit#(6)) rTail <- mkReg(0);
    Reg#(UInt#(7)) cnt <- mkReg(0);
    PulseWire pwEnq <- mkPulseWire;
    PulseWire pwDeq <- mkPulseWire;

    rule updateCnt if (pwEnq || pwDeq);
        UInt#(7) next = cnt;
        if (pwEnq) next = next + 1;
        if (pwDeq) next = next - 1;
        cnt <= next;
    endrule

    method Bool notFull  = (cnt < fromInteger(n));
    method Bool notEmpty = (cnt > 0);

    method t first if (cnt > 0);
        return storage.sub(rHead);
    endmethod

    method Action enq(t x) if (cnt < fromInteger(n));
        storage.upd(rTail, x);
        rTail <= rTail + 1;
        pwEnq.send();
    endmethod

    method Action deq if (cnt > 0);
        rHead <= rHead + 1;
        pwDeq.send();
    endmethod

    method Action clear;
        rHead <= 0; rTail <= 0; cnt <= 0;
    endmethod
endmodule

// Bounded diagnostic: identical payloads, either preloaded or live token return,
// with optional deallocation disabled to isolate reclamation interference.
module mkPMUProfile(Empty);
    let pmu <- mkBSV_PMU(0, 0, replicate(False), 0);
    FIFOF#(ChannelMessageBits) refs <- mkProfileFIFO;
    Reg#(UInt#(32)) cc <- mkReg(0);
    Reg#(UInt#(32)) n <- mkReg(2);
    Reg#(Bool) preload <- mkReg(False);
    Reg#(Bool) keep <- mkReg(False);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) seen_refs <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(Bool) end_sent <- mkReg(False);
    Reg#(Bool) end_seen <- mkReg(False);
    GlobalPortID gid = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };
    rule count; cc <= cc + 1; endrule
    rule configure (!configured);
        let n1 <- $test$plusargs("n1");
        let n4 <- $test$plusargs("n4");
        let n8 <- $test$plusargs("n8");
        let pre <- $test$plusargs("preload");
        let retain <- $test$plusargs("keep");
        n <= n1 ? 1 : n4 ? 4 : n8 ? 8 : 2;
        preload <= pre; keep <= retain;
        pmu.reconfigure(tagged Valid 1, tagged Valid 4, tagged Invalid,
                        0, 1, False, tagged Invalid, False, False, False);
        configured <= True;
    endrule
    rule produce (configured && cc >= 700 && sent < 32*n);
        StopToken st = sent + 1 == 32*n ? 3 : ((sent + 1) % n == 0 ? 1 : 0);
        Tile t = extend(pack(sent));
        pmu.data_in.datain(pack(ChannelMessage { body: tagged Tag_Data tuple3(tagged Tag_Tile t, st, 0), id: gid }));
    endrule
    rule accept_store (configured && sent < 32*n && pmu.data_in.accept);
        $display("PROFILE_STORE cycle=%0d idx=%0d", cc, sent);
        sent <= sent + 1;
    endrule
    rule send_end (configured && sent == 32*n && !end_sent);
        pmu.data_in.datain(pack(ChannelMessage { body: tagged Tag_EndToken, id: gid }));
    endrule
    rule accept_end (configured && sent == 32*n && !end_sent && pmu.data_in.accept);
        end_sent <= True;
    endrule
    rule capture_ref (configured && isValid(pmu.token_out.dataout));
        ChannelMessage m = unpack(fromMaybe(?, pmu.token_out.dataout));
        pmu.token_out.ack;
        if (m.body matches tagged Tag_Data {.inner, .st, .ts}
            &&& inner matches tagged Tag_Ref {.addr, .*}) begin
            m.body = tagged Tag_Data tuple3(tagged Tag_Ref tuple2(addr, !keep || seen_refs == 31), st, ts);
            seen_refs <= seen_refs + 1;
        end
        refs.enq(pack(m));
    endrule
    rule return_ref (configured && refs.notEmpty && (!preload || seen_refs == 32));
        pmu.token_in.datain(refs.first);
    endrule
    rule accept_ref (configured && pmu.token_in.accept);
        refs.deq;
    endrule
    rule drain_data (configured && isValid(pmu.data_out.dataout));
        ChannelMessage m = unpack(fromMaybe(?, pmu.data_out.dataout)); pmu.data_out.ack;
        if (m.body matches tagged Tag_Data {.inner, .st, .ts}
            &&& inner matches tagged Tag_Tile .tv) begin
            Tile want = extend(pack(received));
            StopToken want_st = received + 1 == 32*n ? 3 : ((received + 1) % n == 0 ? 1 : 0);
            if (tv != want || st != want_st || received >= 32*n || end_seen) begin
                $display("FAIL profile payload idx=%0d got=%h st=%0d expected_st=%0d", received, tv, st, want_st);
                $finish(1);
            end
            $display("PROFILE_READ cycle=%0d idx=%0d", cc, received);
            received <= received + 1;
        end else if (m.body matches tagged Tag_EndToken) begin
            if (end_seen || received != 32*n) begin $display("FAIL profile end"); $finish(1); end
            end_seen <= True;
        end
    endrule
    for (Integer d=0; d<valueOf(NUM_DIRS); d=d+1) begin
        rule drain_space; let _ <- pmu.out_req_space[d].get(); endrule
        rule drain_rsp; let _ <- pmu.out_rsp_space[d].get(); endrule
        rule drain_dealloc; let _ <- pmu.out_dealloc[d].get(); endrule
        rule drain_upd; let _ <- pmu.out_upd[d].get(); endrule
        rule drain_req; let _ <- pmu.out_req_data[d].get(); endrule
    end
    rule drain_noc; let _ <- pmu.noc_out.get(); endrule
    rule grant; pmu.offchip_read_credit_grant(True); pmu.offchip_write_credit_grant(True); endrule
    rule finish (configured && cc == 3000);
        if (end_seen && received == 32*n && seen_refs == 32)
            $display("PASS profile N=%0d preload=%0d keep=%0d count=%0d", n, pack(preload), pack(keep), received);
        else $display("FAIL profile incomplete sent=%0d received=%0d refs=%0d", sent, received, seen_refs);
        $finish(0);
    endrule
endmodule
