package ChipletTensorParallelTest;

// RTL experiment: the real IO -> Meta -> Meta -> Meta -> PMU group,
// external AddressStream memory responses, token handshakes, and regular PMU
// store/replay. The fixture supplies a paced activation link and integer MAC.
import Reconfigurable_IO_3META_PMU::*;
import Reconfigurable_Any::*;
import AddressStream::*;
import Configs::*;
import Parameters::*;
import Types::*;
import Vector::*;
import GetPut::*;
import FIFOF::*;
import RegFile::*;
import Connectable::*;
import CommitToFIFO::*;
import CommitIfc::*;
import ClientServer::*;
import PMUSpillPort::*;
import HandshakeTypes::*;
import InterconnectTypes::*;

(* synthesize *)
module mkChipletTensorParallelTest(Empty);
    Location loc = Location {x:1,y:0};
    StreamID sid = StreamID {id:0,compute_type:ComputeType_IO};
    GlobalPortID gid = GlobalPortID {sid:sid,pid:1};
    let dut <- mkReconfigurableIO_3META_PMU(loc, Location {x:0,y:2}, 0);
    // Registered input queues break combinational accept/ack paths around
    // the external token loop while preserving the actual handshake protocol.
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) sources <- replicateM(mkFIFOF);
    for (Integer p=0; p<valueOf(NUM_PORTS); p=p+1) begin
        rule offer_input;
            dut.recvs[p].datain(sources[p].first);
        endrule
        rule retire_input (dut.recvs[p].accept);
            sources[p].deq;
        endrule
    end
    // Registered endpoints isolate data capture/ack from controller state.
    // Acknowledge only an actually offered flit, preserving commit semantics.
    Vector#(NUM_PORTS, FIFOF#(DataWithPTarget)) outputs <- replicateM(mkFIFOF);
    for (Integer p=0; p<valueOf(NUM_PORTS); p=p+1) begin
        rule capture_output;
            outputs[p].enq(dut.sends[p].dataout);
            dut.sends[p].ack;
        endrule
    end
    FIFOF#(ResponseChannel) responses <- mkFIFOF;
    rule request_compute;
        let rq <- dut.public_output_handshakes[0].get_next_request_to_scheduler;
        if (rq matches tagged Tag_Request .r)
            responses.enq(tagged Tag_Response Response {request:r,location:Location {x:2,y:1}});
    endrule
    rule respond_compute;
        dut.public_output_handshakes[0].put_response(responses.first);
        responses.deq;
    endrule
    // The token loop uses the group's actual input/output handshake pair.
    rule request_token;
        let rq <- dut.public_output_handshakes[1].get_next_request_to_scheduler;
        if (rq matches tagged Tag_Request .r)
            sources[1].enq(pack(ChannelMessage {id:r.request_id,
                body:tagged Tag_Request ChannelMessageRequestType {location:r.location,
                    ctr:r.ctr, requester_port:r.requester_port,target_location:r.target_location}}));
    endrule
    rule respond_token;
        let r <- dut.get_port_responses[1].get_port_response;
        dut.public_output_handshakes[1].put_response(r);
    endrule
    rule grants;
        dut.offchip_read_credit_grant(dut.offchip_read_credit_wanted);
        dut.offchip_write_credit_grant(dut.offchip_write_credit_wanted);
    endrule

    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) fast <- mkReg(False);
    Reg#(Bool) prefetch <- mkReg(False);
    Reg#(Bool) early <- mkReg(False);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) requested <- mkReg(0);
    FIFOF#(AddressRequest) pending <- mkFIFOF;
    Reg#(UInt#(32)) mem_next <- mkReg(0);
    Reg#(UInt#(32)) completed <- mkReg(0);
    Reg#(UInt#(32)) delivered <- mkReg(0);
    Reg#(UInt#(32)) tx_until <- mkReg(0);
    Reg#(UInt#(32)) tx_start <- mkReg(0);
    Reg#(Bool) transmitting <- mkReg(False);
    Reg#(UInt#(32)) mem_start <- mkReg(0);
    Reg#(UInt#(32)) ref_count <- mkReg(0);
    Reg#(UInt#(32)) issued <- mkReg(0);
    FIFOF#(ChannelMessageBits) tokens <- mkSizedFIFOF(2);
    Reg#(Bool) data_end <- mkReg(False);
    Reg#(Bool) token_end <- mkReg(False);
    Reg#(Bool) token_end_returned <- mkReg(False);
    // Fixed, bounded activation inbox for the ten offered vectors. The source
    // cadence never changes when compute falls behind; backlog remains visible.
    RegFile#(Bit#(10), UInt#(32)) activations <- mkRegFileFull;
    Reg#(UInt#(32)) act_job <- mkReg(0);
    Reg#(UInt#(32)) act_ready_count <- mkReg(0);
    Reg#(UInt#(7)) act_index <- mkReg(0);
    Reg#(UInt#(32)) act_next <- mkReg(0);
    Reg#(UInt#(32)) act_start <- mkReg(0);
    Reg#(Bool) receiving <- mkReg(False);
    Reg#(UInt#(7)) replay_index <- mkReg(0);
    Reg#(UInt#(32)) replay_job <- mkReg(0);
    Vector#(2, FIFOF#(UInt#(32))) weights <- replicateM(mkSizedFIFOF(32));
    Vector#(2, Reg#(UInt#(6))) compute_index <- replicateM(mkReg(0));
    Vector#(2, Reg#(UInt#(32))) mac_next <- replicateM(mkReg(0));
    Vector#(2, Reg#(UInt#(32))) compute_start <- replicateM(mkReg(0));
    Vector#(2, Reg#(UInt#(64))) result <- replicateM(mkReg(0));
    Vector#(2, Reg#(Bool)) done <- replicateM(mkReg(False));
    Vector#(2, Reg#(Bool)) computing <- replicateM(mkReg(False));
    Reg#(UInt#(32)) overlap_cycles <- mkReg(0);
    Reg#(UInt#(32)) dual_compute_cycles <- mkReg(0);
    Reg#(Bool) filling <- mkReg(False);
    Reg#(UInt#(32)) max_slots <- mkReg(0);

    rule tick;
        cycle <= cycle+1;
    endrule
    rule count_overlap (filling && (computing[0] || computing[1]));
        overlap_cycles <= overlap_cycles+1;
    endrule
    rule count_dual (computing[0] && computing[1]);
        dual_compute_cycles <= dual_compute_cycles+1;
    endrule
    rule watchdog (cycle == 200000);
        $fatal(1,"TP timeout sent=%0d refs=%0d issued=%0d completed=%0d delivered=%0d",sent,ref_count,issued,completed,delivered);
    endrule
    rule options (cycle == 0);
        let f <- $test$plusargs("fast"); fast <= f;
        let p <- $test$plusargs("prefetch"); prefetch <= p;
        let e <- $test$plusargs("early"); early <= e;
    endrule
    rule configure (cycle == 2);
        AddressStreamCfg a = defaultAddressStreamCfg();
        a.shape[6]=10; a.shape[7]=64;
        a.stride[6]=512; a.stride[7]=8;
        a.bits_per_beat=64;
        BufferizeConfig b = unpack(0);
        b.rank=1; b.storage_limit=2;
        b.data_input_idx=0; b.data_output_idx=0;
        b.token_input_idx=1; b.token_output_idx=1;
        b.passthrough=False;
        Vector#(NUM_PORTS, Maybe#(TargetLoc)) targets=replicate(tagged Invalid);
        targets[0]=tagged Valid TargetLoc {gpid:GlobalPortID {sid:StreamID {id:1,compute_type:ComputeType_PMU},pid:0},location:Location {x:2,y:1}};
        targets[1]=tagged Valid TargetLoc {gpid:gid,location:loc};
        dut.write_config(ReconfigurableIO_3META_PMU_Config {
            io1:tagged Valid tagged Tag_AddressStream a,
            mu1:tagged Invalid,mu2:tagged Invalid,mu3:tagged Invalid,
            pmu1:tagged Valid tagged Tag_Bufferize b,
            id:sid,ready:True,targets:targets,placement:tagged Valid loc,order_index:0},True);
    endrule
    rule start (cycle == 3);
        dut.start;
        configured <= True;
        $display("TP_CONFIG kernels=10 partitions=2 words_per_partition=32 period=5000 epoch=4096 mem_gap=48 fast=%0d prefetch=%0d early=%0d",fast,prefetch,early);
    endrule
    // Demand mode cannot fetch a vector before its activation arrives.
    // Prefetch mode may reserve current plus next weights (including replay).
    rule memory_request (configured && requested < 640
        && requested/64 < completed + (prefetch ? 2 : 1)
        && (prefetch || requested/64 < act_ready_count));
        let req <- dut.memory_requests.get;
        pending.enq(req);
        requested <= requested+1;
    endrule
    rule memory_response (configured && sent < 640 && cycle >= mem_next
        && sent/64 < completed + (prefetch ? 2 : 1)
        && (prefetch || sent/64 < act_ready_count));
        let req = pending.first; pending.deq;
        if (req.write || req.address != zeroExtend(sent)*8 || req.bits != 64)
            $fatal(1,"TP bad DMA at word %0d",sent);
        dut.memory_responses.put(zeroExtend(pack(sent+1)));
        if (sent%64 == 0) begin
            mem_start <= cycle;
            filling <= True;
            UInt#(32) live = sent/64+1-completed;
            if (live > max_slots) max_slots <= live;
        end
        if (sent%64 == 63) begin
            filling <= False;
            $display("TP_EVENT lane=weight_DMA kernel=%0d start=%0d end=%0d",sent/64,mem_start,cycle+1);
        end
        sent <= sent+1;
        mem_next <= cycle+48;
    endrule
    rule capture_token;
        let out = outputs[1].first; outputs[1].deq;
        ChannelMessage m = unpack(out.data);
        if (m.body matches tagged Tag_Data {.d,.st,.tst}) begin
            if (d matches tagged Tag_Ref {.addr,.*}) begin
                m.body=tagged Tag_Data tuple3(tagged Tag_Ref tuple2(addr,True),st,tst);
                ref_count <= ref_count+1;
                $display("TP_READY kernel=%0d cycle=%0d",ref_count,cycle);
            end else $fatal(1,"TP expected reference");
        end
        if (m.body matches tagged Tag_EndToken) token_end <= True;
        tokens.enq(pack(m));
    endrule
    rule launch_activation (configured && act_job < 10 && !receiving
        && cycle >= 4096 + act_job*5000 + (early ? 0 : 2000 + (act_job%3)*64));
        receiving <= True;
        act_index <= 0;
        act_next <= cycle+1;
        act_start <= cycle;
    endrule
    rule receive_activation (receiving && cycle >= act_next);
        activations.upd(truncate(pack(act_job*64+zeroExtend(act_index))), act_job%7+1+zeroExtend(act_index));
        act_next <= cycle+4;
        act_index <= act_index+1;
        if (act_index == 63) begin
            receiving <= False;
            act_ready_count <= act_ready_count+1;
            act_job <= act_job+1;
            $display("TP_EVENT lane=activation_RX kernel=%0d start=%0d end=%0d",act_job,act_start,cycle+1);
        end
    endrule
    rule replay_token (issued < act_ready_count && issued == completed && tokens.notEmpty);
        ChannelMessage m = unpack(tokens.first);
        if (m.body matches tagged Tag_Data .d) begin
            sources[1].enq(tokens.first);
            tokens.deq;
            issued <= issued+1;
        end
    endrule
    rule return_token_end (issued == 10 && tokens.notEmpty);
        ChannelMessage m = unpack(tokens.first);
        if (m.body matches tagged Tag_EndToken) begin
            sources[1].enq(tokens.first);
            tokens.deq;
            token_end_returned <= True;
        end else $fatal(1,"TP extra token");
    endrule
    // Actual PMU replay feeds two bounded endpoints. Each owns a disjoint
    // weight shard and computes a partial dot product on the shared activation.
    rule demux_replay;
        let out = outputs[0].first; outputs[0].deq;
        ChannelMessage m = unpack(out.data);
        if (m.body matches tagged Tag_Data {.d,.st,.tst}) begin
            if (d matches tagged Tag_Tile .t) begin
                UInt#(32) w = unpack(truncate(t));
                if (replay_job >= act_ready_count || w != replay_job*64+zeroExtend(replay_index)+1)
                    $fatal(1,"TP bad weight/readiness k=%0d i=%0d w=%0d",replay_job,replay_index,w);
                if (replay_index < 32) weights[0].enq(w);
                else weights[1].enq(w);
                replay_index <= replay_index == 63 ? 0 : replay_index+1;
                if (replay_index == 63) replay_job <= replay_job+1;
            end else $fatal(1,"TP expected tile");
        end
        if (m.body matches tagged Tag_EndToken) data_end <= True;
    endrule
    for (Integer p=0; p<2; p=p+1) begin
        rule mac (!done[p] && !transmitting && cycle >= mac_next[p]);
            let w = weights[p].first; weights[p].deq;
            if (completed >= act_ready_count || issued != completed+1
                || w != completed*64+fromInteger(p*32)+zeroExtend(compute_index[p])+1)
                $fatal(1,"TP partition %0d readiness/weight failure",p);
            UInt#(64) sum = result[p] + zeroExtend(w)*zeroExtend(activations.sub(truncate(pack(completed*64+fromInteger(p*32)+zeroExtend(compute_index[p])))));
            result[p] <= sum;
            mac_next[p] <= cycle+(fast ? 64 : 128);
            compute_index[p] <= compute_index[p]+1;
            computing[p] <= compute_index[p] != 31;
            if (compute_index[p] == 0) compute_start[p] <= cycle;
            if (compute_index[p] == 31) begin
                done[p] <= True;
                $display("TP_EVENT lane=compute_%0d kernel=%0d start=%0d end=%0d",p,completed,compute_start[p],cycle+1);
                $display("TP_PARTIAL kernel=%0d partition=%0d value=%0d",completed,p,sum);
            end
        endrule
    end
    rule reduce_results (done[0] && done[1] && !transmitting);
        let sum = result[0]+result[1];
        completed <= completed+1;
        transmitting <= True;
        tx_until <= cycle+256;
        tx_start <= cycle;
        $display("TP_RESULT kernel=%0d value=%0d cycle=%0d",completed,sum,cycle);
    endrule
    rule transmit_result (transmitting && cycle >= tx_until);
        transmitting <= False;
        delivered <= delivered+1;
        for (Integer p=0; p<2; p=p+1) begin
            done[p] <= False;
            result[p] <= 0;
            compute_index[p] <= 0;
        end
        $display("TP_EVENT lane=reduction_TX kernel=%0d start=%0d end=%0d",delivered,tx_start,cycle);
        $display("TP_DELIVER kernel=%0d cycle=%0d deadline=%0d",delivered,cycle,4096+(delivered+1)*5000);
    endrule
    rule finish (delivered == 10 && data_end && token_end && token_end_returned && dut.is_finished);
        if (sent != 640 || ref_count != 10 || issued != 10 || completed != 10
            || replay_job != 10 || act_ready_count != 10 || max_slots > (prefetch ? 2 : 1))
            $fatal(1,"TP count/capacity mismatch");
        if (!prefetch && overlap_cycles != 0) $fatal(1,"TP unexpected overlap");
        if (prefetch && overlap_cycles == 0) $fatal(1,"TP no prefetch overlap");
        if (dual_compute_cycles == 0) $fatal(1,"TP no parallel compute");
        $display("TP_PASS cycles=%0d kernels=%0d overlap_cycles=%0d dual_compute_cycles=%0d max_slots=%0d",cycle,completed,overlap_cycles,dual_compute_cycles,max_slots);
        $finish(0);
    endrule
endmodule
endpackage
