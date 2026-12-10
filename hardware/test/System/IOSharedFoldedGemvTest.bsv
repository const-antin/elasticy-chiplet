import OrdinaryMemoryTiles::*;
import PMUSpillPort::*;
import CommitIfc::*;
import HybridVCRouter::*;
import HybridVCMesh::*;
import HybridVCTypes::*;
import Reconfigurable_Any::*;
import Configs::*;
import Types::*;
import Parameters::*;
import AddressStream::*;
import Vector::*;
import GetPut::*;
import FIFOF::*;
import StmtFSM::*;

// Direct local mesh link, identical ready/transfer protocol to HybridVCMesh.
module mkGemvEdgePair#(HybridMeshEdge a, HybridMeshEdge b)(Empty);
    rule ready;
        a.data_permissions.put(b.data_in.ready);
        b.data_permissions.put(a.data_in.ready);
        Bit#(3) am=0; Bit#(3) bm=0;
        for(Integer c=0;c<3;c=c+1) begin
            am[c]=pack(b.control_in[c].notFull);
            bm[c]=pack(a.control_in[c].notFull);
        end
        a.control_permissions.put(am); b.control_permissions.put(bm);
    endrule
    rule ab; let f=a.data_out.dataout; b.data_in.put(f); a.data_out.ack; endrule
    rule ba; let f=b.data_out.dataout; a.data_in.put(f); b.data_out.ack; endrule
    for(Integer c=0;c<3;c=c+1) begin
        rule cab; let f=a.control_out[c].dataout; b.control_in[c].enq(f); a.control_out[c].ack; endrule
        rule cba; let f=b.control_out[c].dataout; a.control_in[c].enq(f); b.control_out[c].ack; endrule
    end
endmodule

// Two independent 512x1024 GEMV schedules reuse ONE physical MMU in time.
// Tile size 16. x has 64 padded vector tiles, replayed 32 times by MMU PMU1.
// W has 32x64=2048 tiles (1 MiB at native BF16 width) per configuration.
// Uses real IO/MMU groups, schedulers, handshakes and a four-node 2x2 fabric.
// The repo tensor ALU is a timing stub (MUL_BF16 uses x+y); payload assertions
// check that documented stub's arithmetic, not numerical BF16 GEMV correctness.
(* synthesize *)
module mkIOSharedFoldedGemvTest(Empty);
    let weights <- mkOrdinaryIOTile(Location{x:0,y:0},Location{x:0,y:0},0);
    let vectors <- mkOrdinaryIOTile(Location{x:0,y:1},Location{x:0,y:1},0);
    let sink <- mkOrdinaryIOTile(Location{x:1,y:1},Location{x:1,y:1},0);
    Vector#(3,Location) ml=replicate(Location{x:1,y:0});
    let mmu <- mkOrdinaryMatmulTile(Location{x:1,y:0},ml,replicate(0));
    mkGemvEdgePair(weights.east, mmu.west);
    mkGemvEdgePair(weights.south, vectors.north);
    mkGemvEdgePair(vectors.east, sink.west);
    mkGemvEdgePair(mmu.south, sink.north);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) started <- mkReg(False);
    Reg#(Bool) prefer_vector <- mkReg(False);
    Reg#(Bool) stalls <- mkReg(False);
    FIFOF#(AddressRequest) wq <- mkSizedFIFOF(2);
    FIFOF#(AddressRequest) xq <- mkSizedFIFOF(2);
    Vector#(2,Reg#(UInt#(32))) wc <- replicateM(mkReg(0));
    Vector#(2,Reg#(UInt#(32))) xc <- replicateM(mkReg(0));
    Vector#(2,Reg#(UInt#(32))) yc <- replicateM(mkReg(0));
    Reg#(UInt#(32)) quiet <- mkReg(0);
    function StreamID sid(UInt#(8) n, ComputeType t);
        return StreamID{id:zeroExtend(n),compute_type:t};
    endfunction
    function ReconfigurableIO_3META_PMU_Config readCfg(Bool weight, UInt#(8) k);
        AddressStreamCfg a=defaultAddressStreamCfg();
        a.direction=tagged Read {output_idx:0};
        a.base=(weight ? 2097152 : 8388608)+zeroExtend(k)*2097152;
        a.shape[7]=64; a.stride[7]=512; a.bits_per_beat=4096;
        if(weight) begin a.shape[6]=32; a.stride[6]=32768; end
        BufferizeConfig b=unpack(0);
        b.data_input_idx=0; b.data_output_idx=1; b.rank=1;
        b.passthrough=True; b.storage_limit=1024;
        Vector#(NUM_PORTS,Maybe#(TargetLoc)) targets=replicate(tagged Invalid);
        targets[1]=tagged Valid TargetLoc{gpid:GlobalPortID{sid:sid(k,ComputeType_MMU),pid:weight ? 1 : 0},location:Location{x:1,y:0}};
        return ReconfigurableIO_3META_PMU_Config{io1:tagged Valid tagged Tag_AddressStream a,
            pmu1:tagged Valid tagged Tag_Bufferize b,mu1:tagged Invalid,mu2:tagged Invalid,mu3:tagged Invalid,
            id:sid(k+(weight ? 0 : 2),ComputeType_IO),ready:True,targets:targets,
            placement:tagged Valid Location{x:0,y:weight ? 0 : 1},order_index:truncate(k)};
    endfunction
    function ReconfigurableIO_3META_PMU_Config writeCfg(UInt#(8) k);
        AddressStreamCfg a=defaultAddressStreamCfg();
        a.direction=tagged Write {input_idx:2}; a.base=16777216+zeroExtend(k)*2097152;
        a.shape[7]=32; a.stride[7]=512; a.bits_per_beat=4096;
        return ReconfigurableIO_3META_PMU_Config{io1:tagged Valid tagged Tag_AddressStream a,
            pmu1:tagged Invalid,mu1:tagged Invalid,mu2:tagged Invalid,mu3:tagged Invalid,
            id:sid(k+4,ComputeType_IO),ready:True,targets:replicate(tagged Invalid),
            placement:tagged Valid Location{x:1,y:1},order_index:truncate(k)};
    endfunction
    function ReconfigurableMATMUL_2BUF_1BUF_Config matCfg(UInt#(8) k);
        BufferizeConfig b=unpack(0);
        b.data_input_idx=0; b.data_output_idx=0; b.token_input_idx=3; b.token_output_idx=3;
        b.rank=1; b.storage_limit=1; b.repeat_cfg=RepeatConfig{count:32,rank:1,promotes:True};
        Vector#(NUM_PORTS,Maybe#(TargetLoc)) targets=replicate(tagged Invalid);
        targets[2]=tagged Valid TargetLoc{gpid:GlobalPortID{sid:sid(k+4,ComputeType_IO),pid:2},location:Location{x:1,y:1}};
        return ReconfigurableMATMUL_2BUF_1BUF_Config{pmu1:tagged Valid tagged Tag_Bufferize b,
            pmu2:tagged Invalid,pmu3:tagged Invalid,
            mmu1:tagged Valid tagged Tag_GemmNode GemmNodeConfig{a_input_idx:0,b_input_idx:1,c_input_idx:2,
                a_output_idx:0,b_output_idx:1,c_output_idx:2,num_weight_loads:1,size:1,is_left:True,is_top:True},
            cu1:tagged Valid tagged Tag_Accum AccumulateConfig{opc:ADD_BF16,rank:1,init:0,input_idx:2,output_idx:2},
            id:sid(k,ComputeType_MMU),ready:True,targets:targets,
            placement:tagged Valid Location{x:1,y:0},order_index:truncate(k)};
    endfunction
    rule tick;
        cycle<=cycle+1;
        if(cycle>200000) $fatal(1,"folded GEMV timeout");
    endrule
    rule credits;
        weights.offchip_read_credit_grant(weights.offchip_read_credit_wanted);
        weights.offchip_write_credit_grant(False);
        vectors.offchip_write_credit_grant(False);
        sink.offchip_read_credit_grant(False);
        mmu.memory0.offchip_read_credit_grant(False);
        mmu.memory0.offchip_write_credit_grant(False);
        mmu.memory1.offchip_read_credit_grant(False);
        mmu.memory1.offchip_write_credit_grant(False);
        mmu.memory2.offchip_read_credit_grant(False);
        mmu.memory2.offchip_write_credit_grant(False);
        vectors.offchip_read_credit_grant(vectors.offchip_read_credit_wanted);
        sink.offchip_write_credit_grant(sink.offchip_write_credit_wanted);
    endrule
    rule request_w; let r<-weights.memory_requests.get; wq.enq(r); endrule
    rule request_x; let r<-vectors.memory_requests.get; xq.enq(r); endrule
    // One shared 512-byte/cycle ideal memory responder, with optional 1/5 holes.
    // This is a bandwidth-bound hardware test, not a DRAM timing measurement.
    rule reply_w ((!prefer_vector || !xq.notEmpty) && (!stalls || cycle%5 != 0));
        let r=wq.first; wq.deq;
        UInt#(1) k=truncate((r.address-2097152)/2097152);
        if(r.write || r.bits!=4096 || r.address!=2097152+zeroExtend(k)*2097152+zeroExtend(wc[k])*512 || wc[k]>=2048)
            $fatal(1,"wrong weight address/count");
        weights.memory_responses.put(zeroExtend(pack(wc[k]+1+zeroExtend(k)*2048)));
        wc[k]<=wc[k]+1; prefer_vector<=True;
        $display("GEMV_READ cycle=%0d kind=W config=%0d index=%0d bytes=512",cycle,k,wc[k]);
    endrule
    rule reply_x ((prefer_vector || !wq.notEmpty) && (!stalls || cycle%5 != 0));
        let r=xq.first; xq.deq;
        UInt#(1) k=truncate((r.address-8388608)/2097152);
        if(r.write || r.bits!=4096 || r.address!=8388608+zeroExtend(k)*2097152+zeroExtend(xc[k])*512 || xc[k]>=64)
            $fatal(1,"wrong activation address/count");
        vectors.memory_responses.put(zeroExtend(pack(xc[k]+1)));
        xc[k]<=xc[k]+1; prefer_vector<=False;
        $display("GEMV_READ cycle=%0d kind=X config=%0d index=%0d bytes=512",cycle,k,xc[k]);
    endrule
    rule receive_y;
        let r<-sink.memory_requests.get;
        UInt#(1) k=truncate((r.address-16777216)/2097152);
        UInt#(64) expected=4160+zeroExtend(yc[k])*4096+zeroExtend(k)*131072;
        if(!r.write || r.bits!=4096 || r.address!=16777216+zeroExtend(k)*2097152+zeroExtend(yc[k])*512
            || yc[k]>=32 || r.data!=zeroExtend(pack(expected)))
            $fatal(1,"wrong timing-model result config=%0d row=%0d got=%0h expected=%0d",k,yc[k],r.data,expected);
        yc[k]<=yc[k]+1;
        $display("GEMV_WRITE cycle=%0d config=%0d row=%0d",cycle,k,yc[k]);
    endrule
    rule finish (started && weights.is_finished && vectors.is_finished && sink.is_finished && mmu.is_finished);
        if(weights.traffic_active || vectors.traffic_active || sink.traffic_active || mmu.traffic_active) quiet<=0;
        else quiet<=quiet+1;
        if(quiet==128) begin
            for(Integer k=0;k<2;k=k+1)
                if(wc[k]!=2048 || xc[k]!=64 || yc[k]!=32) $fatal(1,"missing GEMV traffic/output");
            weights.spill_port.print_pmu_stats;
            vectors.spill_port.print_pmu_stats;
            sink.spill_port.print_pmu_stats;
            mmu.memory0.print_pmu_stats;
            mmu.memory1.print_pmu_stats;
            mmu.memory2.print_pmu_stats;
            $display("PASS SHARED_FOLDED_GEMV cycles=%0d weight_tiles=4096 vector_tiles=128 output_tiles=64",cycle);
            $finish(0);
        end
    endrule
    mkAutoFSM(seq
        action let v<-$test$plusargs("memory-stalls"); stalls<=v; endaction
        weights.write_config(readCfg(True,0),True);
        weights.write_config(readCfg(True,1),True);
        vectors.write_config(readCfg(False,0),True);
        vectors.write_config(readCfg(False,1),True);
        sink.write_config(writeCfg(0),True);
        sink.write_config(writeCfg(1),True);
        mmu.write_config(matCfg(0),True);
        mmu.write_config(matCfg(1),True);
        action weights.start; vectors.start; sink.start; mmu.start; started<=True; endaction
        await(quiet == 129);
    endseq);
endmodule
