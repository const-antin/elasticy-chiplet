package OffChipMemory;

import Vector::*;
import FIFO::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import RegFile::*;
import Connectable::*;

import CacheTypes::*;
import Parameters::*;
import Types::*;

import Semi_FIFOF::*;
import AXI4_Types::*;

// Keep dynamic zero-counter statistics safe before display guards are evaluated.
(* noinline *)
function UInt#(32) offChipStatsDenominator(UInt#(32) count);
    return count == 0 ? 1 : count;
endfunction

// ================================================================
// Off-Chip Memory — dual AXI4 slave with paging and TLB
//
// The AXI address is a packed VirtualAddr scaled by the tile size in bytes,
// so an incoming address is decoded back into its VirtualAddr fields and the
// VPN is assembled from { stream id, compute type, page within stream }. See
// getVPN and the OC_VPN_* widths in CacheTypes.bsv.
// ================================================================

typedef struct {
    Bool                  valid;
    Bit#(vpnBits)         vpn;
    Bit#(pfnBits)         pfn;
} TLBEntry#(numeric type vpnBits, numeric type pfnBits)
    deriving (Bits, Eq, FShow);

typedef struct {
    Bool              valid;
    Bit#(pfnBits)     pfn;
} PageTableEntry#(numeric type pfnBits)
    deriving (Bits, Eq, FShow);

typedef enum {
    OC_IDLE,
    OC_READ_TRANSLATE,
    OC_READ_BURST,
    OC_WRITE_TRANSLATE,
    OC_WRITE_BURST,
    OC_WRITE_RESP
} OCState deriving (Bits, Eq, FShow);

interface OffChipMemory#(numeric type physPages,
                         numeric type pageSize,
                         numeric type tlbSize,
                         numeric type maxVirtPages);

    interface AXI4_S_IFC#(AXI_Id_Width, AXI_Addr_Width, AXI_Data_Width, AXI_User_Width) axi_data;
    interface AXI4_S_IFC#(AXI_Id_Width, AXI_Addr_Width, AXI_Meta_Width, AXI_User_Width) axi_meta;

    method Action displayStats();
endinterface

module mkOffChipMemory (OffChipMemory#(physPages, pageSize, tlbSize, maxVirtPages))
    provisos (
        Log#(pageSize, pageOffBits),
        Log#(maxVirtPages, vpnBits),
        Log#(physPages, pfnBits),

        Mul#(physPages, pageSize, totalPhysTiles),
        Log#(totalPhysTiles, physAddrBits),

        Add#(1, _a, tlbSize),
        Add#(pageOffBits, vpnBits, _vpnPlusOff),
        Add#(pageOffBits, pfnBits, physAddrBits),

        Bits#(TLBEntry#(vpnBits, pfnBits), tlbEntryBits),
        Bits#(PageTableEntry#(pfnBits), pteBits),

        Add#(pageOffBits, _b, 64),
        Add#(vpnBits, _c, 64),
        Add#(physAddrBits, _d, 64),
        Add#(_e, 8, physAddrBits),
        Add#(_f, TAdd#(pfnBits, 1), 32),
        Add#(0, vpnBits, 22)
    );

    RegFile#(Bit#(physAddrBits), Tile)     tileStore  <- mkRegFileFull;
    RegFile#(Bit#(physAddrBits), Bit#(32)) metaStore  <- mkRegFileFull;

    RegFile#(Bit#(vpnBits), PageTableEntry#(pfnBits)) pageTable <- mkRegFileFull;

    // A page-table entry is trusted only if its allocated frame points back
    // to this VPN. This avoids assuming uninitialised RegFile entries are 0.
    RegFile#(Bit#(pfnBits), Bit#(vpnBits)) frameOwner <- mkRegFileFull;
    Reg#(UInt#(TAdd#(pfnBits, 1))) nextFreeFrame <- mkReg(0);

    Vector#(tlbSize, Reg#(TLBEntry#(vpnBits, pfnBits))) tlb;
    for (Integer i = 0; i < valueOf(tlbSize); i = i + 1)
        tlb[i] <- mkReg(TLBEntry { valid: False, vpn: 0, pfn: 0 });

    Reg#(UInt#(TLog#(tlbSize))) tlbReplPtr <- mkReg(0);

    FIFOF#(AXI4_AW#(AXI_Id_Width, AXI_Addr_Width, AXI_User_Width)) f_data_aw <- mkFIFOF;
    FIFOF#(AXI4_W#(AXI_Data_Width, AXI_User_Width))                f_data_w  <- mkFIFOF;
    FIFOF#(AXI4_B#(AXI_Id_Width, AXI_User_Width))                  f_data_b  <- mkFIFOF;
    FIFOF#(AXI4_AR#(AXI_Id_Width, AXI_Addr_Width, AXI_User_Width)) f_data_ar <- mkFIFOF;
    FIFOF#(AXI4_R#(AXI_Id_Width, AXI_Data_Width, AXI_User_Width))  f_data_r  <- mkFIFOF;

    FIFOF#(AXI4_AW#(AXI_Id_Width, AXI_Addr_Width, AXI_User_Width)) f_meta_aw <- mkFIFOF;
    FIFOF#(AXI4_W#(AXI_Meta_Width, AXI_User_Width))                f_meta_w  <- mkFIFOF;
    FIFOF#(AXI4_B#(AXI_Id_Width, AXI_User_Width))                  f_meta_b  <- mkFIFOF;
    FIFOF#(AXI4_AR#(AXI_Id_Width, AXI_Addr_Width, AXI_User_Width)) f_meta_ar <- mkFIFOF;
    FIFOF#(AXI4_R#(AXI_Id_Width, AXI_Meta_Width, AXI_User_Width))  f_meta_r  <- mkFIFOF;

    Reg#(OCState) state <- mkReg(OC_IDLE);
    Reg#(Bit#(AXI_Addr_Width)) burstAddr    <- mkReg(0);
    Reg#(Bit#(8))              burstLen     <- mkReg(0);
    Reg#(Bit#(8))              burstCount   <- mkReg(0);
    Reg#(Bit#(AXI_Id_Width))   burstId      <- mkReg(0);
    Reg#(Bit#(physAddrBits))   physBaseAddr <- mkReg(0);

    Reg#(UInt#(32)) ctr_read_bursts    <- mkReg(0);
    Reg#(UInt#(32)) ctr_write_bursts   <- mkReg(0);
    Reg#(UInt#(32)) ctr_tiles_read     <- mkReg(0);
    Reg#(UInt#(32)) ctr_tiles_written  <- mkReg(0);
    // Write beats whose data strobes are all clear (absent sectors): no access.
    Reg#(UInt#(32)) ctr_masked_write_beats <- mkReg(0);
    Reg#(UInt#(32)) ctr_tlb_hits       <- mkReg(0);
    Reg#(UInt#(32)) ctr_tlb_misses     <- mkReg(0);
    Reg#(UInt#(32)) ctr_page_faults    <- mkReg(0);
    Reg#(UInt#(32)) ctr_total_cycles   <- mkReg(0);
    Reg#(UInt#(32)) ctr_busy_cycles    <- mkReg(0);
    Reg#(UInt#(32)) ctr_cold_reads     <- mkReg(0);
    Reg#(UInt#(32)) ctr_rereads        <- mkReg(0);

    RegFile#(Bit#(pfnBits), Bool) pfnWritten <- mkRegFileFull;

    function Bit#(64) axiAddrToTileIdx(Bit#(AXI_Addr_Width) addr);
        return addr >> valueOf(TLog#(TDiv#(SizeOf#(Tile), 8)));
    endfunction

    // Collision-free VPN = { stream id, compute type, page within stream }.
    //
    // Recovered from the VirtualAddr fields rather than by indexing absolute
    // bit positions of the packed address. The bit-position form silently
    // produces aliased page numbers whenever CACHE_TILE_IDX_W or StreamID
    // changes width, and aliasing here is near-invisible: two live streams
    // quietly share a physical frame and corrupt each other's tiles.
    function Bit#(vpnBits) getVPN(Bit#(64) tileIdx);
        VirtualAddr va = unpack(truncate(tileIdx));
        Bit#(64) page = zeroExtend(pack(va.tile_idx)) >> valueOf(pageOffBits);

        Bit#(64) idf = zeroExtend(pack(va.stream.id))
                       & ((1 << valueOf(OC_VPN_ID_BITS)) - 1);
        Bit#(64) ctf = zeroExtend(pack(va.stream.compute_type))
                       & ((1 << valueOf(OC_VPN_CT_BITS)) - 1);
        Bit#(64) pgf = page & ((1 << valueOf(OC_VPN_PAGE_BITS)) - 1);

        return truncate((idf << (valueOf(OC_VPN_CT_BITS) + valueOf(OC_VPN_PAGE_BITS)))
                        | (ctf << valueOf(OC_VPN_PAGE_BITS))
                        | pgf);
    endfunction

    function Bit#(pageOffBits) getPageOff(Bit#(64) tileIdx);
        return truncate(tileIdx);
    endfunction

    function Maybe#(Bit#(pfnBits)) tlbLookup(Bit#(vpnBits) vpn);
        Maybe#(Bit#(pfnBits)) result = tagged Invalid;
        for (Integer i = 0; i < valueOf(tlbSize); i = i + 1) begin
            let e = tlb[i];
            if (e.valid && e.vpn == vpn)
                result = tagged Valid e.pfn;
        end
        return result;
    endfunction

    function ActionValue#(Bit#(pfnBits)) translateVPN(Bit#(vpnBits) vpn);
        actionvalue
            let pte = pageTable.sub(vpn);
            Bit#(pfnBits) pfn;

            ctr_tlb_misses <= ctr_tlb_misses + 1;

            if (pte.valid && zeroExtend(unpack(pte.pfn)) < nextFreeFrame
                    && frameOwner.sub(pte.pfn) == vpn) begin
                pfn = pte.pfn;
            end else begin
                if (nextFreeFrame >= fromInteger(valueOf(physPages)))
                    $fatal(1, "OffChipMemory: physical frames exhausted; refusing address aliasing");
                pfn = truncate(pack(nextFreeFrame));
                frameOwner.upd(pfn, vpn);
                nextFreeFrame <= nextFreeFrame + 1;
                pageTable.upd(vpn, PageTableEntry { valid: True, pfn: pfn });
                ctr_page_faults <= ctr_page_faults + 1;
            end

            tlb[tlbReplPtr] <= TLBEntry { valid: True, vpn: vpn, pfn: pfn };
            if (tlbReplPtr == fromInteger(valueOf(tlbSize) - 1))
                tlbReplPtr <= 0;
            else
                tlbReplPtr <= tlbReplPtr + 1;

            return pfn;
        endactionvalue
    endfunction

    function Bit#(physAddrBits) physTileAddr(Bit#(pfnBits) pfn, Bit#(pageOffBits) off);
        return {pfn, off};
    endfunction

    (* no_implicit_conditions, fire_when_enabled *)
    rule ocCountCycles;
        ctr_total_cycles <= ctr_total_cycles + 1;
        if (state != OC_IDLE) ctr_busy_cycles <= ctr_busy_cycles + 1;
    endrule

    rule startRead (state == OC_IDLE && f_data_ar.notEmpty && f_meta_ar.notEmpty);
        let arData = f_data_ar.first; f_data_ar.deq;
        let arMeta = f_meta_ar.first; f_meta_ar.deq;

        burstAddr  <= arData.araddr;
        burstLen   <= arData.arlen;
        burstCount <= 0;
        burstId    <= arData.arid;

        let tileIdx = axiAddrToTileIdx(arData.araddr);
        let vpn = getVPN(tileIdx);
        let off = getPageOff(tileIdx);

        let tlbHit = tlbLookup(vpn);
        Bit#(pfnBits) pfn;
        if (tlbHit matches tagged Valid .p) begin
            pfn = p;
            ctr_tlb_hits <= ctr_tlb_hits + 1;
        end else begin
            pfn <- translateVPN(vpn);
        end

        physBaseAddr <= physTileAddr(pfn, off);
        state <= OC_READ_BURST;
        ctr_read_bursts <= ctr_read_bursts + 1;
        if (pfnWritten.sub(pfn))
            ctr_rereads <= ctr_rereads + 1;
        else
            ctr_cold_reads <= ctr_cold_reads + 1;
    endrule

    rule readBurst (state == OC_READ_BURST);
        let pAddr = physBaseAddr + zeroExtend(burstCount);
        let tileData = tileStore.sub(pAddr);
        let metaData = metaStore.sub(pAddr);
        Bool isLast = (burstCount == burstLen);

        f_data_r.enq(AXI4_R {
            rid: burstId,
            rdata: pack(tileData),
            rresp: axi4_resp_okay,
            rlast: isLast,
            ruser: 0
        });

        f_meta_r.enq(AXI4_R {
            rid: burstId,
            rdata: metaData,
            rresp: axi4_resp_okay,
            rlast: isLast,
            ruser: 0
        });

        ctr_tiles_read <= ctr_tiles_read + 1;

        if (isLast)
            state <= OC_IDLE;
        else
            burstCount <= burstCount + 1;
    endrule

    rule startWrite (state == OC_IDLE && !f_data_ar.notEmpty
                     && f_data_aw.notEmpty && f_meta_aw.notEmpty);
        let awData = f_data_aw.first; f_data_aw.deq;
        let awMeta = f_meta_aw.first; f_meta_aw.deq;

        burstAddr  <= awData.awaddr;
        burstLen   <= awData.awlen;
        burstCount <= 0;
        burstId    <= awData.awid;

        let tileIdx = axiAddrToTileIdx(awData.awaddr);
        let vpn = getVPN(tileIdx);
        let off = getPageOff(tileIdx);

        let tlbHit = tlbLookup(vpn);
        Bit#(pfnBits) pfn;
        if (tlbHit matches tagged Valid .p) begin
            pfn = p;
            ctr_tlb_hits <= ctr_tlb_hits + 1;
        end else begin
            pfn <- translateVPN(vpn);
        end

        physBaseAddr <= physTileAddr(pfn, off);
        state <= OC_WRITE_BURST;
        ctr_write_bursts <= ctr_write_bursts + 1;
        pfnWritten.upd(pfn, True);
    endrule

    rule writeBurst (state == OC_WRITE_BURST
                     && f_data_w.notEmpty && f_meta_w.notEmpty);
        let wData = f_data_w.first; f_data_w.deq;
        let wMeta = f_meta_w.first; f_meta_w.deq;

        let pAddr = physBaseAddr + zeroExtend(burstCount);
        // Cache bypass emits all-zero strobes for absent sectors. Honour
        // byte strobes on both buses so a partial write preserves memory.
        Vector#(TDiv#(AXI_Data_Width, 8), Bit#(8)) dataValue = unpack(pack(tileStore.sub(pAddr)));
        Vector#(TDiv#(AXI_Data_Width, 8), Bit#(8)) incomingData = unpack(wData.wdata);
        for (Integer b = 0; b < valueOf(TDiv#(AXI_Data_Width, 8)); b = b + 1)
            if (wData.wstrb[b] == 1) dataValue[b] = incomingData[b];
        Vector#(4, Bit#(8)) metaValue = unpack(metaStore.sub(pAddr));
        Vector#(4, Bit#(8)) incomingMeta = unpack(wMeta.wdata);
        for (Integer b = 0; b < 4; b = b + 1)
            if (wMeta.wstrb[b] == 1) metaValue[b] = incomingMeta[b];
        if (wData.wstrb != 0) tileStore.upd(pAddr, unpack(pack(dataValue)));
        if (wMeta.wstrb != 0) metaStore.upd(pAddr, pack(metaValue));

        // Count accesses to the modeled data store, not beats: an all-clear
        // strobe leaves memory untouched.
        if (wData.wstrb != 0) ctr_tiles_written <= ctr_tiles_written + 1;
        else ctr_masked_write_beats <= ctr_masked_write_beats + 1;

        if (wData.wlast)
            state <= OC_WRITE_RESP;
        else
            burstCount <= burstCount + 1;
    endrule

    rule writeResp (state == OC_WRITE_RESP);
        f_data_b.enq(AXI4_B {
            bid: burstId,
            bresp: axi4_resp_okay,
            buser: 0
        });
        f_meta_b.enq(AXI4_B {
            bid: burstId,
            bresp: axi4_resp_okay,
            buser: 0
        });
        state <= OC_IDLE;
    endrule

    interface AXI4_S_IFC axi_data;
        interface i_AW = to_FIFOF_I(f_data_aw);
        interface i_W  = to_FIFOF_I(f_data_w);
        interface o_B  = to_FIFOF_O(f_data_b);
        interface i_AR = to_FIFOF_I(f_data_ar);
        interface o_R  = to_FIFOF_O(f_data_r);
    endinterface

    interface AXI4_S_IFC axi_meta;
        interface i_AW = to_FIFOF_I(f_meta_aw);
        interface i_W  = to_FIFOF_I(f_meta_w);
        interface o_B  = to_FIFOF_O(f_meta_b);
        interface i_AR = to_FIFOF_I(f_meta_ar);
        interface o_R  = to_FIFOF_O(f_meta_r);
    endinterface

    method Action displayStats();
        UInt#(32) total_phys_capacity = fromInteger(valueOf(physPages) * valueOf(pageSize));
        UInt#(32) pages_allocated = zeroExtend(nextFreeFrame);
        UInt#(32) tiles_allocated = pages_allocated * fromInteger(valueOf(pageSize));
        UInt#(32) total_tlb = ctr_tlb_hits + ctr_tlb_misses;
        // Machine-readable totals of the cache hierarchy's off-chip traffic.
        // Actual accesses to the modeled off-chip data store (tiles), plus bursts.
        $display("CACHE_OFFCHIP {\"tiles_read\":%0d,\"tiles_written\":%0d,\"masked_write_beats\":%0d,\"cold_read_bursts\":%0d,\"reread_bursts\":%0d,\"read_bursts\":%0d,\"write_bursts\":%0d}",
                 ctr_tiles_read, ctr_tiles_written, ctr_masked_write_beats, ctr_cold_reads, ctr_rereads, ctr_read_bursts, ctr_write_bursts);
        $display("+----------------------------------------------------------");
        $display("| Off-Chip Memory  (%0d tile capacity, %0d pages x %0d tiles/page)",
                 total_phys_capacity, valueOf(physPages), valueOf(pageSize));
        $display("+----------------------------------------------------------");
        $display("| Read bursts:  %6d  (%0d tiles read)", ctr_read_bursts, ctr_tiles_read);
        $display("|   Cold reads:   %0d  (first fetch, never written back)", ctr_cold_reads);
        $display("|   Re-reads:     %0d  (fetching data previously written back)", ctr_rereads);
        $display("| Write bursts: %6d  (%0d tiles written)", ctr_write_bursts, ctr_tiles_written);
        $display("| Pages allocated: %0d / %0d  (%0d tiles used of %0d)",
                 pages_allocated, valueOf(physPages), tiles_allocated, total_phys_capacity);
        $display("| TLB: %0d hits, %0d misses", ctr_tlb_hits, ctr_tlb_misses);
        if (total_tlb > 0)
            $display("|   TLB hit rate: %0d%%", ctr_tlb_hits * 100 / offChipStatsDenominator(total_tlb));
        $display("| Page faults:  %6d  (new page allocations)", ctr_page_faults);
        $display("| Cycles:       %6d total, %0d busy (%0d%% utilization)",
                 ctr_total_cycles, ctr_busy_cycles,
                 (ctr_total_cycles > 0) ? (ctr_busy_cycles * 100 / offChipStatsDenominator(ctr_total_cycles)) : 0);
        $display("+----------------------------------------------------------");
    endmethod

endmodule

endpackage
