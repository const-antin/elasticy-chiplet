import PMUSpillPort::*;
import InterconnectTypes::*;
import Reconfigurable_IO_3META_PMU::*;
import Reconfigurable_Any::*;
import AddressStream::*;
import Configs::*;
import Parameters::*;
import Types::*;
import Vector::*;
import GetPut::*;
import StmtFSM::*;
import FIFOF::*;
import HandshakeTypes::*;
import CommitIfc::*;

// Future static reads must finish while an earlier network-input context
// still waits for End and transport close. Execution ownership must not
// advance early. Exercise FIFO, linked/replay, and writer execution paths.
(* synthesize *)
module mkIOPmuAsyncFullPayloadTest(Empty);
    let dut <- mkReconfigurableIO_3META_PMU(Location {x:1,y:0}, Location {x:0,y:2}, 0);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) connected <- mkReg(False);
    Reg#(UInt#(8)) sent <- mkReg(0);
    Reg#(UInt#(4)) configs <- mkReg(0);
    Reg#(UInt#(16)) reads <- mkReg(0);
    Reg#(UInt#(8)) writes <- mkReg(0);
    Reg#(Bool) linked <- mkReg(False);
    Reg#(Bool) writer <- mkReg(False);
    Reg#(Bool) shortCase <- mkReg(False);
    Reg#(Bool) samePhase <- mkReg(False);
    FIFOF#(AddressRequest) memory <- mkFIFOF;
    GlobalPortID owner = GlobalPortID {sid: StreamID {id:0, compute_type: ComputeType_IO}, pid:0};

    Vector#(3,Reg#(UInt#(16))) received <- replicateM(mkReg(0));
    Vector#(3,Reg#(UInt#(2))) ends <- replicateM(mkReg(0));
    function UInt#(16) countFor(UInt#(2) k);
        return k==0 ? 64 : (k==1 ? (shortCase ? 64 : 1024) : (shortCase ? 64 : 1));
    endfunction
    function ReconfigurableIO_3META_PMU_Config configFor(UInt#(16) k);
        AddressStreamCfg c = defaultAddressStreamCfg();
        c.shape[7]=zeroExtend(countFor(truncate(k))); c.bits_per_beat=64; c.base=72+zeroExtend(k)*64; c.stride[7]=8;
        if(k==0 && writer) begin
            c.direction=tagged Write {input_idx:0};
            c.shape[7]=64;c.stride[7]=512;c.bits_per_beat=4096;c.base=65536;
        end
        BufferizeConfig b = unpack(0);
        b.data_input_idx=0; b.data_output_idx=0;
        b.token_input_idx=tagged Invalid; b.token_output_idx=tagged Invalid;
        b.rank=1; b.storage_limit=1024; b.passthrough=!(k==0 && linked);
        b.repeat_cfg=RepeatConfig{count:1,rank:1,promotes:False};
        Vector#(NUM_PORTS,Maybe#(TargetLoc)) dests=replicate(tagged Invalid);
        if(k!=0 || !writer) dests[0]=tagged Valid TargetLoc {
            gpid:GlobalPortID{sid:StreamID{id:41+k,compute_type:ComputeType_PMU},pid:0},
            location:Location{x:2,y:1}};
        return ReconfigurableIO_3META_PMU_Config {
`ifdef DAM_PHASED_CONFIG
            io1: k != 0 || writer ? tagged Valid tagged Tag_PhasedAddressStream PhasedAddressStreamCfg {phase:k==0 ? 0 : (k==1 || samePhase ? 1 : 9),stream:c} : tagged Invalid,
`else
            io1: k != 0 || writer ? tagged Valid tagged Tag_AddressStream c : tagged Invalid,
`endif
            pmu1: k==0 && writer ? tagged Invalid : tagged Valid tagged Tag_Bufferize b,
            mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
            id: StreamID {id:k, compute_type:ComputeType_IO}, ready: k != 0,
            targets: dests,
            placement: tagged Valid Location {x:1,y:0}, order_index:truncate(k)};
    endfunction

    rule tick;
        cycle <= cycle+1;
        if (cycle == 12000) $fatal(1, "input close timeout");
    endrule
    rule check_not_reconfigured;
        if ((cycle == 2900 || cycle == 3100) && configs != 1)
            $fatal(1, "next execution configuration started before input End/close");
        if(cycle==1900 && reads<countFor(1))
            $fatal(1,"future static reads did not fill before execution readiness");
    endrule
    rule grants;
        dut.offchip_read_credit_grant(dut.offchip_read_credit_wanted);
`ifdef DAM_PHASED_READS
        dut.offchip_read_grant_phase(dut.offchip_read_phase);
`endif
        dut.offchip_write_credit_grant(dut.offchip_write_credit_wanted);
        dut.context_transport_idle(cycle >= 3200, True);
    endrule
    rule count_config (dut.reconfig_applied);
        configs <= configs+1;
        $display("INPUT_CLOSE_CONFIG cycle=%0d ordinal=%0d",cycle,configs);
    endrule
    rule accept_readiness;
        let rsp <- dut.get_port_responses[0].get_port_response;
        if (rsp matches tagged Tag_Response .r) begin
            if (r.request.request_id != owner) $fatal(1,"wrong input handshake");
            connected <= True;
        end else $fatal(1,"input handshake rejected");
    endrule
    rule offer_input (connected && ((sent < 64 && cycle>=2500) || (sent == 64 && cycle >= 3000)));
        ChannelMessage cm = ChannelMessage {id:owner,body:tagged Tag_EndToken};
        if (sent < 64) cm.body = tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(sent)), sent == 63 ? 1 : 0, 0);
        dut.recvs[0].datain(pack(cm));
    endrule
    rule retire_input (connected && ((sent < 64 && cycle>=2500) || (sent == 64 && cycle >= 3000)) && dut.recvs[0].accept);
        sent <= sent+1;
        $display("INPUT_CLOSE_SENT cycle=%0d index=%0d",cycle,sent);
    endrule

    rule capture_request;
        let req<-dut.memory_requests.get;
        if(req.write) begin
`ifdef RAMULATOR_IO
            $fatal(1,"RAMULATOR_IO external request interface must be read-only");
`else
            if(!writer || writes>=64 || req.address!=65536+zeroExtend(writes)*512
                || req.bits!=4096 || req.data!=zeroExtend(pack(writes)))
                $fatal(1,"writer payload/address corrupted by prefetch");
            writes<=writes+1;
`endif
        end else begin
            if(reads>=countFor(1)+countFor(2) || req.address!=(reads<countFor(1) ? 136+zeroExtend(reads)*8 : 200+zeroExtend(reads-countFor(1))*8) || req.bits!=64)
                $fatal(1,"wrong future prefetch read");
            reads<=reads+1;memory.enq(req);
            $display("ASYNC_INPUT_CLOSE_READ cycle=%0d ordinal=%0d",cycle,reads);
        end
    endrule
    rule respond;
        let req=memory.first;memory.deq;
        dut.memory_responses.put(zeroExtend(pack(req.address)));
    endrule
    FIFOF#(RequestChannel) output_requests <- mkFIFOF;
    rule capture_output;
        let rq <- dut.public_output_handshakes[0].get_next_request_to_scheduler;
        output_requests.enq(rq);
    endrule
    rule reply_output;
        let rq=output_requests.first;output_requests.deq;
        if(rq matches tagged Tag_Request .x)
            dut.public_output_handshakes[0].put_response(tagged Tag_Response Response{request:x,location:x.target_location});
        else $fatal(1,"unexpected output handshake");
    endrule
    rule consume_output;
        let out=dut.sends[0].dataout;
        ChannelMessage cm=unpack(out.data);
        UInt#(2) k=truncate(cm.id.sid.id-41);
        if(cm.id.sid.id<41 || cm.id.sid.id>43 || cm.id.pid!=0 || out.x!=2 || out.y!=1
           || ends[k]!=0 || (k>0 && !(writer && k==1) && ends[k-1]!=1))
            $fatal(1,"mixed full-future output context");
        dut.sends[0].ack;
        case(cm.body) matches
            tagged Tag_Data {.data,.st,.tst}: begin
                UInt#(64) expected=k==0 ? zeroExtend(received[k]) :
                    (k==1 ? 136+zeroExtend(received[k])*8 : 200+zeroExtend(received[k])*8);
                if(data!=tagged Tag_Tile zeroExtend(pack(expected)) || received[k]>=countFor(k)
                   || st!=(received[k]+1==countFor(k) ? 1 : 0) || tst!=0)
                    $fatal(1,"full-future payload/tag mismatch context=%0d index=%0d",k,received[k]);
                received[k]<=received[k]+1;
            end
            tagged Tag_EndToken: begin
                if(received[k]!=countFor(k)) $fatal(1,"full-future early End");
                ends[k]<=ends[k]+1;
            end
            default: $fatal(1,"unexpected full-future output");
        endcase
    endrule
    mkAutoFSM(seq
        action
            let l<-$test$plusargs("linked");linked<=l;
            let w<-$test$plusargs("writer");writer<=w;
            let s<-$test$plusargs("short");shortCase<=s;
            let p<-$test$plusargs("same-phase");samePhase<=p;
        endaction
        dut.write_config(configFor(0),False);
        dut.write_config(configFor(1),True);
        dut.write_config(configFor(2),True);
        dut.start;
        await(cycle >= 2000);
        dut.scheduler_requests[0].put(tagged Tag_Request RequestType {
            request_id:owner, location:Location{x:0,y:0},ctr:0,requester_port:0,
            target_location:Location{x:1,y:0}});
        await(dut.is_finished);
        action
`ifdef RAMULATOR_IO
            UInt#(8) expectedWrites=0; // local file adapter, audited via AW_TRACE/AW_END
`else
            UInt#(8) expectedWrites=writer ? 64 : 0;
`endif
            if (configs != 3 || reads!=countFor(1)+countFor(2) || sent != 65 || writes!=expectedWrites || cycle<3200)
                $fatal(1,"incomplete asynchronous input close test");
            for(Integer i=0;i<3;i=i+1)
                if(!(writer && i==0) && (received[i]!=countFor(fromInteger(i)) || ends[i]!=1))
                    $fatal(1,"full-future missing output");
            $display("PASS IO_PMU_ASYNC_FULL_PAYLOAD End=3000 close=3200 configs=%0d reads=%0d writes=%0d linked=%0d",configs,reads,writes,linked);
        endaction
        dut.spill_port.print_pmu_stats;
        $finish(0);
    endseq);
endmodule
