package FreezePMUMemory;
import FreezeAXI::*;
import BRAM::*;
import ClientServer::*;
import GetPut::*;
import PMUTypes::*;
import Types::*;
import Parameters::*;

typedef struct { StopToken st; TileSt t_st; EndToken et; }
    FreezeTileTags deriving (Bits, Eq, FShow);
interface FreezeTaggedMemory#(type a);
    interface BRAM2Port#(a,PMUTaggedTile) memory;
    interface FreezeAXIMaster payload;
    interface FreezeAXIMaster tags;
    method Bool pending();
    method Bool write_pending();
    method Bool error();
endinterface
// Tile and stop/end metadata use separate masters, preserving one complete
// tile per payload beat. Request acceptance and response consumption are atomic
// across the two adapters, even when the external channels stall independently.
module mkFreezeTaggedMemory(FreezeTaggedMemory#(a))
    provisos(Bits#(a,awidth), Add#(awidth,apad,64));
    FreezeMemory#(a,Tile) tile <- mkFreezeMemory;
    FreezeMemory#(a,FreezeTileTags) tag <- mkFreezeMemory;
    function BRAMServer#(a,PMUTaggedTile) combine(BRAMServer#(a,Tile) t, BRAMServer#(a,FreezeTileTags) m);
        return interface BRAMServer;
            interface Put request;
                method Action put(BRAMRequest#(a,PMUTaggedTile) req);
                    t.request.put(BRAMRequest {write:req.write, responseOnWrite:req.responseOnWrite,
                        address:req.address, datain:req.datain.t});
                    m.request.put(BRAMRequest {write:req.write, responseOnWrite:req.responseOnWrite,
                        address:req.address, datain:FreezeTileTags {st:req.datain.st, t_st:req.datain.t_st, et:req.datain.et}});
                endmethod
            endinterface
            interface Get response;
                method ActionValue#(PMUTaggedTile) get;
                    let td <- t.response.get;
                    let md <- m.response.get;
                    return PMUTaggedTile {t:td, st:md.st, t_st:md.t_st, et:md.et};
                endmethod
            endinterface
        endinterface;
    endfunction
    interface BRAM2Port memory;
        interface portA = combine(tile.memory.portA, tag.memory.portA);
        interface portB = combine(tile.memory.portB, tag.memory.portB);
        method Action portAClear(); tile.memory.portAClear; tag.memory.portAClear; endmethod
        method Action portBClear(); tile.memory.portBClear; tag.memory.portBClear; endmethod
    endinterface
    interface payload = tile.axi;
    interface tags = tag.axi;
    method Bool pending = tile.pending || tag.pending;
    method Bool write_pending = tile.write_pending || tag.write_pending;
    method Bool error = tile.error || tag.error;
endmodule
endpackage
