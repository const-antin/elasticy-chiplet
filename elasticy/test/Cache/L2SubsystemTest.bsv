package L2SubsystemTest;
import Vector::*;
import GetPut::*;
import ClientServer::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import CacheTypes::*;
import CacheImports::*;
import CacheSubsystems::*;
import TestBase::*;

(* synthesize *)
module mkL2SubsystemTest(Test);
    let c<-mkL2Subsystem;
    Reg#(UInt#(32)) cycle<-mkReg(0);
    Vector#(8,Reg#(UInt#(4))) writes<-replicateM(mkReg(0));
    Vector#(8,Reg#(UInt#(4))) writeAcks<-replicateM(mkReg(0));
    Vector#(8,Reg#(UInt#(4))) reads<-replicateM(mkReg(0));
    Vector#(8,Reg#(Bit#(8))) seen<-replicateM(mkReg(0));
    rule tick;
        cycle<=cycle+1;
        c.offchip_read_credit_grant(cycle%3!=0);
        c.offchip_write_credit_grant(cycle%5!=0);
        if(cycle>100000) begin $display("ERROR: L2 subsystem routing timeout"); test_failure_with_code(1); end
    endrule
    function CacheLineReq#(8) req(Integer p, UInt#(4) slot, Bool wr);
        Vector#(8,CacheTile) data=newVector;
        for(Integer j=0;j<8;j=j+1) data[j]=CacheTile {
            t:fromInteger(p*1024+j)+extend(pack(slot))*8,st:fromInteger(p),t_st:0,et:0};
        return CacheLineReq {reqType:wr ? CacheReq_Write : CacheReq_Read,
            addr:VirtualAddr {stream:StreamID {id:fromInteger(p),compute_type:ComputeType_IO},tile_idx:extend(slot)*8},
            data:data,deadMask:0,writeMask:wr ? ~0 : 0,txn:cacheTxn(wr,truncate(slot))};
    endfunction
    for(Integer p=0;p<8;p=p+1) begin
        Integer sourcePort = p<4 ? p : valueOf(L2MUX_NUM_PMU)-8+p;
        rule sendWrite(writes[p]<8);
            c.pmu_ports[sourcePort].request.put(req(p,writes[p],True)); writes[p]<=writes[p]+1;
        endrule
        rule sendRead(writeAcks[p]==8 && reads[p]<8);
            c.pmu_ports[sourcePort].request.put(req(p,reads[p],False)); reads[p]<=reads[p]+1;
        endrule
        rule receive((cycle+fromInteger(p))%7!=0);
            let r<-c.pmu_ports[sourcePort].response.get;
            if(r.txn.is_write) writeAcks[p]<=writeAcks[p]+1;
            else begin
                if(seen[p][r.txn.slot]==1 || r.data!=req(p,extend(r.txn.slot),False).data) begin
                    $display("ERROR: L2 subsystem routing/data port=%0d",p); test_failure_with_code(1);
                end
                seen[p]<=seen[p] | (1<<r.txn.slot);
            end
        endrule
    end
    rule done(seen[0]==255 && seen[1]==255 && seen[2]==255 && seen[3]==255 && seen[4]==255 && seen[5]==255 && seen[6]==255 && seen[7]==255);
        $display("L2 subsystem transaction remapping PASS cycle=%0d",cycle); c.displayStats; test_success;
    endrule
endmodule
endpackage
