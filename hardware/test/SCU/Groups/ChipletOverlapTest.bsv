package ChipletOverlapTest;

// Bluesim experiment: the real IO -> Meta -> Meta -> Meta -> PMU group,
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
module mkChipletOverlapTest(Empty);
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
    Reg#(Bool) serial <- mkReg(False);
    Reg#(Bool) one_slot <- mkReg(False);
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
    RegFile#(Bit#(6), UInt#(32)) activations <- mkRegFileFull;
    Reg#(Bool) receiving <- mkReg(False);
    Reg#(Bool) act_ready <- mkReg(False);
    Reg#(UInt#(7)) act_index <- mkReg(0);
    Reg#(UInt#(32)) act_next <- mkReg(0);
    Reg#(UInt#(32)) act_start <- mkReg(0);
    Reg#(UInt#(32)) previous <- mkReg(0);
    Reg#(UInt#(7)) compute_index <- mkReg(0);
    Reg#(UInt#(32)) mac_next <- mkReg(0);
    Reg#(UInt#(32)) compute_start <- mkReg(0);
    Reg#(UInt#(64)) result <- mkReg(0);
    Reg#(UInt#(32)) overlap_cycles <- mkReg(0);
    Reg#(Bool) computing <- mkReg(False);
    Reg#(Bool) filling <- mkReg(False);
    Reg#(UInt#(32)) max_slots <- mkReg(0);

    rule tick;
        cycle <= cycle+1;
    endrule
    rule count_overlap (filling && computing);
        overlap_cycles <= overlap_cycles+1;
    endrule
    rule watchdog (cycle == 200000);
        $fatal(1,"OVERLAP timeout sent=%0d refs=%0d issued=%0d complete=%0d delivered=%0d end=%0d",sent,ref_count,issued,completed,delivered,data_end);
    endrule
    rule options (cycle == 0);
        let s <- $test$plusargs("serial"); serial <= s;
        let o <- $test$plusargs("one-slot"); one_slot <= o;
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
        $display("OVERLAP_CONFIG kernels=10 words=64 mem_gap=64 mac_gap=64 link_latency=256 activation_gap=4 serial=%0d one_slot=%0d",serial,one_slot);
    endrule
    // Only accept memory requests for the current/next reserved vector. No
    // unbounded response queue hides a third prefetched kernel.
    rule memory_request (configured && requested < 640
        && requested/64 < completed + (one_slot ? 1 : 2)
        && (!serial || requested/64 == delivered));
        let req <- dut.memory_requests.get;
        pending.enq(req);
        requested <= requested+1;
    endrule
    rule memory_response (configured && sent < 640 && cycle >= mem_next
        && sent/64 < completed + (one_slot ? 1 : 2)
        && (!serial || sent/64 == delivered));
        let req = pending.first; pending.deq;
        if (req.write || req.address != zeroExtend(sent)*8 || req.bits != 64)
            $fatal(1,"OVERLAP bad DMA address at word %0d: %0d",sent,req.address);
        dut.memory_responses.put(zeroExtend(pack(sent+1)));
        if (sent%64 == 0) begin
            mem_start <= cycle;
            filling <= True;
            UInt#(32) live = sent/64+1-completed;
            if (live > max_slots) max_slots <= live;
        end
        if (sent%64 == 63) begin
            filling <= False;
            $display("OVERLAP_EVENT lane=weight_DMA kernel=%0d start=%0d end=%0d",sent/64,mem_start,cycle+1);
        end
        sent <= sent+1;
        mem_next <= cycle+64;
    endrule
    rule capture_token;
        let out = outputs[1].first; outputs[1].deq;
        ChannelMessage m = unpack(out.data);
        if (m.body matches tagged Tag_Data {.d,.st,.tst}) begin
            if (d matches tagged Tag_Ref {.addr,.*}) begin
                m.body=tagged Tag_Data tuple3(tagged Tag_Ref tuple2(addr,True),st,tst);
                ref_count <= ref_count+1;
                $display("OVERLAP_READY kernel=%0d cycle=%0d",ref_count,cycle);
            end else $fatal(1,"OVERLAP expected reference");
        end
        if (m.body matches tagged Tag_EndToken) token_end <= True;
        tokens.enq(pack(m));
    endrule
    rule launch_activation (configured && delivered < 10 && delivered == completed
        && !receiving && !act_ready && !transmitting
        && (!serial || ref_count > delivered));
        receiving <= True;
        act_index <= 0;
        act_next <= cycle+256;
        act_start <= cycle;
    endrule
    rule receive_activation (receiving && cycle >= act_next);
        activations.upd(truncate(pack(act_index)), previous%7+1+zeroExtend(act_index));
        act_next <= cycle+4;
        act_index <= act_index+1;
        if (act_index == 63) begin
            receiving <= False;
            act_ready <= True;
            $display("OVERLAP_EVENT lane=activation_RX kernel=%0d start=%0d end=%0d",delivered,act_start,cycle+1);
        end
    endrule
    rule replay_token (act_ready && issued == completed && tokens.notEmpty);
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
        end else $fatal(1,"OVERLAP extra token");
    endrule
    rule consume (cycle >= mac_next && !transmitting);
        let out = outputs[0].first; outputs[0].deq;
        ChannelMessage m = unpack(out.data);
        if (m.body matches tagged Tag_Data {.d,.st,.tst}) begin
            if (d matches tagged Tag_Tile .t) begin
                UInt#(32) w = unpack(truncate(t));
                if (!act_ready || issued != completed+1 || w != completed*64+zeroExtend(compute_index)+1)
                    $fatal(1,"OVERLAP bad weight/readiness k=%0d i=%0d w=%0d",completed,compute_index,w);
                UInt#(64) sum = result + zeroExtend(w)*zeroExtend(activations.sub(truncate(pack(compute_index))));
                result <= compute_index == 63 ? 0 : sum;
                mac_next <= cycle+64;
                compute_index <= compute_index == 63 ? 0 : compute_index+1;
                computing <= compute_index != 63;
                if (compute_index == 0) compute_start <= cycle;
                if (compute_index == 63) begin
                    completed <= completed+1;
                    act_ready <= False;
                    transmitting <= True;
                    tx_until <= cycle+256;
                    tx_start <= cycle;
                    previous <= truncate(sum);
                    $display("OVERLAP_EVENT lane=compute kernel=%0d start=%0d end=%0d",completed,compute_start,cycle+1);
                    $display("OVERLAP_RESULT kernel=%0d value=%0d cycle=%0d",completed,sum,cycle);
                end
            end else $fatal(1,"OVERLAP expected tile");
        end
        if (m.body matches tagged Tag_EndToken) data_end <= True;
    endrule
    rule transmit_result (transmitting && cycle >= tx_until);
        transmitting <= False;
        delivered <= delivered+1;
        $display("OVERLAP_EVENT lane=result_TX kernel=%0d start=%0d end=%0d",delivered,tx_start,cycle);
    endrule
    rule finish (delivered == 10 && data_end && token_end && token_end_returned && dut.is_finished);
        if (sent != 640 || ref_count != 10 || issued != 10 || completed != 10 || max_slots > (one_slot ? 1 : 2))
            $fatal(1,"OVERLAP count/capacity mismatch");
        if ((serial || one_slot) && overlap_cycles != 0) $fatal(1,"OVERLAP unexpected overlap");
        if (!serial && !one_slot && overlap_cycles == 0) $fatal(1,"OVERLAP no prefetch overlap");
        $display("OVERLAP_PASS cycles=%0d kernels=%0d overlap_cycles=%0d max_slots=%0d",cycle,completed,overlap_cycles,max_slots);
        $finish(0);
    endrule
endmodule
endpackage
