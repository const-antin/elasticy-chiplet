package ChipletReadFabric;
import Vector::*;
import FIFOF::*;
import GetPut::*;
import RWire::*;
import RegFile::*;

// Timing fabric: narrow descriptors reserve bounded logical response slots.
// Payload is supplied by the functional backing image after all bursts finish;
// this module models completion/ordering, not a synthesizable BF16 data crossbar.
typedef struct { Bit#(64) address; Bit#(128) cookie; UInt#(10) bytes; } ChipletRead deriving(Bits,Eq,FShow);
typedef struct { ChipletRead read; Bit#(32) tag; } TaggedRead deriving(Bits,Eq,FShow);
typedef struct { Bit#(64) address; Bit#(32) tag; } ReadBurst deriving(Bits,Eq,FShow);
interface ReadBurstPort;
    method Maybe#(ReadBurst) request;
    method Action accepted(Bool yes);
    method Action complete(Maybe#(Bit#(32)) tag);
endinterface
interface ChipletReadFabric#(numeric type readers);
    interface Vector#(readers, Put#(ChipletRead)) requests;
    interface Vector#(readers, Get#(ChipletRead)) responses;
    interface Vector#(32, ReadBurstPort) lanes;
    method Bool idle;
endinterface
function Bool needsLane(ChipletRead r, Integer lane);
    UInt#(5) start = unpack(r.address[9:5]);
    UInt#(5) offset = fromInteger(lane)-start;
    UInt#(11) span = zeroExtend(r.bytes)+zeroExtend(unpack(r.address[4:0]));
    return zeroExtend(offset)*32 < span;
endfunction
function Bit#(64) laneAddress(ChipletRead r, Integer lane);
    UInt#(5) offset = fromInteger(lane)-unpack(r.address[9:5]);
    return (r.address & ~64'd31) + zeroExtend(pack(offset))*32;
endfunction
module mkChipletReadFabric(ChipletReadFabric#(readers));
    if(valueOf(readers)<1 || valueOf(readers)>64) error("read fabric supports 1..64 readers");
    Vector#(readers,FIFOF#(ChipletRead)) inputQ <- replicateM(mkSizedFIFOF(2));
    Vector#(readers,FIFOF#(TaggedRead)) issueQ <- replicateM(mkSizedFIFOF(4));
    Vector#(readers,FIFOF#(ChipletRead)) outputQ <- replicateM(mkSizedFIFOF(2));
    Vector#(readers,FIFOF#(TaggedRead)) orderQ <- replicateM(mkSizedFIFOF(256));
    Vector#(readers,RWire#(ChipletRead)) offered <- replicateM(mkRWire);
    Vector#(readers,RWire#(TaggedRead)) walking <- replicateM(mkRWire);
    Vector#(readers,RWire#(Bit#(32))) admitted <- replicateM(mkRWire);
    Vector#(readers,RWire#(Bit#(8))) freed <- replicateM(mkRWire);
    Vector#(readers,RWire#(TaggedRead)) doneHead <- replicateM(mkRWire);
    Vector#(readers,Wire#(Bool)) retireGrant <- replicateM(mkDWire(False));
    Vector#(32,Vector#(readers,Array#(Reg#(Bit#(32))))) issued <- replicateM(replicateM(mkCReg(2,0)));
    Vector#(32,RegFile#(Bit#(8),Bit#(32))) completed <- replicateM(mkRegFileFull);
    Vector#(32,Wire#(Maybe#(ReadBurst))) laneReq <- replicateM(mkDWire(tagged Invalid));
    Vector#(32,Reg#(UInt#(8))) nextReader <- replicateM(mkReg(0));
    Vector#(32,Wire#(UInt#(8))) laneReader <- replicateM(mkDWire(0));
    Reg#(UInt#(9)) initIndex <- mkReg(0);
    Vector#(2,FIFOF#(Bit#(8))) freeSlots <- replicateM(mkSizedFIFOF(128));
    Reg#(Vector#(readers,UInt#(9))) occupancy <- mkReg(replicate(0));
    Reg#(UInt#(9)) totalUsed <- mkReg(0);
    Reg#(Bit#(24)) serial <- mkReg(1);
    Reg#(UInt#(8)) admitRR <- mkReg(0);
    Reg#(Bool) reverseBanks <- mkReg(False);
    Vector#(2,Reg#(UInt#(8))) retireRR <- replicateM(mkReg(0));
    rule initialize(initIndex<256);
        for(Integer l=0;l<32;l=l+1) completed[l].upd(truncate(pack(initIndex)),0);
        if(initIndex<128)begin freeSlots[0].enq(truncate(pack(initIndex*2)));freeSlots[1].enq(truncate(pack(initIndex*2+1)));end
        initIndex <= initIndex+1;
    endrule
    for(Integer r=0;r<valueOf(readers);r=r+1) begin
        rule offer(initIndex==256 && issueQ[r].notFull && orderQ[r].notFull);
            offered[r].wset(inputQ[r].first);
        endrule
        rule admit if(admitted[r].wget matches tagged Valid .tag);
            let req=inputQ[r].first;
            if(req.bytes==0 || req.bytes>512)
                $fatal(1,"invalid IO read size");
            TaggedRead tr=TaggedRead{read:req,tag:tag};
            issueQ[r].enq(tr);orderQ[r].enq(tr);inputQ[r].deq;
        endrule
        rule expose;
            walking[r].wset(issueQ[r].first);
        endrule
        rule advance;
            let tr=issueQ[r].first; Bool allSent=True;
            for(Integer l=0;l<32;l=l+1)
                if(needsLane(tr.read,l) && issued[l][r][1]!=tr.tag) allSent=False;
            if(allSent)issueQ[r].deq;
        endrule
        rule checkHead(initIndex==256 && outputQ[r].notFull);
            doneHead[r].wset(orderQ[r].first);
        endrule
    end
    rule allocate(initIndex==256);
        Vector#(readers,UInt#(9)) used=occupancy;
        UInt#(9) reserved=0;
        for(Integer r=0;r<valueOf(readers);r=r+1)if(occupancy[r]<4)reserved=reserved+4-occupancy[r];
        Bit#(readers) selected=0;Vector#(readers,Maybe#(Bit#(32))) tags=replicate(tagged Invalid);
        UInt#(9) grants=0;UInt#(8) rr=admitRR;
        for(Integer bank=0;bank<2;bank=bank+1)begin
            UInt#(1) selectedBank = reverseBanks ? fromInteger(1-bank) : fromInteger(bank);
            UInt#(8) best=255;UInt#(8) chosen=0;
            for(Integer r=0;r<valueOf(readers);r=r+1)begin
                UInt#(8) distance=fromInteger(r)>=admitRR ? fromInteger(r)-admitRR : fromInteger(r+valueOf(readers))-admitRR;
                UInt#(9) others=reserved-(occupancy[r]<4?4-occupancy[r]:0);
                if(distance<best && selected[r]==0 && totalUsed+grants<256-others && isValid(offered[r].wget))begin best=distance;chosen=fromInteger(r);end
            end
            if(best!=255 && freeSlots[selectedBank].notEmpty)begin
                Bit#(24) gen=serial+zeroExtend(pack(grants));if(gen==0)$fatal(1,"memory tag generation exhausted");
                tags[chosen]=tagged Valid ({gen,freeSlots[selectedBank].first});freeSlots[selectedBank].deq;
                selected[chosen]=1;grants=grants+1;rr=chosen+1;if(rr==fromInteger(valueOf(readers)))rr=0;
            end
        end
        if(grants>0)reverseBanks<=!reverseBanks;
        UInt#(9) releases=0;
        for(Integer r=0;r<valueOf(readers);r=r+1)begin
            if(tags[r] matches tagged Valid .tag)begin admitted[r].wset(tag);used[r]=used[r]+1;end
            if(isValid(freed[r].wget))begin used[r]=used[r]-1;releases=releases+1;end
        end
        occupancy<=used;totalUsed<=totalUsed+grants-releases;serial<=serial+zeroExtend(pack(grants));admitRR<=rr;
    endrule
    for(Integer bank=0;bank<2;bank=bank+1)begin
        rule recycle(initIndex==256);
            Maybe#(Bit#(8)) slot=tagged Invalid;
            for(Integer r=0;r<valueOf(readers);r=r+1)if(freed[r].wget matches tagged Valid .v &&& v[0]==fromInteger(bank))slot=tagged Valid v;
            if(slot matches tagged Valid .v)freeSlots[bank].enq(v);
        endrule
    end
    for(Integer bank=0;bank<2;bank=bank+1)begin
        rule retireArbitrate(initIndex==256);
            Maybe#(TaggedRead) candidate=tagged Invalid;UInt#(8) selected=0;UInt#(8) best=255;
            for(Integer r=0;r<valueOf(readers);r=r+1)begin
                UInt#(8) distance=fromInteger(r)>=retireRR[bank] ? fromInteger(r)-retireRR[bank] : fromInteger(r+valueOf(readers))-retireRR[bank];
                if(doneHead[r].wget matches tagged Valid .tr)begin
                    if(tr.tag[0]==fromInteger(bank) && distance<best)begin candidate=tagged Valid tr;selected=fromInteger(r);best=distance;end
                end
            end
            if(candidate matches tagged Valid .tr)begin
                Bool ready=True;
                for(Integer l=0;l<32;l=l+1)if(needsLane(tr.read,l) && completed[l].sub(truncate(tr.tag))!=tr.tag)ready=False;
                if(ready)retireGrant[selected]<=True;
                retireRR[bank]<=selected+1==fromInteger(valueOf(readers))?0:selected+1;
            end
        endrule
    end
    for(Integer l=0;l<32;l=l+1)begin
        rule selectLane(initIndex==256);
            UInt#(8) best=255;Maybe#(ReadBurst) chosen=tagged Invalid;UInt#(8) selected=0;
            for(Integer r=0;r<valueOf(readers);r=r+1)begin
                UInt#(8) distance=fromInteger(r)>=nextReader[l] ? fromInteger(r)-nextReader[l] : fromInteger(r+valueOf(readers))-nextReader[l];
                if(walking[r].wget matches tagged Valid .tr)begin
                    if(distance<best && needsLane(tr.read,l) && issued[l][r][0]!=tr.tag)begin
                        chosen=tagged Valid ReadBurst{address:laneAddress(tr.read,l),tag:tr.tag};selected=fromInteger(r);best=distance;
                    end
                end
            end
            laneReq[l]<=chosen;laneReader[l]<=selected;
        endrule
    end
    Vector#(readers,Put#(ChipletRead)) reqs=newVector;
    Vector#(readers,Get#(ChipletRead)) rsps=newVector;
    for(Integer r=0;r<valueOf(readers);r=r+1)begin
        reqs[r]=toPut(inputQ[r]);
        rsps[r]=toGet(outputQ[r]);
        rule retire(retireGrant[r]);
            let tr=orderQ[r].first;orderQ[r].deq;freed[r].wset(truncate(tr.tag));outputQ[r].enq(tr.read);
        endrule
    end
    Vector#(32,ReadBurstPort) ports=newVector;
    for(Integer l=0;l<32;l=l+1)begin
        ports[l]=interface ReadBurstPort;
            method request=laneReq[l];
            method Action accepted(Bool yes);
                if(laneReq[l] matches tagged Valid .b &&& yes)begin
                    let r=laneReader[l];issued[l][r][0]<=b.tag;
                    nextReader[l]<=r+1==fromInteger(valueOf(readers))?0:r+1;
                end
            endmethod
            method Action complete(Maybe#(Bit#(32)) value) if(initIndex==256);
                if(value matches tagged Valid .tag)completed[l].upd(truncate(tag),tag);
            endmethod
        endinterface;
    end
    interface requests=reqs;interface responses=rsps;interface lanes=ports;
    method Bool idle;
        Bool b=totalUsed==0;
        for(Integer r=0;r<valueOf(readers);r=r+1)b=b && !inputQ[r].notEmpty && !outputQ[r].notEmpty;
        return b;
    endmethod
endmodule
endpackage
