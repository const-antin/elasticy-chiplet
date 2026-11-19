import Reconfigurable_IO_3META_PMU::*;
import Reconfigurable_Any::*;
import AddressStream::*;
import Configs::*;
import Parameters::*;
import Types::*;
import Vector::*;
import GetPut::*;
import StmtFSM::*;
import HandshakeTypes::*;
import CommitIfc::*;

// An external producer delays its genuine End after its last data tile.
// Neither an empty data pipeline nor completed IO/Meta units may release A.
// Its incoming transport close is delayed again; B is an entirely empty
// configuration, followed by a real memory-reading configuration C.
(* synthesize *)
module mkIOPmuInputCloseTest(Empty);
    let dut <- mkReconfigurableIO_3META_PMU(Location {x:1,y:0}, Location {x:0,y:2}, 0);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) connected <- mkReg(False);
    Reg#(UInt#(4)) sent <- mkReg(0);
    Reg#(UInt#(4)) configs <- mkReg(0);
    Reg#(Bool) read_seen <- mkReg(False);
    GlobalPortID owner = GlobalPortID {sid: StreamID {id:0, compute_type: ComputeType_IO}, pid:0};

    function ReconfigurableIO_3META_PMU_Config configFor(UInt#(16) k);
        AddressStreamCfg c = defaultAddressStreamCfg();
        c.shape[7]=1; c.bits_per_beat=64; c.base=72;
        BufferizeConfig b = unpack(0);
        b.data_input_idx=0; b.data_output_idx=0;
        b.token_input_idx=1; b.token_output_idx=1;
        b.rank=1; b.storage_limit=32'h80000008; b.passthrough=True;
        return ReconfigurableIO_3META_PMU_Config {
            io1: k == 2 ? tagged Valid tagged Tag_AddressStream c : tagged Invalid,
            pmu1: k == 1 ? tagged Invalid : tagged Valid tagged Tag_Bufferize b,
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
            $fatal(1, "next configuration started before input End/close");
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
    rule offer_input (connected && (sent < 4 || (sent == 4 && cycle >= 2000)));
        ChannelMessage cm = ChannelMessage {id:owner,body:tagged Tag_EndToken};
        if (sent < 4) cm.body = tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(sent)), sent == 3 ? 1 : 0, 0);
        dut.recvs[0].datain(pack(cm));
    endrule
    rule retire_input (connected && (sent < 4 || (sent == 4 && cycle >= 2000)) && dut.recvs[0].accept);
        sent <= sent+1;
        $display("INPUT_CLOSE_SENT cycle=%0d index=%0d",cycle,sent);
    endrule

    mkAutoFSM(seq
        dut.write_config(configFor(0),False);
        dut.write_config(configFor(1),True);
        dut.write_config(configFor(2),True);
        dut.start;
        dut.scheduler_requests[0].put(tagged Tag_Request RequestType {
            request_id:owner, location:Location{x:0,y:0},ctr:0,requester_port:0,
            target_location:Location{x:1,y:0}});
        action
            let req <- dut.memory_requests.get;
            if (cycle < 2200 || sent != 5 || req.address != 72 || req.bits != 64 || req.write)
                $fatal(1,"early or incorrect successor read");
            read_seen <= True;
        endaction
        dut.memory_responses.put(42);
        await(dut.is_finished);
        action
            if (configs != 3 || !read_seen || sent != 5) $fatal(1,"incomplete input close test");
            $display("PASS IO_PMU_INPUT_CLOSE delayed_End=2000 delayed_close=2200 configs=%0d",configs);
        endaction
        $finish(0);
    endseq);
endmodule
