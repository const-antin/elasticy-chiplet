package DamRemoteSpill;
import Vector::*;
import GetPut::*;
import Connectable::*;
import RWire::*;
import Parameters::*;
import PMUTypes::*;
import PMUSpillPort::*;
import DamValueLane::*;
import DamNodeProtocol::*;

// One NoC lane and six four-direction control vectors. These adapters have
// no data storage: the DAM receiver acknowledges the actual guarded method.
interface DamSpillReport;
    method Bit#(25) received;
    method Bit#(25) sent;
    method UInt#(64) data_sends;
endinterface
interface DamSpillProxy;
    interface PMUSpillEndpoint endpoint;
    interface DamSpillReport report;
endinterface
module mkDamSpillExport#(PMUSpillEndpoint endpoint,Integer base,RWire#(Bit#(2112)) frame)(DamSpillReport);
    Reg#(UInt#(64)) sends <- mkReg(0);
    DamValueInput#(PMUNocBits) ni <- mkDamValueInput(base,frame);
    DamValueOutput#(PMUNocBits) no <- mkDamValueOutput(base,frame);
    Vector#(4,DamValueInput#(PMUReqSpaceBits)) req_space_in = newVector;
    Vector#(4,DamValueOutput#(PMUReqSpaceBits)) req_space_out = newVector;
    for(Integer d=0;d<4;d=d+1) begin
        req_space_in[d] <- mkDamValueInput(base+1+d,frame);
        req_space_out[d] <- mkDamValueOutput(base+1+d,frame);
        mkConnection(endpoint.bfs_out_req_space[d],req_space_out[d].value);
        mkConnection(req_space_in[d].value,endpoint.bfs_in_req_space[d]);
    end
    Vector#(4,DamValueInput#(PMURspSpaceBits)) rsp_space_in = newVector;
    Vector#(4,DamValueOutput#(PMURspSpaceBits)) rsp_space_out = newVector;
    for(Integer d=0;d<4;d=d+1) begin
        rsp_space_in[d] <- mkDamValueInput(base+5+d,frame);
        rsp_space_out[d] <- mkDamValueOutput(base+5+d,frame);
        mkConnection(endpoint.bfs_out_rsp_space[d],rsp_space_out[d].value);
        mkConnection(rsp_space_in[d].value,endpoint.bfs_in_rsp_space[d]);
    end
    Vector#(4,DamValueInput#(PMUDeallocBits)) dealloc_in = newVector;
    Vector#(4,DamValueOutput#(PMUDeallocBits)) dealloc_out = newVector;
    for(Integer d=0;d<4;d=d+1) begin
        dealloc_in[d] <- mkDamValueInput(base+9+d,frame);
        dealloc_out[d] <- mkDamValueOutput(base+9+d,frame);
        mkConnection(endpoint.bfs_out_dealloc[d],dealloc_out[d].value);
        mkConnection(dealloc_in[d].value,endpoint.bfs_in_dealloc[d]);
    end
    Vector#(4,DamValueInput#(PMUUpdBits)) upd_in = newVector;
    Vector#(4,DamValueOutput#(PMUUpdBits)) upd_out = newVector;
    for(Integer d=0;d<4;d=d+1) begin
        upd_in[d] <- mkDamValueInput(base+13+d,frame);
        upd_out[d] <- mkDamValueOutput(base+13+d,frame);
        mkConnection(endpoint.bfs_out_upd[d],upd_out[d].value);
        mkConnection(upd_in[d].value,endpoint.bfs_in_upd[d]);
    end
    Vector#(4,DamValueInput#(PMUAccumCompletionBits)) accum_ack_in = newVector;
    Vector#(4,DamValueOutput#(PMUAccumCompletionBits)) accum_ack_out = newVector;
    for(Integer d=0;d<4;d=d+1) begin
        accum_ack_in[d] <- mkDamValueInput(base+17+d,frame);
        accum_ack_out[d] <- mkDamValueOutput(base+17+d,frame);
        mkConnection(endpoint.bfs_out_accum_ack[d],accum_ack_out[d].value);
        mkConnection(accum_ack_in[d].value,endpoint.bfs_in_accum_ack[d]);
    end
    Vector#(4,DamValueInput#(PMUReqDataBits)) req_data_in = newVector;
    Vector#(4,DamValueOutput#(PMUReqDataBits)) req_data_out = newVector;
    for(Integer d=0;d<4;d=d+1) begin
        req_data_in[d] <- mkDamValueInput(base+21+d,frame);
        req_data_out[d] <- mkDamValueOutput(base+21+d,frame);
        mkConnection(endpoint.bfs_out_req_data[d],req_data_out[d].value);
        mkConnection(req_data_in[d].value,endpoint.bfs_in_req_data[d]);
    end
    mkConnection(ni.value,endpoint.bfs_noc_in);
    rule emit_noc;
        let bits <- endpoint.bfs_noc_out.get;
        no.value.put(bits);
        PMUNocMsg m=unpack(bits);
        if(m.operation==NocData || m.operation==NocAccumUpdate ||
           m.operation==NocAccumDrain || m.operation==NocAccumRetileDrain)
            sends<=sends+1;
    endrule
    method Bit#(25) received;
        Bit#(25) bits=0;bits[0]=pack(ni.accepted);
        for(Integer d=0;d<4;d=d+1) bits[1+d]=pack(req_space_in[d].accepted);
        for(Integer d=0;d<4;d=d+1) bits[5+d]=pack(rsp_space_in[d].accepted);
        for(Integer d=0;d<4;d=d+1) bits[9+d]=pack(dealloc_in[d].accepted);
        for(Integer d=0;d<4;d=d+1) bits[13+d]=pack(upd_in[d].accepted);
        for(Integer d=0;d<4;d=d+1) bits[17+d]=pack(accum_ack_in[d].accepted);
        for(Integer d=0;d<4;d=d+1) bits[21+d]=pack(req_data_in[d].accepted);
        return bits;
    endmethod
    method Bit#(25) sent;
        Bit#(25) bits=0;bits[0]=pack(no.sent);
        for(Integer d=0;d<4;d=d+1) bits[1+d]=pack(req_space_out[d].sent);
        for(Integer d=0;d<4;d=d+1) bits[5+d]=pack(rsp_space_out[d].sent);
        for(Integer d=0;d<4;d=d+1) bits[9+d]=pack(dealloc_out[d].sent);
        for(Integer d=0;d<4;d=d+1) bits[13+d]=pack(upd_out[d].sent);
        for(Integer d=0;d<4;d=d+1) bits[17+d]=pack(accum_ack_out[d].sent);
        for(Integer d=0;d<4;d=d+1) bits[21+d]=pack(req_data_out[d].sent);
        return bits;
    endmethod
    method UInt#(64) data_sends=sends;
endmodule
module mkDamSpillProxy#(Integer base,RWire#(Bit#(2112)) frame)(DamSpillProxy);
    Reg#(UInt#(64)) sends <- mkReg(0);
    DamValueInput#(PMUNocBits) ni <- mkDamValueInput(base,frame);
    DamValueOutput#(PMUNocBits) no <- mkDamValueOutput(base,frame);
    Vector#(4,DamValueInput#(PMUReqSpaceBits)) req_space_in = newVector;
    Vector#(4,DamValueOutput#(PMUReqSpaceBits)) req_space_out = newVector;
    for(Integer d=0;d<4;d=d+1) begin
        req_space_in[d] <- mkDamValueInput(base+1+d,frame);
        req_space_out[d] <- mkDamValueOutput(base+1+d,frame);
    end
    Vector#(4,DamValueInput#(PMURspSpaceBits)) rsp_space_in = newVector;
    Vector#(4,DamValueOutput#(PMURspSpaceBits)) rsp_space_out = newVector;
    for(Integer d=0;d<4;d=d+1) begin
        rsp_space_in[d] <- mkDamValueInput(base+5+d,frame);
        rsp_space_out[d] <- mkDamValueOutput(base+5+d,frame);
    end
    Vector#(4,DamValueInput#(PMUDeallocBits)) dealloc_in = newVector;
    Vector#(4,DamValueOutput#(PMUDeallocBits)) dealloc_out = newVector;
    for(Integer d=0;d<4;d=d+1) begin
        dealloc_in[d] <- mkDamValueInput(base+9+d,frame);
        dealloc_out[d] <- mkDamValueOutput(base+9+d,frame);
    end
    Vector#(4,DamValueInput#(PMUUpdBits)) upd_in = newVector;
    Vector#(4,DamValueOutput#(PMUUpdBits)) upd_out = newVector;
    for(Integer d=0;d<4;d=d+1) begin
        upd_in[d] <- mkDamValueInput(base+13+d,frame);
        upd_out[d] <- mkDamValueOutput(base+13+d,frame);
    end
    Vector#(4,DamValueInput#(PMUAccumCompletionBits)) accum_ack_in = newVector;
    Vector#(4,DamValueOutput#(PMUAccumCompletionBits)) accum_ack_out = newVector;
    for(Integer d=0;d<4;d=d+1) begin
        accum_ack_in[d] <- mkDamValueInput(base+17+d,frame);
        accum_ack_out[d] <- mkDamValueOutput(base+17+d,frame);
    end
    Vector#(4,DamValueInput#(PMUReqDataBits)) req_data_in = newVector;
    Vector#(4,DamValueOutput#(PMUReqDataBits)) req_data_out = newVector;
    for(Integer d=0;d<4;d=d+1) begin
        req_data_in[d] <- mkDamValueInput(base+21+d,frame);
        req_data_out[d] <- mkDamValueOutput(base+21+d,frame);
    end
    function Get#(PMUReqSpaceBits) get_req_space(DamValueInput#(PMUReqSpaceBits) a)=a.value;
    function Put#(PMUReqSpaceBits) put_req_space(DamValueOutput#(PMUReqSpaceBits) a)=a.value;
    function Get#(PMURspSpaceBits) get_rsp_space(DamValueInput#(PMURspSpaceBits) a)=a.value;
    function Put#(PMURspSpaceBits) put_rsp_space(DamValueOutput#(PMURspSpaceBits) a)=a.value;
    function Get#(PMUDeallocBits) get_dealloc(DamValueInput#(PMUDeallocBits) a)=a.value;
    function Put#(PMUDeallocBits) put_dealloc(DamValueOutput#(PMUDeallocBits) a)=a.value;
    function Get#(PMUUpdBits) get_upd(DamValueInput#(PMUUpdBits) a)=a.value;
    function Put#(PMUUpdBits) put_upd(DamValueOutput#(PMUUpdBits) a)=a.value;
    function Get#(PMUAccumCompletionBits) get_accum_ack(DamValueInput#(PMUAccumCompletionBits) a)=a.value;
    function Put#(PMUAccumCompletionBits) put_accum_ack(DamValueOutput#(PMUAccumCompletionBits) a)=a.value;
    function Get#(PMUReqDataBits) get_req_data(DamValueInput#(PMUReqDataBits) a)=a.value;
    function Put#(PMUReqDataBits) put_req_data(DamValueOutput#(PMUReqDataBits) a)=a.value;
    interface PMUSpillEndpoint endpoint;
        interface bfs_out_req_space=map(get_req_space,req_space_in);
        interface bfs_in_req_space=map(put_req_space,req_space_out);
        interface bfs_out_rsp_space=map(get_rsp_space,rsp_space_in);
        interface bfs_in_rsp_space=map(put_rsp_space,rsp_space_out);
        interface bfs_out_dealloc=map(get_dealloc,dealloc_in);
        interface bfs_in_dealloc=map(put_dealloc,dealloc_out);
        interface bfs_out_upd=map(get_upd,upd_in);
        interface bfs_in_upd=map(put_upd,upd_out);
        interface bfs_out_accum_ack=map(get_accum_ack,accum_ack_in);
        interface bfs_in_accum_ack=map(put_accum_ack,accum_ack_out);
        interface bfs_out_req_data=map(get_req_data,req_data_in);
        interface bfs_in_req_data=map(put_req_data,req_data_out);
        interface bfs_noc_out=ni.value;
        interface bfs_noc_in=no.value;
        method Action print_pmu_stats; noAction; endmethod
        method Bool offchip_read_credit_wanted=False;
        method Bool offchip_write_credit_wanted=False;
        method Action offchip_read_credit_grant(Bool g);noAction;endmethod
        method Action offchip_write_credit_grant(Bool g);noAction;endmethod
        method Bool has_remote_output=False;
        method Action set_spill_origin(PMUCoord x,PMUCoord y,Bit#(NUM_DIRS) flags);noAction;endmethod
        method Bool all_outputs_end_token_dequeued=True;
    endinterface
    interface DamSpillReport report;
    method Bit#(25) received;
        Bit#(25) bits=0;bits[0]=pack(ni.accepted);
        for(Integer d=0;d<4;d=d+1) bits[1+d]=pack(req_space_in[d].accepted);
        for(Integer d=0;d<4;d=d+1) bits[5+d]=pack(rsp_space_in[d].accepted);
        for(Integer d=0;d<4;d=d+1) bits[9+d]=pack(dealloc_in[d].accepted);
        for(Integer d=0;d<4;d=d+1) bits[13+d]=pack(upd_in[d].accepted);
        for(Integer d=0;d<4;d=d+1) bits[17+d]=pack(accum_ack_in[d].accepted);
        for(Integer d=0;d<4;d=d+1) bits[21+d]=pack(req_data_in[d].accepted);
        return bits;
    endmethod
    method Bit#(25) sent;
        Bit#(25) bits=0;bits[0]=pack(no.sent);
        for(Integer d=0;d<4;d=d+1) bits[1+d]=pack(req_space_out[d].sent);
        for(Integer d=0;d<4;d=d+1) bits[5+d]=pack(rsp_space_out[d].sent);
        for(Integer d=0;d<4;d=d+1) bits[9+d]=pack(dealloc_out[d].sent);
        for(Integer d=0;d<4;d=d+1) bits[13+d]=pack(upd_out[d].sent);
        for(Integer d=0;d<4;d=d+1) bits[17+d]=pack(accum_ack_out[d].sent);
        for(Integer d=0;d<4;d=d+1) bits[21+d]=pack(req_data_out[d].sent);
        return bits;
    endmethod
    method UInt#(64) data_sends=sends;
    endinterface
endmodule
endpackage
