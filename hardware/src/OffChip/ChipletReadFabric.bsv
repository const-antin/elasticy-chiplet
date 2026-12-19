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
typedef struct { ChipletRead read; Bit#(32) tag; Bit#(8) returnSlot; } TaggedRead deriving(Bits,Eq,FShow);
typedef struct { TaggedRead tr; UInt#(8) reader; } PendingRead deriving(Bits,Eq,FShow);
typedef struct { Bit#(64) address; Bit#(32) tag; } ReadBurst deriving(Bits,Eq,FShow);
interface ReadBurstPort;
    method Maybe#(ReadBurst) request;
    method Action accepted(Bool yes);
    method Action complete(Maybe#(Bit#(32)) tag);
endinterface
typedef struct { ChipletRead request; Bit#(8) phase; Bit#(2) occ_tier; } PhasedRead deriving(Bits,Eq,FShow);

interface ChipletReadFabric#(numeric type readers);
    interface Vector#(readers, Put#(ChipletRead)) requests;
    interface Vector#(readers, Put#(PhasedRead)) phasedRequests;
    method Bit#(64) priorityOverrides;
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
    // The same per-chiplet tile budget applies to the Ramulator frontend.
    // Keep both slot banks and all 32 burst lanes: they are storage/banking,
    // not permission to admit more logical tiles than configured.
`ifdef LOCAL_MEMORY_READ_TILES_PER_CYCLE
    Integer frontendTiles = min(2, `LOCAL_MEMORY_READ_TILES_PER_CYCLE);
`else
    Integer frontendTiles = 2;
`endif
    if(frontendTiles < 1) error("read frontend needs at least one tile/cycle");
    if(valueOf(readers)<1 || valueOf(readers)>64) error("read fabric supports 1..64 readers");
    Reg#(Bit#(64)) overrides <- mkReg(0);
    Vector#(readers,FIFOF#(PhasedRead)) inputQ <- replicateM(mkSizedFIFOF(2));
    Vector#(readers,FIFOF#(TaggedRead)) issueQ <- replicateM(mkSizedFIFOF(4));
    Vector#(readers,FIFOF#(ChipletRead)) outputQ <- replicateM(mkSizedFIFOF(2));
    Vector#(readers,FIFOF#(TaggedRead)) orderQ <- replicateM(mkSizedFIFOF(256));
    Vector#(readers,RWire#(PhasedRead)) offered <- replicateM(mkRWire);
    Vector#(readers,RWire#(TaggedRead)) walking <- replicateM(mkRWire);
    Vector#(readers,RWire#(TaggedRead)) admitted <- replicateM(mkRWire);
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
    Reg#(UInt#(8)) retireRR <- mkReg(0);
    Vector#(readers,Reg#(Bit#(8))) nextSequence <- replicateM(mkReg(0));
    Vector#(readers,RegFile#(Bit#(8),Bit#(32))) returned <- replicateM(mkRegFileFull);
    Vector#(readers,RWire#(TaggedRead)) delivered <- replicateM(mkRWire);
    Vector#(2,RegFile#(Bit#(7),PendingRead)) pending <- replicateM(mkRegFileFull);
    Vector#(2,Vector#(8,RegFile#(Bit#(7),UInt#(5)))) firstLane <- replicateM(replicateM(mkRegFileFull));
    // Eight small first-lane lookup copies provide four read ports each.
    // Exactly one notification per live tile, on its first-needed lane's
    // completion. At most 256 notification entries are occupied globally.
    // Completions already own a reserved slot. Unguarded FIFO methods avoid
    // a huge conditional BDPI readiness expression; overflow is asserted at
    // enqueue and dequeue is granted only for an exposed, nonempty head.
    Vector#(2,Vector#(32,FIFOF#(Bit#(8)))) notifications <- replicateM(replicateM(mkUGSizedFIFOF(128)));
    Vector#(2,Vector#(32,RWire#(Bit#(8)))) notificationHead <- replicateM(replicateM(mkRWire));
    Vector#(2,Vector#(32,Wire#(Bool))) notificationGrant <- replicateM(replicateM(mkDWire(False)));
    Vector#(2,Reg#(UInt#(5))) completionRR <- replicateM(mkReg(0));
    Reg#(Bool) preferUpperCompletion <- mkReg(False);
    rule initialize(initIndex<256);
        for(Integer l=0;l<32;l=l+1) completed[l].upd(truncate(pack(initIndex)),0);
        for(Integer r=0;r<valueOf(readers);r=r+1)returned[r].upd(truncate(pack(initIndex)),0);
        if(initIndex<128)begin freeSlots[0].enq(truncate(pack(initIndex*2)));freeSlots[1].enq(truncate(pack(initIndex*2+1)));end
        initIndex <= initIndex+1;
    endrule
    for(Integer r=0;r<valueOf(readers);r=r+1) begin
        rule offer(initIndex==256 && issueQ[r].notFull && orderQ[r].notFull);
            offered[r].wset(inputQ[r].first);
        endrule
        rule admit if(admitted[r].wget matches tagged Valid .tr);
            let req=inputQ[r].first.request;
            if(req.bytes==0 || req.bytes>512)
                $fatal(1,"invalid IO read size");
            nextSequence[r]<=nextSequence[r]+1;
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
            let tr=orderQ[r].first;
            if(returned[r].sub(tr.returnSlot)==tr.tag)doneHead[r].wset(tr);
        endrule
    end
    rule allocate(initIndex==256);
        Vector#(readers,UInt#(9)) used=occupancy;
        UInt#(9) reserved=0;
        for(Integer r=0;r<valueOf(readers);r=r+1)if(occupancy[r]<4)reserved=reserved+4-occupancy[r];
        Bit#(readers) selected=0;Vector#(readers,Maybe#(TaggedRead)) tags=replicate(tagged Invalid);
        UInt#(9) grants=0;UInt#(8) rr=admitRR;
        UInt#(2) changed=0;
        for(Integer bank=0;bank<2;bank=bank+1)begin
            UInt#(1) selectedBank = reverseBanks ? fromInteger(1-bank) : fromInteger(bank);
            // Compare independent (phase, occ_tier, RR distance, reader) keys as a tree.
            // Every valid distance is smaller than 64, including at phase 255.
            Vector#(readers,Bit#(26)) keys=replicate(maxBound);
            Vector#(readers,UInt#(8)) distances=replicate(maxBound);
            for (Integer r=0;r<valueOf(readers);r=r+1) begin
                UInt#(8) distance=fromInteger(r)>=admitRR ? fromInteger(r)-admitRR : fromInteger(r+valueOf(readers))-admitRR;
                UInt#(9) others=reserved-(occupancy[r]<4?4-occupancy[r]:0);
                if (offered[r].wget matches tagged Valid .candidate) begin
                    if (selected[r]==0 && totalUsed+grants<256-others) begin
                        keys[r]={candidate.phase,candidate.occ_tier,pack(distance),fromInteger(r)};
                        distances[r]=distance;
                    end
                end
            end
            Bit#(26) key=fold(min,cons(maxBound,keys));
            UInt#(8) best=unpack(key[15:8]);
            UInt#(8) chosen=unpack(key[7:0]);
            UInt#(8) rrBest=fold(min,cons(maxBound,distances));
            if(best!=255 && grants<fromInteger(frontendTiles) && freeSlots[selectedBank].notEmpty)begin
                Bit#(24) gen=serial+zeroExtend(pack(grants));if(gen==0)$fatal(1,"memory tag generation exhausted");
                let slot=freeSlots[selectedBank].first;
                let winner=fromMaybe(?,offered[chosen].wget);
                let req=winner.request;
                if (best!=rrBest) changed=changed+1;
                TaggedRead tr=TaggedRead{read:req,tag:{gen,slot},returnSlot:nextSequence[chosen]};
                tags[chosen]=tagged Valid tr;
                pending[selectedBank].upd(slot[7:1],PendingRead{tr:tr,reader:chosen});
                for(Integer copy=0;copy<8;copy=copy+1)firstLane[selectedBank][copy].upd(slot[7:1],unpack(req.address[9:5]));
                freeSlots[selectedBank].deq;
                selected[chosen]=1;grants=grants+1;rr=chosen+1;if(rr==fromInteger(valueOf(readers)))rr=0;
            end
        end
        if(grants>0)reverseBanks<=!reverseBanks;
        if(changed!=0)overrides<=overrides+zeroExtend(pack(changed));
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
    // Release completed shared slots independently of stream delivery order.
    rule collectCompleted(initIndex==256);
        Vector#(2,Maybe#(PendingRead)) candidates=replicate(tagged Invalid);
        Vector#(2,UInt#(5)) selected=replicate(0);
        Vector#(2,UInt#(5)) nextCompletionRR=readVReg(completionRR);
        for(Integer bank=0;bank<2;bank=bank+1)begin
            UInt#(6) best=63;Bit#(8) chosenSlot=0;
            for(Integer l=0;l<32;l=l+1)begin
                UInt#(5) distance=fromInteger(l)-completionRR[bank];
                if(notificationHead[bank][l].wget matches tagged Valid .slot)begin
                    if(slot[0]==fromInteger(bank) && zeroExtend(distance)<best)begin
                        best=zeroExtend(distance);selected[bank]=fromInteger(l);chosenSlot=slot;
                    end
                end
            end
            if(best!=63)candidates[bank]=tagged Valid pending[bank].sub(chosenSlot[7:1]);
            if(candidates[bank] matches tagged Valid .p)begin
                Bool ready=True;
                for(Integer l=0;l<32;l=l+1)
                    if(needsLane(p.tr.read,l) && completed[l].sub(truncate(p.tr.tag))!=p.tr.tag)ready=False;
                if(!ready)candidates[bank]=tagged Invalid;
                nextCompletionRR[bank]=selected[bank]+1;
            end
        end
        if(candidates[0] matches tagged Valid .a &&& candidates[1] matches tagged Valid .b &&& a.reader==b.reader)begin
            // Advance the losing selector independently; advancing both
            // makes the two ports repeatedly collide on the same reader.
            nextCompletionRR[preferUpperCompletion?1:0]=selected[preferUpperCompletion?1:0];
            candidates[preferUpperCompletion?0:1]=tagged Invalid;
            preferUpperCompletion<=!preferUpperCompletion;
        end
        for(Integer bank=0;bank<2;bank=bank+1)completionRR[bank]<=nextCompletionRR[bank];
        Vector#(readers,Maybe#(TaggedRead)) finished=replicate(tagged Invalid);
        for(Integer bank=0;bank<2;bank=bank+1)begin
            if(candidates[bank] matches tagged Valid .p)begin
                finished[p.reader]=tagged Valid p.tr;
                notificationGrant[bank][selected[bank]]<=True;
            end
        end
        for(Integer r=0;r<valueOf(readers);r=r+1)
            if(finished[r] matches tagged Valid .tr)delivered[r].wset(tr);
    endrule
    for(Integer bank=0;bank<2;bank=bank+1)begin
        for(Integer l=0;l<32;l=l+1)begin
            rule exposeNotification(notifications[bank][l].notEmpty);notificationHead[bank][l].wset(notifications[bank][l].first);endrule
            rule popNotification(notificationGrant[bank][l]);notifications[bank][l].deq;endrule
        end
    end
    for(Integer r=0;r<valueOf(readers);r=r+1)begin
        rule markReturned (initIndex==256 &&& delivered[r].wget matches tagged Valid .tr);
            returned[r].upd(tr.returnSlot,tr.tag);
            freed[r].wset(truncate(tr.tag));
        endrule
    end
    rule retireArbitrate(initIndex==256);
        Bit#(readers) selected=0;UInt#(8) rr=retireRR;
        for(Integer port=0;port<frontendTiles;port=port+1)begin
            UInt#(8) best=255;UInt#(8) chosen=0;
            for(Integer r=0;r<valueOf(readers);r=r+1)begin
                UInt#(8) distance=fromInteger(r)>=retireRR ? fromInteger(r)-retireRR : fromInteger(r+valueOf(readers))-retireRR;
                if(selected[r]==0 && isValid(doneHead[r].wget) && distance<best)begin best=distance;chosen=fromInteger(r);end
            end
            if(best!=255)begin selected[chosen]=1;rr=chosen+1;if(rr==fromInteger(valueOf(readers)))rr=0;end
        end
        for(Integer r=0;r<valueOf(readers);r=r+1)if(selected[r]==1)retireGrant[r]<=True;
        retireRR<=rr;
    endrule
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
        reqs[r]=interface Put;
            method Action put(ChipletRead req);
                inputQ[r].enq(PhasedRead{request:req,phase:0,occ_tier:0});
            endmethod
        endinterface;
        rsps[r]=toGet(outputQ[r]);
        rule retire(retireGrant[r]);
            let tr=orderQ[r].first;orderQ[r].deq;outputQ[r].enq(tr.read);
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
                if(value matches tagged Valid .tag)begin
                    completed[l].upd(truncate(tag),tag);
                    UInt#(1) bank=unpack(tag[0]);
                    if(firstLane[bank][l/4].sub(tag[7:1])==fromInteger(l))begin
                        if(!notifications[bank][l].notFull)$fatal(1,"completion notification overflow");
                        notifications[bank][l].enq(truncate(tag));
                    end
                end
            endmethod
        endinterface;
    end
    interface phasedRequests=map(toPut,inputQ);
    method priorityOverrides=overrides;
    interface requests=reqs;interface responses=rsps;interface lanes=ports;
    method Bool idle;
        Bool b=totalUsed==0;
        for(Integer r=0;r<valueOf(readers);r=r+1)b=b && !inputQ[r].notEmpty && !outputQ[r].notEmpty && !orderQ[r].notEmpty && !issueQ[r].notEmpty;
        return b;
    endmethod
endmodule
endpackage
