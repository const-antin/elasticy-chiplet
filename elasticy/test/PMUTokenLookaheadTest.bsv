package PMUTokenLookaheadTest;
import Vector::*;
import FIFOF::*;
import Types::*;
import Parameters::*;
import SynthBSV_PMU::*;
import CommitIfc::*;

// Hold token output closed until the descriptor queue saturates, then replay
// through a small,
// intermittently stalled return FIFO. Repeat after a real reconfiguration.
(* synthesize *)
module mkPMUTokenLookaheadTest(Empty);
    let pmu <- mkSynthBSV_PMU(0,0,0,0);
    FIFOF#(ChannelMessageBits) returned <- mkSizedFIFOF(2);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) epoch_start <- mkReg(0);
    Reg#(UInt#(2)) phase <- mkReg(0);
    Reg#(UInt#(2)) epoch <- mkReg(0);
    Reg#(Bool) small_capacity <- mkReg(False);
    Reg#(Bool) short_stream <- mkReg(False);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) refs <- mkReg(0);
    Reg#(UInt#(32)) read <- mkReg(0);
    Reg#(UInt#(32)) held_count <- mkReg(0);
    Reg#(Bool) sent_end <- mkReg(False);
    Reg#(Bool) ref_end <- mkReg(False);
    Reg#(Bool) returned_end <- mkReg(False);
    Reg#(Bool) data_end <- mkReg(False);
    UInt#(32) count = short_stream ? 32 : fromInteger(valueOf(PMU_TOKEN_LOOKAHEAD_DEPTH)+32);
    UInt#(32) storage_limit = small_capacity ? 4 : 256;
    UInt#(32) expected_held = min(count, min(storage_limit, fromInteger(valueOf(PMU_TOKEN_LOOKAHEAD_DEPTH)+1)));
    GlobalPortID gid = GlobalPortID {sid:StreamID {id:0,compute_type:ComputeType_PMU},pid:0};
    SynthPMUConfig cfg = unpack(0);
    cfg.new_rank = tagged Valid 1;
    cfg.new_evict_priority = tagged Valid 4;
    cfg.small_length = 2;
    cfg.small_repeats = 1;
    cfg.capacity = SynthPMUCapacityConfig {limit:storage_limit,unit:1,tiles:False,
        rank:1,accum:False,exempt:False,refunds:True,pool:False};

    rule tick; cycle <= cycle+1; endrule
    rule options (cycle==0);
        let c <- $test$plusargs("capacity"); small_capacity <= c;
        let s <- $test$plusargs("short"); short_stream <= s;
    endrule
    rule grants;
        pmu.offchip_read_credit_grant(True);
        pmu.offchip_write_credit_grant(True);
    endrule
    rule timeout (cycle==20000);
        $fatal(1,"LOOKAHEAD timeout phase=%0d epoch=%0d sent=%0d refs=%0d read=%0d ends=%0d%0d%0d",phase,epoch,sent,refs,read,ref_end,returned_end,data_end);
    endrule
    rule configure (phase==0 && cycle>0);
        pmu.configure(cfg);
        sent<=0; refs<=0; read<=0;
        sent_end<=False; ref_end<=False; returned_end<=False; data_end<=False;
        phase<=1;
    endrule
    rule applied (phase==1);
        pmu.configuration_applied;
        epoch_start<=cycle;
        phase<=2;
    endrule
    rule offer_data (phase==2 && sent<count);
        pmu.data_in.datain(pack(ChannelMessage {id:gid,body:tagged Tag_Data tuple3(
            tagged Tag_Tile zeroExtend(pack(zeroExtend(epoch)*1000+sent+1)),1,0)}));
    endrule
    rule accept_data (phase==2 && sent<count && pmu.data_in.accept);
        sent<=sent+1;
    endrule
    rule offer_end (phase==2 && sent==count && !sent_end);
        pmu.data_in.datain(pack(ChannelMessage {id:gid,body:tagged Tag_EndToken}));
    endrule
    rule accept_end (phase==2 && sent==count && !sent_end && pmu.data_in.accept);
        sent_end<=True;
    endrule
    // Queue saturation must stop input without overflow; capturing a reference
    // must not refund storage_limit, since no data has been replayed yet.
    rule check_hold (phase==2 && cycle==epoch_start+800);
        if (sent!=expected_held || refs!=0 || read!=0 || pmu.streams_empty)
            $fatal(1,"LOOKAHEAD wrong blocked-input plateau sent=%0d expected=%0d refs=%0d read=%0d empty=%0d",sent,expected_held,refs,read,pmu.streams_empty);
        held_count<=sent;
        $display("LOOKAHEAD_HOLD epoch=%0d depth=%0d accepted=%0d capacity=%0d short=%0d",epoch,valueOf(PMU_TOKEN_LOOKAHEAD_DEPTH),sent,storage_limit,short_stream);
    endrule
    rule check_stable (phase==2 && cycle==epoch_start+999);
        if (sent!=held_count) $fatal(1,"LOOKAHEAD continued writing while full");
    endrule
    // This attempt must remain disabled by the queued-reference guard, including
    // the +short case where End is already queued behind every reference.
    rule reject_early_reconfiguration (phase==2 && cycle>=epoch_start+900 && cycle<epoch_start+950);
        pmu.configure(cfg);
        $fatal(1,"LOOKAHEAD accepted configuration with queued references");
    endrule
    rule capture (phase==2 && cycle>=epoch_start+1000 && cycle%7!=0
                  &&& pmu.token_out.dataout matches tagged Valid .bits);
        ChannelMessage cm=unpack(bits);
        if (cm.body matches tagged Tag_Data {.d,.st,.tst}) begin
            if (d matches tagged Tag_Ref {.addr,.*}) begin
                if (ref_end || refs>=count) $fatal(1,"LOOKAHEAD duplicate/late reference");
                cm.body=tagged Tag_Data tuple3(tagged Tag_Ref tuple2(addr,True),st,tst);
                refs<=refs+1;
            end else $fatal(1,"LOOKAHEAD expected reference");
        end else if (cm.body matches tagged Tag_EndToken) begin
            if (refs!=count || ref_end) $fatal(1,"LOOKAHEAD End overtook reference");
            ref_end<=True;
        end else $fatal(1,"LOOKAHEAD unexpected token");
        returned.enq(pack(cm));
        pmu.token_out.ack;
    endrule
    rule offer_reference (phase==2 && cycle%5!=0);
        pmu.token_in.datain(returned.first);
    endrule
    rule retire_reference (phase==2 && cycle%5!=0 && pmu.token_in.accept);
        ChannelMessage cm=unpack(returned.first);
        if (cm.body matches tagged Tag_EndToken) returned_end<=True;
        returned.deq;
    endrule
    rule consume (phase==2 && cycle%11<6 &&& pmu.data_out.dataout matches tagged Valid .bits);
        ChannelMessage cm=unpack(bits);
        if (cm.body matches tagged Tag_Data {.d,.st,.tst}) begin
            if (d matches tagged Tag_Tile .t) begin
                UInt#(32) expected=zeroExtend(epoch)*1000+read+1;
                if (t!=zeroExtend(pack(expected)) || read>=count || data_end || st!=1)
                    $fatal(1,"LOOKAHEAD replay corruption/order epoch=%0d index=%0d",epoch,read);
                read<=read+1;
            end else $fatal(1,"LOOKAHEAD expected tile");
        end else if (cm.body matches tagged Tag_EndToken) begin
            if (read!=count || data_end) $fatal(1,"LOOKAHEAD early/duplicate data End");
            data_end<=True;
        end else $fatal(1,"LOOKAHEAD unexpected output");
        pmu.data_out.ack;
    endrule
    rule finish (phase==2 && sent_end && ref_end && returned_end && data_end && !returned.notEmpty && pmu.streams_empty);
        if (sent!=count || refs!=count || read!=count) $fatal(1,"LOOKAHEAD final counts");
        if (epoch==0) begin
            epoch<=1;
            phase<=0;
        end else begin
            $display("LOOKAHEAD_PASS depth=%0d capacity=%0d count=%0d epochs=2 cycles=%0d",valueOf(PMU_TOKEN_LOOKAHEAD_DEPTH),storage_limit,count,cycle);
            $finish(0);
        end
    endrule
endmodule
endpackage
