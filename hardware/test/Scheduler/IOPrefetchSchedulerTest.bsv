import IOPrefetchScheduler::*;
import GetPut::*;
import StmtFSM::*;

(* synthesize *)
module mkIOPrefetchSchedulerTest(Empty);
    IOPrefetchScheduler#(8, UInt#(16)) dut <- mkIOPrefetchScheduler;
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(UInt#(3)) seen <- mkReg(0);
    Reg#(UInt#(16)) started_at <- mkReg(0);
    Reg#(Bool) full <- mkReg(True);
    rule tick;
        cycle <= cycle+1;
        if (cycle==60) full <= False;
        if (cycle>130) $fatal(1,"timeout");
    endrule
    rule take (!full && seen<3);
        match {.order,.descriptor} <- dut.next_load.get;
        UInt#(3) expected = seen==0 ? 1 : (seen==1 ? 4 : 7);
        if (order!=expected || descriptor!=100+zeroExtend(expected))
            $fatal(1,"load order/descriptor mismatch");
        if (seen>0 && !dut.was_loaded(seen==1 ? 1 : 4))
            $fatal(1,"previous input not complete");
        seen <= seen+1;
        started_at <= cycle;
    endrule
    rule finish_input (dut.active && cycle>=started_at+3);
        dut.input_done;
    endrule
    mkAutoFSM(seq
        dut.write_config(7,107,True);
        dut.write_config(0,100,False);
        dut.write_config(4,104,True);
        dut.write_config(3,103,False);
        dut.write_config(1,101,True);
        dut.start;
        delay(40);
        action
            if (seen!=0 || dut.active || !dut.has_pending)
                $fatal(1,"full storage must prevent admission");
        endaction
        await(!dut.has_pending);
        action
            if (seen!=3 || !dut.was_loaded(1) || !dut.was_loaded(4) || !dut.was_loaded(7)
                || dut.was_started(0) || dut.was_started(3))
                $fatal(1,"lookahead did not skip execution-only contexts");
            $display("PASS independent load scheduler: three configs loaded while execution stayed at order zero");
        endaction
    endseq);
endmodule
