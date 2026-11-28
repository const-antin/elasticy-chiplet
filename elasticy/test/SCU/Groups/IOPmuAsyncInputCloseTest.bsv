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
module mkIOPmuAsyncInputCloseTest(Empty);
    let dut <- mkReconfigurableIO_3META_PMU(Location {x:1,y:0}, Location {x:0,y:2}, 0);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) connected <- mkReg(False);
    Reg#(UInt#(4)) sent <- mkReg(0);
    Reg#(UInt#(4)) configs <- mkReg(0);
    Reg#(UInt#(4)) reads <- mkReg(0);
    Reg#(UInt#(4)) writes <- mkReg(0);
    Reg#(Bool) linked <- mkReg(False);
    Reg#(Bool) writer <- mkReg(False);
    FIFOF#(AddressRequest) memory <- mkFIFOF;
    GlobalPortID owner = GlobalPortID {sid: StreamID {id:0, compute_type: ComputeType_IO}, pid:0};

    function ReconfigurableIO_3META_PMU_Config configFor(UInt#(16) k);
        AddressStreamCfg c = defaultAddressStreamCfg();
        c.shape[7]=1; c.bits_per_beat=64; c.base=72+zeroExtend(k)*64;
        if(k==0 && writer) begin
            c.direction=tagged Write {input_idx:0};
            c.shape[7]=4;c.stride[7]=512;c.bits_per_beat=4096;c.base=65536;
        end
        BufferizeConfig b = unpack(0);
        b.data_input_idx=0; b.data_output_idx=0;
        b.token_input_idx=tagged Invalid; b.token_output_idx=tagged Invalid;
        b.rank=1; b.storage_limit=1024; b.passthrough=!(k==0 && linked);
        b.repeat_cfg=RepeatConfig{count:1,rank:1,promotes:False};
        return ReconfigurableIO_3META_PMU_Config {
            io1: k != 0 || writer ? tagged Valid tagged Tag_AddressStream c : tagged Invalid,
            pmu1: k==0 && writer ? tagged Invalid : tagged Valid tagged Tag_Bufferize b,
            mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
            id: StreamID {id:k, compute_type:ComputeType_IO}, ready: k != 0,
            targets: replicate(tagged Invalid),
            placement: tagged Valid Location {x:1,y:0}, order_index:truncate(k)};
    endfunction

    rule tick;
        cycle <= cycle+1;
        if (cycle == 6000) $fatal(1, "input close timeout");
    endrule
    rule check_not_reconfigured;
        if ((cycle == 1900 || cycle == 2100) && configs != 1)
            $fatal(1, "next execution configuration started before input End/close");
        if(cycle==1900 && reads!=2)
            $fatal(1,"static reads blocked by earlier network input/End");
    endrule
    rule grants;
        dut.offchip_read_credit_grant(dut.offchip_read_credit_wanted);
        dut.offchip_write_credit_grant(dut.offchip_write_credit_wanted);
        dut.context_transport_idle(cycle >= 2200, True);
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
    rule offer_input (connected && ((sent < 4 && cycle>=1500) || (sent == 4 && cycle >= 2000)));
        ChannelMessage cm = ChannelMessage {id:owner,body:tagged Tag_EndToken};
        if (sent < 4) cm.body = tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(sent)), sent == 3 ? 1 : 0, 0);
        dut.recvs[0].datain(pack(cm));
    endrule
    rule retire_input (connected && ((sent < 4 && cycle>=1500) || (sent == 4 && cycle >= 2000)) && dut.recvs[0].accept);
        sent <= sent+1;
        $display("INPUT_CLOSE_SENT cycle=%0d index=%0d",cycle,sent);
    endrule

    rule capture_request;
        let req<-dut.memory_requests.get;
        if(req.write) begin
            if(!writer || writes>=4 || req.address!=65536+zeroExtend(writes)*512
                || req.bits!=4096 || req.data!=zeroExtend(pack(writes)))
                $fatal(1,"writer payload/address corrupted by prefetch");
            writes<=writes+1;
        end else begin
            if(reads>=2 || req.address!=136+zeroExtend(reads)*64 || req.bits!=64)
                $fatal(1,"wrong future prefetch read");
            reads<=reads+1;memory.enq(req);
            $display("ASYNC_INPUT_CLOSE_READ cycle=%0d ordinal=%0d",cycle,reads);
        end
    endrule
    rule respond;
        let req=memory.first;memory.deq;
        dut.memory_responses.put(zeroExtend(pack(req.address)));
    endrule
    mkAutoFSM(seq
        action
            let l<-$test$plusargs("linked");linked<=l;
            let w<-$test$plusargs("writer");writer<=w;
        endaction
        dut.write_config(configFor(0),False);
        dut.write_config(configFor(1),True);
        dut.write_config(configFor(2),True);
        dut.start;
        dut.scheduler_requests[0].put(tagged Tag_Request RequestType {
            request_id:owner, location:Location{x:0,y:0},ctr:0,requester_port:0,
            target_location:Location{x:1,y:0}});
        await(dut.is_finished);
        action
            if (configs != 3 || reads!=2 || sent != 5 || (writer && writes!=4) || cycle<2200)
                $fatal(1,"incomplete asynchronous input close test");
            $display("PASS IO_PMU_ASYNC_INPUT_CLOSE End=2000 close=2200 configs=%0d reads=%0d writes=%0d linked=%0d",configs,reads,writes,linked);
        endaction
        $finish(0);
    endseq);
endmodule
