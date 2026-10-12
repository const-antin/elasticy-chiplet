package PMUReductionBypassTest;
import Vector::*;
import FIFOF::*;
import Types::*;
import Parameters::*;
import SynthBSV_PMU::*;
import CommitIfc::*;

// A broadcast advances its reduction and bypass together. The join cannot
// consume the bypass before the reduction has received its entire 180-tile
// row. This is the first GPT-OSS RMSNorm dependency; transport FIFOs alone
// are insufficient. The ordinary PMU must retain the whole row.
(* synthesize *)
module mkPMUReductionBypassTest(Empty);
    let pmu <- mkSynthBSV_PMU(0,0,0,0);
    FIFOF#(ChannelMessageBits) returned <- mkSizedFIFOF(2);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) reduction <- mkReg(0);
    Reg#(UInt#(2)) phase <- mkReg(0);
    Reg#(Bool) sent_end <- mkReg(False);
    Reg#(Bool) saw_end <- mkReg(False);
    GlobalPortID gid = GlobalPortID {sid:StreamID {id:0,compute_type:ComputeType_PMU},pid:0};
    SynthPMUConfig cfg = unpack(0);
    cfg.new_rank = tagged Valid 1;
    cfg.new_evict_priority = tagged Valid 4;
    cfg.passthrough_in = False;
    cfg.small_repeats = 1;
    cfg.capacity = SynthPMUCapacityConfig {limit:5,unit:1,tiles:False,
        rank:1,accum:False,exempt:False,refunds:True,pool:False};
    rule tick; cycle<=cycle+1; endrule
    rule grants;
        pmu.offchip_read_credit_grant(True);
        pmu.offchip_write_credit_grant(True);
    endrule
    rule configure (phase==0); pmu.configure(cfg); phase<=1; endrule
    rule applied (phase==1); pmu.configuration_applied; phase<=2; endrule
    rule offer (phase==2 && sent<180);
        StopToken st=sent==179 ? 1 : 0;
        pmu.data_in.datain(pack(ChannelMessage {id:gid,body:tagged Tag_Data
            tuple3(tagged Tag_Tile zeroExtend(pack(sent+1)),st,0)}));
    endrule
    rule accept (phase==2 && sent<180 && pmu.data_in.accept);
        reduction<=reduction+sent+1; sent<=sent+1;
    endrule
    rule offer_end (phase==2 && sent==180 && !sent_end);
        pmu.data_in.datain(pack(ChannelMessage {id:gid,body:tagged Tag_EndToken}));
    endrule
    rule accept_end (phase==2 && sent==180 && !sent_end && pmu.data_in.accept);
        sent_end<=True;
        if(received!=0 || reduction!=16290)
            $fatal(1,"BYPASS reduction/input accounting mismatch");
        $display("BYPASS_HELD tiles=%0d reduction=%0d cycles=%0d",sent,reduction,cycle);
    endrule
    // Deliberately withhold ALL output acknowledgment until the row and its
    // End have entered the PMU. Streamify returns each reference once.
    rule consume (phase==2 && sent_end && cycle%5!=0
                  &&& pmu.data_out.dataout matches tagged Valid .bits);
        ChannelMessage cm=unpack(bits);
        if(cm.body matches tagged Tag_Data {.d,.st,.tst}) begin
            if(d matches tagged Tag_Tile .t) begin
                StopToken expected_st=received==179 ? 1 : 0;
                if(t!=zeroExtend(pack(received+1)) || st!=expected_st || tst!=0 || received>=180 || saw_end)
                    $fatal(1,"BYPASS corrupt data/boundary at %0d",received);
                received<=received+1;
            end else $fatal(1,"BYPASS expected tile");
        end else if(cm.body matches tagged Tag_EndToken) begin
            if(received!=180 || saw_end) $fatal(1,"BYPASS incorrect End");
            saw_end<=True;
        end else $fatal(1,"BYPASS unexpected output");
        pmu.data_out.ack;
    endrule
    rule return_reference (phase==2 &&& pmu.token_out.dataout matches tagged Valid .bits);
        ChannelMessage cm=unpack(bits);
        if(cm.body matches tagged Tag_Data {.d,.st,.tst}) begin
            if(d matches tagged Tag_Ref {.addr,.*})
                cm.body=tagged Tag_Data tuple3(tagged Tag_Ref tuple2(addr,True),st,tst);
            else $fatal(1,"BYPASS expected reference");
        end
        returned.enq(pack(cm));
        pmu.token_out.ack;
    endrule
    rule offer_reference (phase==2); pmu.token_in.datain(returned.first); endrule
    rule accept_reference (phase==2 && pmu.token_in.accept); returned.deq; endrule
    rule done (saw_end && pmu.streams_empty && !returned.notEmpty);
        $display("PASS regular PMU holds complete reduction bypass: 180 tiles, exact values and boundaries, cycles=%0d",cycle);
        $finish(0);
    endrule
    rule timeout (cycle==20000);
        $fatal(1,"BYPASS timeout sent=%0d received=%0d",sent,received);
    endrule
endmodule
endpackage
