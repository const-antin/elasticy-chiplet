package PMUDoubleBufferTest;

import Vector::*;
import FIFOF::*;
import Parameters::*;
import Types::*;
import SynthBSV_PMU::*;
import PMUTokenDescriptor::*;
import CommitIfc::*;

// Two production PMU boundaries; the fixture supplies the inter-group drain
// controller, paced memory/copy links, late activations and two integer MACs.
// This is not the fabric scheduler or an implementation of banked contexts.
(* synthesize *)
module mkPMUDoubleBufferTest(Empty);
    let a <- mkSynthBSV_PMU(0,0,0,0);
    let b <- mkSynthBSV_PMU(0,1,0,0);
    FIFOF#(Tuple3#(PMUTokenDescriptor,UInt#(32),UInt#(32))) a_refs <- mkSizedFIFOF(2);
    FIFOF#(Tuple2#(PMUTokenDescriptor,UInt#(32))) b_refs <- mkSizedFIFOF(2);
    FIFOF#(ChannelMessageBits) copy_pipe <- mkSizedFIFOF(2);
    Vector#(2,FIFOF#(UInt#(32))) weights <- replicateM(mkSizedFIFOF(2));
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) serial <- mkReg(False);
    Reg#(Bool) slow <- mkReg(False);
    Reg#(Bool) stall <- mkReg(False);
    Reg#(Bool) deep <- mkReg(False);
    Reg#(Bool) rolling <- mkReg(False);
    Reg#(UInt#(32)) streams <- mkReg(1);
    Reg#(UInt#(32)) memory_gap <- mkReg(48);
    Reg#(UInt#(32)) request_period <- mkReg(5000);
    Reg#(UInt#(32)) jitter_margin <- mkReg(0);
    Reg#(Bool) a_configured <- mkReg(False);
    Reg#(UInt#(3)) b_phase <- mkReg(0); // configure, apply, active, drained, final
    Reg#(UInt#(32)) epoch <- mkReg(0);
    Reg#(UInt#(32)) reconfig_at <- mkReg(0);
    Reg#(UInt#(32)) resume_at <- mkReg(0);
    Reg#(UInt#(32)) retained <- mkReg(0);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) a_ref_count <- mkReg(0);
    Reg#(UInt#(32)) a_issued <- mkReg(0);
    Reg#(UInt#(32)) copied <- mkReg(0);
    Reg#(UInt#(32)) a_received <- mkReg(0);
    Reg#(UInt#(32)) b_ref_count <- mkReg(0);
    Reg#(UInt#(32)) b_issued <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) completed <- mkReg(0);
    Reg#(UInt#(32)) mem_next <- mkReg(0);
    Reg#(UInt#(32)) copy_next <- mkReg(0);
    Reg#(UInt#(32)) fill_start <- mkReg(0);
    Reg#(UInt#(32)) copy_start <- mkReg(0);
    Reg#(Bool) filling <- mkReg(False);
    Reg#(Bool) copying <- mkReg(False);
    Reg#(Bool) a_input_end <- mkReg(False);
    Reg#(Bool) a_token_end <- mkReg(False);
    Reg#(Bool) a_returned_end <- mkReg(False);
    Reg#(Bool) a_data_end <- mkReg(False);
    Reg#(Bool) b_input_end <- mkReg(False);
    Reg#(Bool) b_token_end <- mkReg(False);
    Reg#(Bool) b_returned_end <- mkReg(False);
    Reg#(Bool) b_data_end <- mkReg(False);
    Vector#(2,Reg#(UInt#(32))) mac_index <- replicateM(mkReg(0));
    Vector#(2,Reg#(UInt#(32))) mac_next <- replicateM(mkReg(0));
    Vector#(2,Reg#(UInt#(32))) mac_start <- replicateM(mkReg(0));
    Vector#(2,Reg#(UInt#(64))) sums <- replicateM(mkReg(0));
    Vector#(2,Reg#(Bool)) done <- replicateM(mkReg(False));
    Vector#(2,Reg#(Bool)) computing <- replicateM(mkReg(False));
    Reg#(UInt#(32)) triple_cycles <- mkReg(0);
    Reg#(UInt#(32)) triple_stores <- mkReg(0);
    Reg#(UInt#(32)) triple_copies <- mkReg(0);
    Vector#(2,Reg#(UInt#(32))) triple_macs <- replicateM(mkReg(0));
    Reg#(UInt#(32)) max_a <- mkReg(0);
    Reg#(UInt#(32)) max_b <- mkReg(0);
    Reg#(UInt#(32)) misses <- mkReg(0);
    PulseWire did_store <- mkPulseWire;
    PulseWire did_copy <- mkPulseWire;
    Vector#(2,PulseWire) did_mac <- replicateM(mkPulseWire);
    Reg#(Bool) triple_q <- mkReg(False);
    Reg#(Bool) store_q <- mkReg(False);
    Reg#(Bool) copy_q <- mkReg(False);
    Vector#(2,Reg#(Bool)) mac_q <- replicateM(mkReg(False));
    Bool triple = filling && copying && (computing[0] || computing[1]);
    UInt#(32) jobs = streams==1 ? 10 : 20;
    UInt#(32) total_tiles = jobs*64;
    UInt#(32) epoch_end = rolling ? jobs : (epoch+1)*2;
    UInt#(32) a_slots = deep || rolling || streams>1 ? 4 : 2;
    UInt#(32) a_live = (sent+63)/64 - copied/64;
    UInt#(32) b_live = (copied+63)/64 - completed;
    GlobalPortID gid = GlobalPortID {sid:StreamID {id:0,compute_type:ComputeType_PMU},pid:0};
    function UInt#(32) activation(UInt#(32) k);
        // Independent streams retain the original 5k period and late arrival.
        // Fixed round-robin issue follows this known arrival order.
        return 4096+(k/streams)*request_period+(k%streams)*(request_period/streams)
            +2000+((k/streams)%3)*64+254;
    endfunction
    function SynthPMUConfig epochConfig(UInt#(32) generation);
        SynthPMUConfig c=unpack(0);
        c.new_rank=tagged Valid 1;
        c.new_evict_priority=tagged Valid truncate(generation+1);
        c.capacity=SynthPMUCapacityConfig {limit:2,unit:1,tiles:False,
            rank:1,accum:False,exempt:False,refunds:True,pool:False};
        return c;
    endfunction
    function ChannelMessageBits endMessage();
        return pack(ChannelMessage {id:gid,body:tagged Tag_EndToken});
    endfunction
    rule tick; cycle<=cycle+1; endrule
    rule observe_capacity;
        if (a_live>a_slots || b_live>2 || copied>a_received || a_received>sent || received>copied || completed*64>received)
            $fatal(1,"DOUBLE capacity/order invariant sent=%0d copied=%0d received=%0d completed=%0d A=%0d B=%0d",sent,copied,received,completed,a_live,b_live);
        max_a<=max(max_a,a_live); max_b<=max(max_b,b_live);
        triple_q<=triple;
    endrule
    // Sample phase state before its updates and handshake pulses after them in
    // separate rules. Count the paired samples next cycle, avoiding any
    // instrumentation-induced ordering between independent datapath rules.
    rule sample_activity;
        store_q<=did_store; copy_q<=did_copy;
        for (Integer p=0;p<2;p=p+1) mac_q[p]<=did_mac[p];
    endrule
    rule count_overlap(triple_q);
        triple_cycles<=triple_cycles+1;
        if (store_q) triple_stores<=triple_stores+1;
        if (copy_q) triple_copies<=triple_copies+1;
        for (Integer p=0;p<2;p=p+1)
            if (mac_q[p]) triple_macs[p]<=triple_macs[p]+1;
    endrule
    rule options(cycle==0);
        let s <- $test$plusargs("serial"); serial<=s;
        let l <- $test$plusargs("slow"); slow<=l;
        let h <- $test$plusargs("stall"); stall<=h;
        let d <- $test$plusargs("deep"); deep<=d;
        let r <- $test$plusargs("rolling"); rolling<=r;
        let two <- $test$plusargs("two-streams");
        let four <- $test$plusargs("four-streams");
        streams<=four ? 4 : (two ? 2 : 1);
        let fast <- $test$plusargs("fast-memory"); memory_gap<=fast ? 32 : 48;
        let paced <- $test$plusargs("paced");
        request_period<=paced ? 8192 : 5000;
        // One-time startup margin covers the modeled 0/64/128-cycle jitter.
        // It is not inserted between kernels or appended to completion.
        jitter_margin<=paced ? 128 : 0;
    endrule
    rule grants;
        a.offchip_read_credit_grant(True); a.offchip_write_credit_grant(True);
        b.offchip_read_credit_grant(True); b.offchip_write_credit_grant(True);
    endrule
    rule watchdog(cycle==150000);
        $fatal(1,"DOUBLE timeout phase=%0d epoch=%0d sent=%0d copied=%0d received=%0d completed=%0d Aends=%0d%0d%0d%0d Bends=%0d%0d%0d%0d",b_phase,epoch,sent,copied,received,completed,a_input_end,a_token_end,a_returned_end,a_data_end,b_input_end,b_token_end,b_returned_end,b_data_end);
    endrule
    rule configure_a(cycle==2);
        let cfg=epochConfig(0);
        cfg.capacity.limit=a_slots;
        a.configure(cfg);
        $display("DOUBLE_CONFIG unit=A epoch=0 cycle=%0d",cycle);
    endrule
    rule apply_a(!a_configured && cycle>2);
        a.configuration_applied; a_configured<=True;
    endrule
    rule configure_b(b_phase==0 && cycle>=2 && cycle>=resume_at);
        if (epoch!=0 && (completed!=epoch*2 || received!=epoch*128 || !b_data_end
            || !b_returned_end || weights[0].notEmpty || weights[1].notEmpty || copying))
            $fatal(1,"DOUBLE B reconfigured before complete retirement");
        b.configure(epochConfig(epoch));
        reconfig_at<=cycle;
        b_input_end<=False; b_token_end<=False; b_returned_end<=False; b_data_end<=False;
        b_phase<=1;
        $display("DOUBLE_CONFIG unit=B epoch=%0d cycle=%0d a_live=%0d",epoch,cycle,a_live);
    endrule
    rule apply_b(b_phase==1);
        b.configuration_applied; b_phase<=2;
    endrule
    // A's reservation stays owned until the last copied beat is accepted by B.
    // This is stricter than releasing it when the core reads into its pipeline.
    Bool may_store = a_configured && sent<total_tiles && cycle>=mem_next
        && sent/64 < copied/64+a_slots
        && (!serial || (sent/64==completed && cycle>=activation(completed)));
    rule offer_memory(may_store);
        a.data_in.datain(pack(ChannelMessage {id:gid,body:tagged Tag_Data tuple3(
            tagged Tag_Tile zeroExtend(pack(sent+1)),sent%64==63 ? 1 : 0,0)}));
    endrule
    rule accept_memory(may_store && a.data_in.accept);
        if (deep && sent!=0 && cycle!=mem_next)
            $fatal(1,"DOUBLE prefetch cadence gap index=%0d cycle=%0d expected=%0d",sent,cycle,mem_next);
        if (sent%64==0) begin fill_start<=cycle; filling<=True; end
        if (sent%64==63) begin
            filling<=False;
            $display("DOUBLE_EVENT lane=HBM_to_A kernel=%0d start=%0d end=%0d",sent/64,fill_start,cycle+1);
        end
        did_store.send;
        sent<=sent+1; mem_next<=cycle+memory_gap;
    endrule
    rule offer_a_end(sent==total_tiles && !a_input_end); a.data_in.datain(endMessage); endrule
    rule accept_a_end(sent==total_tiles && !a_input_end && a.data_in.accept); a_input_end<=True; endrule
    rule capture_a_ref(a_configured &&& a.token_out.dataout matches tagged Valid .bits);
        ChannelMessage cm=unpack(bits);
        if (cm.body matches tagged Tag_EndToken) begin
            if (a_ref_count!=jobs || a_token_end) $fatal(1,"DOUBLE A End order");
            a_token_end<=True;
        end else if (compactPMUToken(bits) matches tagged Valid .desc) begin
            if (desc.payload matches tagged Reference .*) begin
                a_refs.enq(tuple3(desc,a_ref_count,cycle)); a_ref_count<=a_ref_count+1;
            end else $fatal(1,"DOUBLE A expected reference");
        end else $fatal(1,"DOUBLE A invalid token");
        a.token_out.ack;
    endrule
    Bool may_copy = b_phase==2 && completed<epoch_end && !copying && a_issued<epoch_end
        && a_issued<completed+2 && (!serial || a_issued==completed);
    rule offer_a_ref(may_copy);
        a.token_in.datain(expandPMUToken(tpl_1(a_refs.first)));
    endrule
    rule accept_a_ref(may_copy && a.token_in.accept);
        match {.desc,.job,.born}=a_refs.first;
        if (job!=a_issued) $fatal(1,"DOUBLE A reference order");
        if (epoch!=0 && born<reconfig_at) begin
            retained<=retained+1;
            $display("DOUBLE_RETAIN kernel=%0d born=%0d reconfig=%0d used=%0d",job,born,reconfig_at,cycle);
        end
        a_refs.deq; a_issued<=a_issued+1; copying<=True; copy_start<=cycle;
    endrule
    rule offer_a_return_end(a_token_end && a_issued==jobs && !copying && !a_returned_end);
        a.token_in.datain(endMessage);
    endrule
    rule accept_a_return_end(a_token_end && a_issued==jobs && !copying && !a_returned_end && a.token_in.accept);
        a_returned_end<=True;
    endrule
    rule capture_copy(a_configured &&& a.data_out.dataout matches tagged Valid .bits);
        ChannelMessage cm=unpack(bits);
        if (cm.body matches tagged Tag_EndToken) begin
            if (a_received!=total_tiles || a_data_end) $fatal(1,"DOUBLE premature A data End");
            a_data_end<=True;
        end else begin
            copy_pipe.enq(bits);
            a_received<=a_received+1;
        end
        a.data_out.ack;
    endrule
    Bool may_forward = b_phase==2 && copying && cycle>=copy_next;
    rule offer_copy(may_forward); b.data_in.datain(copy_pipe.first); endrule
    rule accept_copy(may_forward && b.data_in.accept);
        ChannelMessage cm=unpack(copy_pipe.first);
        if (cm.body matches tagged Tag_Data {tagged Tag_Tile .t,.st,.tst}) begin
            if (t!=zeroExtend(pack(copied+1)) || st!=(copied%64==63 ? 1 : 0) || tst!=0)
                $fatal(1,"DOUBLE corrupt A->B transfer index=%0d",copied);
        end else $fatal(1,"DOUBLE expected copied tile");
        if (copied%64==63) begin
            copying<=False;
            $display("DOUBLE_EVENT lane=A_to_B kernel=%0d start=%0d end=%0d",copied/64,copy_start,cycle+1);
        end
        did_copy.send;
        copy_pipe.deq; copied<=copied+1; copy_next<=cycle+32;
    endrule
    // The control closes B after each pair. Rolling mode keeps both PMUs
    // configured, recycles individual slots, and closes only after the final job.
    rule offer_b_end(b_phase==2 && copied==epoch_end*64 && !b_input_end);
        b.data_in.datain(endMessage);
    endrule
    rule accept_b_end(b_phase==2 && copied==epoch_end*64 && !b_input_end && b.data_in.accept);
        b_input_end<=True;
    endrule
    rule capture_b_ref(b_phase==2 &&& b.token_out.dataout matches tagged Valid .bits);
        ChannelMessage cm=unpack(bits);
        if (cm.body matches tagged Tag_EndToken) begin
            if (b_ref_count!=epoch_end || b_token_end) $fatal(1,"DOUBLE B token End order");
            b_token_end<=True;
        end else if (compactPMUToken(bits) matches tagged Valid .desc) begin
            if (desc.payload matches tagged Reference .*) begin
                b_refs.enq(tuple2(desc,b_ref_count)); b_ref_count<=b_ref_count+1;
            end else $fatal(1,"DOUBLE B expected reference");
        end else $fatal(1,"DOUBLE B invalid token");
        b.token_out.ack;
    endrule
    Bool may_read = b_phase==2 && b_issued<epoch_end && b_issued==completed
        && cycle>=activation(b_issued) && cycle>=activation(0)+jitter_margin && (!stall || cycle>=20000);
    rule offer_b_ref(may_read); b.token_in.datain(expandPMUToken(tpl_1(b_refs.first))); endrule
    rule accept_b_ref(may_read && b.token_in.accept);
        if (tpl_2(b_refs.first)!=b_issued) $fatal(1,"DOUBLE B reference order");
        $display("DOUBLE_ACTIVATION kernel=%0d ready=%0d replay=%0d",b_issued,activation(b_issued),cycle);
        b_refs.deq; b_issued<=b_issued+1;
    endrule
    rule offer_b_return_end(b_phase==2 && b_token_end && b_issued==epoch_end && !b_returned_end);
        b.token_in.datain(endMessage);
    endrule
    rule accept_b_return_end(b_phase==2 && b_token_end && b_issued==epoch_end && !b_returned_end && b.token_in.accept);
        b_returned_end<=True;
    endrule
    rule receive_b(b_phase==2 &&& b.data_out.dataout matches tagged Valid .bits);
        ChannelMessage cm=unpack(bits);
        if (cm.body matches tagged Tag_EndToken) begin
            if (received!=epoch_end*64 || b_data_end) $fatal(1,"DOUBLE B data End order");
            b_data_end<=True;
        end else if (cm.body matches tagged Tag_Data {tagged Tag_Tile .t,.st,.tst}) begin
            if (t!=zeroExtend(pack(received+1)) || st!=(received%64==63 ? 1 : 0) || tst!=0)
                $fatal(1,"DOUBLE stale/corrupt B replay index=%0d",received);
            Bit#(1) p=truncate(pack(received));
            weights[p].enq(truncate(unpack(t))); received<=received+1;
        end else $fatal(1,"DOUBLE unexpected B data");
        b.data_out.ack;
    endrule
    for (Integer p=0;p<2;p=p+1) begin
        rule mac(!done[p] && cycle>=mac_next[p] && completed<jobs);
            let w=weights[p].first; weights[p].deq;
            UInt#(32) i=mac_index[p]*2+fromInteger(p);
            UInt#(32) act=completed+i+1;
            UInt#(64) product=zeroExtend(w)*zeroExtend(act);
            sums[p]<=sums[p]+product;
            if (mac_index[p]==0) begin mac_start[p]<=cycle; computing[p]<=True; end
            if (mac_index[p]==31) begin
                computing[p]<=False; done[p]<=True;
                $display("DOUBLE_EVENT lane=TP%0d kernel=%0d start=%0d end=%0d",p,completed,mac_start[p],cycle+1);
                $display("DOUBLE_PARTIAL kernel=%0d partition=%0d value=%0d",completed,p,sums[p]+product);
            end
            did_mac[p].send;
            mac_index[p]<=mac_index[p]+1; mac_next[p]<=cycle+(slow ? 128 : 64);
        endrule
    end
    rule result(done[0] && done[1]);
        UInt#(64) expected=0;
        for (Integer i=0;i<64;i=i+1)
            expected=expected+zeroExtend(completed*64+fromInteger(i)+1)*zeroExtend(completed+fromInteger(i)+1);
        if (sums[0]+sums[1]!=expected) $fatal(1,"DOUBLE incorrect tensor-parallel result kernel=%0d",completed);
        UInt#(32) deadline=4096+(completed/streams+1)*request_period+(completed%streams)*(request_period/streams);
        if (cycle>deadline) misses<=misses+1;
        $display("DOUBLE_RESULT kernel=%0d value=%0d cycle=%0d deadline=%0d",completed,sums[0]+sums[1],cycle,deadline);
        completed<=completed+1;
        for (Integer p=0;p<2;p=p+1) begin done[p]<=False; sums[p]<=0; mac_index[p]<=0; end
    endrule
    rule drain_b(b_phase==2 && completed==epoch_end && b_data_end && b_returned_end
                 && !b_refs.notEmpty
                 && !weights[0].notEmpty && !weights[1].notEmpty);
        $display("DOUBLE_DRAIN epoch=%0d cycle=%0d a_live=%0d",epoch,cycle,a_live);
        if (rolling || epoch+1==jobs/2) b_phase<=4;
        else begin
            // Real quiescent gap in B; A continues to prefetch/retain references.
            epoch<=epoch+1; resume_at<=cycle+128; b_phase<=0;
        end
    endrule
    rule check_stalled_capacity(stall && cycle==16000);
        if (sent!=256 || copied!=128 || completed!=0 || a_live!=2 || b_live!=2)
            $fatal(1,"DOUBLE four-slot backpressure failed sent=%0d copied=%0d completed=%0d",sent,copied,completed);
        $display("DOUBLE_FULL cycle=%0d A=%0d B=%0d sent=%0d copied=%0d",cycle,a_live,b_live,sent,copied);
    endrule
    rule finish(b_phase==4 && a_data_end && a_returned_end && !a_refs.notEmpty);
        if (copy_pipe.notEmpty || !a_input_end || !a_token_end || !b_input_end || !b_token_end)
            $fatal(1,"DOUBLE incomplete close or residual copy data");
        if (sent!=total_tiles || a_received!=total_tiles || copied!=total_tiles || received!=total_tiles || a_ref_count!=jobs || b_ref_count!=jobs || completed!=jobs)
            $fatal(1,"DOUBLE final count mismatch");
        if (!serial && ((!rolling && retained<4) || (streams==1 && !rolling && max_a!=a_slots) || max_b!=2 || triple_cycles==0 || triple_stores==0 || triple_copies==0 || triple_macs[0]+triple_macs[1]==0))
            $fatal(1,"DOUBLE missing retention/capacity/useful-overlap coverage retained=%0d A=%0d B=%0d triple=%0d stores=%0d copies=%0d macs=%0d",retained,max_a,max_b,triple_cycles,triple_stores,triple_copies,triple_macs[0]+triple_macs[1]);
        if (streams==1 && !serial && !slow && !stall && misses!=0) $fatal(1,"DOUBLE fast overlap missed deadline");
        if (serial && triple_cycles!=0) $fatal(1,"DOUBLE serial control overlapped");
        $display("DOUBLE_PASS cycles=%0d kernels=%0d A_configs=1 B_configs=%0d A_slots=%0d B_slots=2 rolling=%0d streams=%0d memory_gap=%0d mac_gap=%0d request_period=%0d jitter_margin=%0d retained=%0d triple_cycles=%0d triple_stores=%0d triple_copies=%0d triple_macs=%0d max_A=%0d max_B=%0d misses=%0d",cycle,jobs,epoch+1,a_slots,pack(rolling),streams,memory_gap,(slow ? 128 : 64),request_period,jitter_margin,retained,triple_cycles,triple_stores,triple_copies,triple_macs[0]+triple_macs[1],max_a,max_b,misses);
        $finish(0);
    endrule
endmodule
endpackage
