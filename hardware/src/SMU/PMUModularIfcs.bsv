package PMUModularIfcs;

// ============================================================================
// Frozen Monomorphic Shared Contract (v3: Radius-Independent BFS_DEPTH = 1..64)
// for the 9-Module (* synthesize *) Modular PMU
// ============================================================================
// Rules enforced across all (* synthesize *) boundaries:
//   1. 100% concrete monomorphic Bits-packable method arguments and returns
//      (0 interface parameters on (* synthesize *) modules).
//   2. Zero rule-driven cross-boundary combinational value->Action loops:
//      value methods read Reg / ConfigReg / RegFile / CReg[0];
//      Action methods write Reg / RegFile.upd / CReg[1] / FIFOF / RWire->canon.
//   3. Radius-independent O(1) per-PMU memory for arbitrary BFS_DEPTH = 1..64:
//      - Self-describing PageHandle = VPReference { x, y, vp } (~23b) eliminates
//        any 2048-page / 896-remote-page translation cap.
//      - mkPhysicalTileBankServer stores O(1) BankPageFooter per physical page
//        it owns (1,152 entries), updated in-band on portA / FIFO-ordered
//        noc_out NocClose and returned on footer-prefetch / Frame-0 queries.
//      - mkVPDescriptorCore & mkOoOPrefetchAG hold fixed 512-entry O(1) Active
//        Link-TLBs refilled seamlessly from BankPageFooter for chains > 512 pages.
//   4. Strict 3-domain phase-reconfiguration survival:
//      - mkPhysicalTileBankServer & mkPMUSpillMeshRouter NEVER reset on reconfigure.
//      - mkOoOPrefetchAG & CH_IO ROB inside mkVirtualSpillClient NEVER reset on
//        reconfigure (prefetched OoO streams survive across phases).
//      - CH_MODE ROB, mkWriteAG, mkReadAG, mkVPDescriptorCore, and
//        mkDiagonalTranspose32Stage reconfigure cleanly once mode_exec_empty.

import Vector::*;
import GetPut::*;
import ClientServer::*;
import Connectable::*;
import CommitIfc::*;
import Parameters::*;
import Types::*;
import PMUTypes::*;
import PMUTokenDescriptor::*;
import Configs::*;
import MemoryBackendIfc::*;

// ============================================================================
// 1. Self-Describing PageHandle, BankHandle, BankPageFooter & ROB Tag Geometry
// ============================================================================

typedef 1152 LOCAL_BANK_HANDLES;
typedef 512  LINK_TLB_ENTRIES;
typedef 2048 VPD_QUEUE_SLOTS;
typedef 48   VTM_ROB_SLOTS;
typedef 32   VTM_CH_ROB_SLOTS;

// Self-describing page handle: names either a local BankHandle (x==px && y==py)
// or any remote donor lease (x, y, vp) at arbitrary BFS_DEPTH = 1..64.
typedef VPReference PageHandle;
typedef PageHandle  VirtualPageId; // Alias for self-describing PageHandle
typedef Bit#(11)    BankHandle;    // Local 0..1151 physical page index in BankServer
typedef Bit#(9)     LinkTlbIdx;    // Legacy 9b index alias
typedef Bit#(11)    QSlotIdx;      // 0..2047 tagless queue pool slot index
typedef Bit#(12)    QSlotTicket;   // [11]=1: queued QSlotIdx[10:0]; 12'd0: spilled overflow
typedef Bit#(3)     FrameOffset;   // 0..7 (FRAMES_PER_SET = 8)
typedef Bit#(3)     EvictPri;      // 0..7 (7 = pinned / non-evictable)
typedef Bit#(6)     RobTag;        // [5] = 0: CH_MODE (0..31), [5:4] = 2'b10: CH_IO (32..47)
typedef Bit#(5)     ChRobSlot;     // CH_MODE 32-slot ROB index (0..31)

function Bool isQueuedTicket(QSlotTicket t) = (t[11] == 1'b1);
function QSlotIdx ticketToQSlot(QSlotTicket t) = t[10:0];
function QSlotTicket makeQSlotTicket(QSlotIdx idx) = { 1'b1, idx };

typedef struct {
    PageHandle  page;
    FrameOffset offset;
} PageSlotId deriving (Bits, Eq, FShow);
typedef PageSlotId VirtualSlotId;

typedef struct {
    PageHandle  page;
    QSlotTicket qslot;
} TaggedPage deriving (Bits, Eq, FShow);
typedef TaggedPage TaggedVPage;

// O(1) per-physical-page footer stored at the owner/donor BankServer (1,152 entries)
typedef struct {
    Bool        has_link;
    VPReference next_ref;
    FrameOffset link_idx;
    FrameOffset commit_idx;
    Bool        terminal_none;
} BankPageFooter deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(BankPageFooter)) BankPageFooterBits;

typedef struct {
    PageHandle     page;
    BankPageFooter footer;
} PageFooterRsp deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(PageFooterRsp)) PageFooterRspBits;

// 4-page intra-donor forward (next_ref) / backward (prev_ref) footer batch
typedef struct {
    PageHandle start_page;
    Bool       is_bwd;
    UInt#(2)   hops_m1; // 0..3 -> 1..4 intra-donor hops
} IoFooterBatchReq deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(IoFooterBatchReq)) IoFooterBatchReqBits;

typedef struct {
    PageHandle             start_page;
    Bool                   is_bwd;
    UInt#(3)               count; // 0..4 resolved links in links[0..count-1]
    Vector#(4, PageHandle) links;
} IoFooterBatchRsp deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(IoFooterBatchRsp)) IoFooterBatchRspBits;

function PageSlotId makePageSlot(PageHandle p, FrameOffset off);
    return PageSlotId { page: p, offset: off };
endfunction

function Bool isLocalPageHandle(PageHandle p, PMUCoord px, PMUCoord py);
    return (p.x == px && p.y == py);
endfunction

function Bool isLocalSramPageHandle(PageHandle p, PMUCoord px, PMUCoord py);
    return (p.x == px && p.y == py && p.vp < fromInteger(valueOf(SETS)));
endfunction

function BankHandle pageHandleToBank(PageHandle p);
    return zeroExtend(pack(p.vp));
endfunction

function PageHandle bankToPageHandle(PMUCoord px, PMUCoord py, BankHandle h);
    return VPReference { x: px, y: py, vp: unpack(truncate(h)) };
endfunction

function BankPageFooter emptyBankPageFooter();
    return BankPageFooter {
        has_link: False,
        next_ref: VPReference { x: 0, y: 0, vp: 0 },
        link_idx: 0,
        commit_idx: 0,
        terminal_none: False
    };
endfunction

typedef enum {
    ALLOC_ELASTIC_3TIER = 2'd0, // Local SRAM -> Neighbor Donor -> Local Off-Chip
    ALLOC_NO_OFFCHIP    = 2'd1, // Local SRAM -> Neighbor Donor ONLY (IO Prefetch)
    ALLOC_PIN_LOCAL     = 2'd2, // Local SRAM ONLY, non-evictable (SmallPool, active IO)
    ALLOC_LOCAL_PLUS_OC = 2'd3  // Local SRAM -> Local Off-Chip ONLY (Accum2D / local_only)
} VTMAllocPolicy deriving (Bits, Eq, FShow);

typedef enum {
    TIER_UNMAPPED   = 2'd0,
    TIER_LOCAL_SRAM = 2'd1,
    TIER_LOCAL_OC   = 2'd2,
    TIER_REMOTE_NBR = 2'd3
} VTMTier deriving (Bits, Eq, FShow);

// ============================================================================
// 1b. Shared Wire-Encoding Helpers for Remote Donor ROB Reads & BankPageFooter
// ============================================================================
// Guarantees bit-exact agreement between PhysicalTileBankServer.portN and
// VirtualSpillClient without altering external PMUTypes packet formats:
//   - Single-tile ROB read: MsgReqLoad.frame_limit = {1'b1, 2'b00, tag[4:0]} (!= 0).
//   - Footer-only Link-TLB prefetch: MsgReqLoad.frame_limit == 0,
//     discard_successor == True, loc.idx[0] = is_io_channel (0=CH_MODE, 1=CH_IO).
//   - Single-tile load reply: PMUNocMsg { operation: NocData, is_load: True },
//     RobTag = { needs_successor, store_rank[3:0] }, plus full BankPageFooter
//     echoed in { isValid(next), next.Valid.{x,y,vp}, next.Valid.idx, loc.idx, eos }.
//   - Footer-only prefetch reply: PMUNocMsg { operation: NocClose, is_load: True },
//     is_io_channel = store_rank[0], full BankPageFooter in same fields.
//   - In-band FIFO-ordered remote link/close update: PMUNocMsg { operation: NocClose,
//     is_load: False } over noc_out (zero out_upd cross-VC race!).

function PMUReqDataMsg encodeRemoteDataReq(PMUCoord ox, PMUCoord oy,
                                           PageSlotId slot, RobTag tag);
    Bit#(8) fl = { 1'b1, 1'b0, tag };
    VPStorageLoc loc = VPStorageLoc {
        x: slot.page.x, y: slot.page.y, vp: slot.page.vp, idx: unpack(slot.offset)
    };
    return PMUReqDataMsg {
        hdr: mkHdr(ox, oy, slot.page.x, slot.page.y),
        body: MsgReqLoad { loc: loc, frame_limit: unpack(fl), discard_successor: False }
    };
endfunction

function PMUReqDataMsg encodeRemoteFooterPrefetchReq(PMUCoord ox, PMUCoord oy,
                                                     PageHandle page, Bool is_io_channel);
    VPStorageLoc loc = VPStorageLoc {
        x: page.x, y: page.y, vp: page.vp, idx: is_io_channel ? 1 : 0
    };
    return PMUReqDataMsg {
        hdr: mkHdr(ox, oy, page.x, page.y),
        body: MsgReqLoad { loc: loc, frame_limit: 0, discard_successor: True }
    };
endfunction

// Donor-side chained burst read for CH_IO (slots 32..63):
//   frame_limit = { 2'b11, pages_m1[1], start_slot[4:0] },
//   loc.idx     = { 2'b00, pages_m1[0] }, discard_successor = True.
// Donor streams up to (pages_m1 + 1) * 8 tiles (8..32), autonomously chasing
// local BankPageFooter.next_ref links on the same donor at 1.0 tile/cycle.
function PMUReqDataMsg encodeRemoteChainReadReq(PMUCoord ox, PMUCoord oy,
                                                PageHandle start_pg,
                                                UInt#(5) start_slot,
                                                UInt#(2) pages_m1);
    Bit#(2) pm1_b = pack(pages_m1);
    Bit#(8) fl = { 2'b11, pm1_b[1], pack(start_slot) };
    VPStorageLoc loc = VPStorageLoc {
        x: start_pg.x, y: start_pg.y, vp: start_pg.vp, idx: unpack({ 2'b00, pm1_b[0] })
    };
    return PMUReqDataMsg {
        hdr: mkHdr(ox, oy, start_pg.x, start_pg.y),
        body: MsgReqLoad { loc: loc, frame_limit: unpack(fl), discard_successor: True }
    };
endfunction

function Bool isRemoteChainReadReq(MsgReqLoad req);
    return (pack(req.frame_limit)[7:6] == 2'b11) && req.discard_successor;
endfunction

function UInt#(5) decodeRemoteChainStartSlot(MsgReqLoad req);
    return unpack(pack(req.frame_limit)[4:0]);
endfunction

function UInt#(6) decodeRemoteChainMaxTiles(MsgReqLoad req);
    Bit#(2) pm1_b = { pack(req.frame_limit)[5], pack(req.loc.idx)[0] };
    UInt#(6) pages = zeroExtend(unpack(pm1_b)) + 1;
    return pages << 3;
endfunction

function Bool isRemoteFooterPrefetchReq(MsgReqLoad req);
    return (req.frame_limit == 0 && req.discard_successor);
endfunction

// 4-page intra-donor forward/backward footer batch request (Client -> Donor):
//   frame_limit = { 2'b01, 3'b000, hops_m1[1:0], is_bwd }, discard_successor = True.
function PMUReqDataMsg encodeRemoteFooterBatchReq(PMUCoord ox, PMUCoord oy,
                                                  IoFooterBatchReq breq);
    Bit#(8) fl = { 2'b01, 3'b000, pack(breq.hops_m1), pack(breq.is_bwd) };
    VPStorageLoc loc = VPStorageLoc {
        x: breq.start_page.x, y: breq.start_page.y, vp: breq.start_page.vp, idx: 1
    };
    return PMUReqDataMsg {
        hdr: mkHdr(ox, oy, breq.start_page.x, breq.start_page.y),
        body: MsgReqLoad { loc: loc, frame_limit: unpack(fl), discard_successor: True }
    };
endfunction

function Bool isRemoteFooterBatchReq(MsgReqLoad req);
    return (pack(req.frame_limit)[7:6] == 2'b01) && req.discard_successor;
endfunction

function Bool decodeRemoteFooterBatchIsBwd(MsgReqLoad req);
    return (pack(req.frame_limit)[0] == 1'b1);
endfunction

function UInt#(3) decodeRemoteFooterBatchMaxHops(MsgReqLoad req);
    UInt#(2) hm1 = unpack(pack(req.frame_limit)[2:1]);
    return zeroExtend(hm1) + 1;
endfunction

function Bool decodeRemoteFooterReqIsIO(MsgReqLoad req);
    return (pack(req.loc.idx)[0] == 1'b1);
endfunction

function RobTag decodeRemoteReqRobTag(MsgReqLoad req);
    return pack(req.frame_limit)[5:0];
endfunction

function PMUNocMsg encodeRemoteLoadRsp(PMUCoord donor_x, PMUCoord donor_y,
                                       PMUCoord cli_x, PMUCoord cli_y,
                                       VirtualPointer donor_vp, RobTag tag,
                                       PMUTaggedTile tile, BankPageFooter ftr);
    Maybe#(VPStorageLoc) nxt = ftr.has_link
        ? tagged Valid VPStorageLoc {
              x: ftr.next_ref.x, y: ftr.next_ref.y,
              vp: ftr.next_ref.vp, idx: unpack(ftr.link_idx) }
        : tagged Invalid;
    VPStorageLoc loc = VPStorageLoc {
        x: donor_x, y: donor_y, vp: donor_vp, idx: unpack(ftr.commit_idx)
    };
    return PMUNocMsg {
        hdr: mkHdr(donor_x, donor_y, cli_x, cli_y),
        operation: (tag[5] == 1'b1) ? NocAccumUpdate : NocData,
        needs_successor: (tag[4] == 1'b1),
        is_load: True,
        body: MsgStoreLoad {
            data: tile,
            loc: loc,
            next: nxt,
            eos: ftr.terminal_none,
            store_rank: unpack(tag[3:0])
        }
    };
endfunction

function PMUNocMsg encodeRemoteFooterPrefetchRsp(PMUCoord donor_x, PMUCoord donor_y,
                                                 PMUCoord cli_x, PMUCoord cli_y,
                                                 VirtualPointer donor_vp, Bool is_io_channel,
                                                 BankPageFooter ftr);
    Maybe#(VPStorageLoc) nxt = ftr.has_link
        ? tagged Valid VPStorageLoc {
              x: ftr.next_ref.x, y: ftr.next_ref.y,
              vp: ftr.next_ref.vp, idx: unpack(ftr.link_idx) }
        : tagged Invalid;
    VPStorageLoc loc = VPStorageLoc {
        x: donor_x, y: donor_y, vp: donor_vp, idx: unpack(ftr.commit_idx)
    };
    PMUTaggedTile zero_tile = unpack(0);
    return PMUNocMsg {
        hdr: mkHdr(donor_x, donor_y, cli_x, cli_y),
        operation: NocClose,
        needs_successor: is_io_channel,
        is_load: True,
        body: MsgStoreLoad {
            data: zero_tile,
            loc: loc,
            next: nxt,
            eos: ftr.terminal_none,
            store_rank: is_io_channel ? 1 : 0
        }
    };
endfunction

function Bool isRemoteFooterPrefetchRsp(PMUNocMsg msg);
    return msg.is_load && (msg.operation == NocClose) && (pack(msg.body.store_rank)[1] == 1'b0);
endfunction

function PMUNocMsg encodeRemoteFooterBatchRsp(PMUCoord donor_x, PMUCoord donor_y,
                                              PMUCoord cli_x, PMUCoord cli_y,
                                              IoFooterBatchRsp brsp);
    Bit#(SizeOf#(Vector#(4, PageHandle))) lbits = pack(brsp.links);
    PMUTaggedTile payload = unpack(0);
    payload.t = zeroExtend(lbits);
    VPStorageLoc loc = VPStorageLoc {
        x: brsp.start_page.x, y: brsp.start_page.y,
        vp: brsp.start_page.vp, idx: unpack(pack(brsp.count))
    };
    Bit#(4) sr = { 1'b0, pack(brsp.is_bwd), 2'b11 };
    return PMUNocMsg {
        hdr: mkHdr(donor_x, donor_y, cli_x, cli_y),
        operation: NocClose,
        needs_successor: True,
        is_load: True,
        body: MsgStoreLoad {
            data: payload,
            loc: loc,
            next: tagged Invalid,
            eos: False,
            store_rank: unpack(sr)
        }
    };
endfunction

function Bool isRemoteFooterBatchRsp(PMUNocMsg msg);
    return msg.is_load && (msg.operation == NocClose) && (pack(msg.body.store_rank)[1] == 1'b1);
endfunction

function IoFooterBatchRsp decodeRemoteFooterBatchRsp(PMUNocMsg msg);
    Bit#(4) sr = pack(msg.body.store_rank);
    Bit#(SizeOf#(Vector#(4, PageHandle))) lbits = truncate(pack(msg.body.data.t));
    return IoFooterBatchRsp {
        start_page: VPReference { x: msg.body.loc.x, y: msg.body.loc.y, vp: msg.body.loc.vp },
        is_bwd:     (sr[2] == 1'b1),
        count:      unpack(pack(msg.body.loc.idx)),
        links:      unpack(lbits)
    };
endfunction

// Donor-side chained load reply:
//   is_load == True, operation == NocAccumDrain (intermediate) or NocAccumForce (final beat).
//   body.loc = { donor_x, donor_y, donor_vp, beat_off }, body.next = ftr.next_ref.
function PMUNocMsg encodeRemoteChainLoadRsp(PMUCoord donor_x, PMUCoord donor_y,
                                            PMUCoord cli_x, PMUCoord cli_y,
                                            VirtualPointer donor_vp,
                                            FrameOffset beat_off,
                                            UInt#(5) rob_slot,
                                            Bool is_last,
                                            PMUTaggedTile tile,
                                            BankPageFooter ftr);
    Maybe#(VPStorageLoc) nxt = ftr.has_link
        ? tagged Valid VPStorageLoc {
              x: ftr.next_ref.x, y: ftr.next_ref.y,
              vp: ftr.next_ref.vp, idx: unpack(ftr.link_idx) }
        : tagged Invalid;
    VPStorageLoc loc = VPStorageLoc {
        x: donor_x, y: donor_y, vp: donor_vp, idx: unpack(beat_off)
    };
    Bit#(5) sb = pack(rob_slot);
    return PMUNocMsg {
        hdr: mkHdr(donor_x, donor_y, cli_x, cli_y),
        operation: is_last ? NocAccumForce : NocAccumDrain,
        needs_successor: (sb[4] == 1'b1),
        is_load: True,
        body: MsgStoreLoad {
            data: tile,
            loc: loc,
            next: nxt,
            eos: ftr.terminal_none,
            store_rank: unpack(sb[3:0])
        }
    };
endfunction

function Bool isRemoteChainLoadRsp(PMUNocMsg msg);
    return msg.is_load && (msg.operation == NocAccumDrain || msg.operation == NocAccumForce);
endfunction

function Bool isRemoteChainLoadLast(PMUNocMsg msg);
    return msg.is_load && (msg.operation == NocAccumForce);
endfunction

function UInt#(5) decodeRemoteChainRspSlot(PMUNocMsg msg);
    return unpack({ pack(msg.needs_successor), pack(msg.body.store_rank)[3:0] });
endfunction

function PageHandle decodeRemoteChainRspPage(PMUNocMsg msg);
    return VPReference { x: msg.body.loc.x, y: msg.body.loc.y, vp: msg.body.loc.vp };
endfunction

function FrameOffset decodeRemoteChainRspOff(PMUNocMsg msg);
    return pack(msg.body.loc.idx);
endfunction

function Bool decodeRemoteFooterRspIsIO(PMUNocMsg msg);
    return msg.needs_successor;
endfunction

function RobTag decodeRemoteRspRobTag(PMUNocMsg msg);
    Bit#(1) b5 = (msg.operation == NocAccumUpdate) ? 1'b1 : 1'b0;
    return { b5, pack(msg.needs_successor), pack(msg.body.store_rank)[3:0] };
endfunction

function PageFooterRsp decodeRemoteRspFooter(PMUNocMsg msg);
    PageHandle pg = VPReference {
        x: msg.body.loc.x, y: msg.body.loc.y, vp: msg.body.loc.vp
    };
    VPReference nref = VPReference { x: 0, y: 0, vp: 0 };
    FrameOffset lidx = 0;
    Bool hlink = False;
    if (msg.body.next matches tagged Valid .nl) begin
        hlink = True;
        nref  = VPReference { x: nl.x, y: nl.y, vp: nl.vp };
        lidx  = pack(nl.idx);
    end
    return PageFooterRsp {
        page: pg,
        footer: BankPageFooter {
            has_link: hlink,
            next_ref: nref,
            link_idx: lidx,
            commit_idx: pack(msg.body.loc.idx),
            terminal_none: msg.body.eos
        }
    };
endfunction

function PMUNocMsg encodeRemoteLinkOrCloseMsg(PMUCoord ox, PMUCoord oy,
                                              PageHandle page, FrameOffset idx,
                                              Maybe#(PageHandle) next_page,
                                              Bool terminal_none, EvictPri pri);
    Maybe#(VPStorageLoc) nxt = tagged Invalid;
    if (next_page matches tagged Valid .np)
        nxt = tagged Valid VPStorageLoc { x: np.x, y: np.y, vp: np.vp, idx: 0 };
    VPStorageLoc loc = VPStorageLoc {
        x: page.x, y: page.y, vp: page.vp, idx: unpack(idx)
    };
    PMUTaggedTile zero_tile = unpack(0);
    return PMUNocMsg {
        hdr: mkHdr(ox, oy, page.x, page.y),
        operation: NocClose,
        needs_successor: isValid(next_page),
        is_load: False,
        body: MsgStoreLoad {
            data: zero_tile,
            loc: loc,
            next: nxt,
            eos: terminal_none,
            store_rank: unpack(zeroExtend(pri))
        }
    };
endfunction

// ============================================================================
// 2. Configurable Prefetch Headroom (`Total` when K=0, `Total - K` + OoO Removal)
// ============================================================================

typedef struct {
    Bool      override_en;
    UInt#(16) reserve_k_tiles;
    UInt#(8)  local_sram_reserve_sets;
} PrefetchReserveCfg deriving (Bits, Eq, FShow); // 25 bits

typedef Bit#(SizeOf#(PrefetchReserveCfg)) PrefetchReserveCfgBits;

function PrefetchReserveCfg defaultPrefetchReserveCfg();
    return PrefetchReserveCfg {
        override_en: False,
        reserve_k_tiles: 0,
        local_sram_reserve_sets: 8
    };
endfunction

function PrefetchReserveCfg makeTotalMinusKReserveCfg(UInt#(16) k_tiles);
    UInt#(16) k_sets16 = (k_tiles + 7) >> 3;
    UInt#(8)  k_sets8  = (k_sets16 > fromInteger(valueOf(SETS)))
                           ? fromInteger(valueOf(SETS))
                           : truncate(k_sets16);
    return PrefetchReserveCfg {
        override_en: True,
        reserve_k_tiles: k_tiles,
        local_sram_reserve_sets: k_sets8
    };
endfunction

// ============================================================================
// 3. Unified 6-Op Atomic RMW Encoding (13 Bits -- Shared by Mode Accum & Accum2D)
// ============================================================================

typedef enum {
    PMU_DTYPE_BF16  = 2'd0,
    PMU_DTYPE_FP32  = 2'd1,
    PMU_DTYPE_INT32 = 2'd2
} PMUArithType deriving (Bits, Eq, FShow);

typedef enum {
    RMW_OVERWRITE        = 3'd0, // Plain write (no read-modify-write)
    RMW_ADD_UPDATE       = 3'd1, // NocAccumUpdate: tile += in
    RMW_ADD_DRAIN        = 3'd2, // NocAccumDrain:  tile += in, update st/t_st
    RMW_ADD_FORCE        = 3'd3, // NocAccumForce:  tile += 0 (EndToken flush)
    RMW_ADD_RETILE_DRAIN = 3'd4, // NocAccumRetileDrain: tile += in, preserve old.st
    RMW_ADD_RETILE_FORCE = 3'd5, // NocAccumRetileForce: tile += 0, preserve old.st
    RMW_MERGE_ROWS       = 3'd6  // PR #3 Accum2D PACK_SUBROW splice (dst_row, num_rows_m1)
} VTMRmwKind deriving (Bits, Eq, FShow);

typedef struct {
    VTMRmwKind   kind;        // 3b
    PMUArithType dtype;       // 2b
    UInt#(4)     dst_row;     // 4b (0..15 start row for RMW_MERGE_ROWS)
    UInt#(4)     num_rows_m1; // 4b (0..15 -> 1..16 rows merged for RMW_MERGE_ROWS)
} VTMRmwOp deriving (Bits, Eq, FShow); // 13 bits exact!

typedef Bit#(SizeOf#(VTMRmwOp))           VTMRmwOpBits;
typedef Bit#(SizeOf#(PMUTaggedTile))      PMUTaggedTileBits;
typedef Bit#(SizeOf#(PMUTokenDescriptor)) PMUTokenDescBits;

function VTMRmwOp rmwOverwrite();
    return VTMRmwOp { kind: RMW_OVERWRITE, dtype: PMU_DTYPE_BF16, dst_row: 0, num_rows_m1: 0 };
endfunction

// ============================================================================
// 4. Physical Bank Server <-> Virtual Spill Client & Mesh Router Contracts
// ============================================================================

typedef struct {
    BankHandle         handle;
    FrameOffset        offset;
    PMUTaggedTile      tile;
    VTMRmwOp           rmw_op;
    Bool               page_complete;
    Bool               terminal_none;
    Maybe#(PageHandle) next_page;
    EvictPri           evict_pri;
} LocalBankWriteReq deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(LocalBankWriteReq)) LocalBankWriteReqBits;

typedef struct {
    BankHandle         handle;
    FrameOffset        idx;
    Maybe#(PageHandle) next_page;     // Valid -> sets footer has_link=True, next_ref, link_idx=idx
    Bool               terminal_none; // True  -> sets footer terminal_none=True, commit_idx>=idx
    Bool               seal_evict;    // True  -> marks page sealed/eligible for eviction at evict_pri
    EvictPri           evict_pri;
} LocalBankFooterUpd deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(LocalBankFooterUpd)) LocalBankFooterUpdBits;

typedef struct {
    RobTag            tag;
    PMUTaggedTile     tile;
    Bool              was_offchip;
    BankPageFooter    footer;
} LocalBankReadRsp deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(LocalBankReadRsp)) LocalBankReadRspBits;

typedef struct {
    Bool      bank_ready;
    UInt#(9)  free_sram_sets;
    UInt#(9)  sram_capacity_sets;
    UInt#(11) free_oc_sets;
    Bool      can_alloc_elastic;
    Bool      can_alloc_no_oc;
    Bool      can_alloc_pin;
    Bool      can_alloc_loc_oc;
    Bool      can_alloc_spec_ooo;
    Bool      rmw_busy;
} LocalBankStatusSnap deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(LocalBankStatusSnap)) LocalBankStatusSnapBits;

interface LocalBankServerPortIfc;
    (* always_ready *) method LocalBankStatusSnapBits status_snap();
    (* always_ready *) method Bool can_alloc_handle(VTMAllocPolicy pol, Bool is_speculative_ooo);
    // Returns Valid tuple2(handle, is_onchip_sram) and resets BankPageFooter[handle]
    method ActionValue#(Maybe#(Tuple2#(BankHandle, Bool))) alloc_handle(VTMAllocPolicy pol, EvictPri pri, Bool is_speculative_ooo);
    method Action free_handle(BankHandle h);
    (* always_ready *) method Bool is_handle_sram(BankHandle h);
    (* always_ready *) method Bool write_ready(BankHandle h, VTMRmwKind kind);
    method Action put_write_or_rmw(LocalBankWriteReqBits req_bits);
    method Action upd_footer_or_seal(LocalBankFooterUpdBits upd_bits);
    (* always_ready *) method Bool can_put_rd_req(BankHandle h);
    method Action put_rd_req(BankHandle h, FrameOffset idx, RobTag tag);
    (* always_ready *) method Bool has_rd_rsp();
    (* always_ready *) method LocalBankReadRspBits peek_rd_rsp();
    method Action ack_rd_rsp();
    // 0-BRAM-port local BankPageFooter read for Link-TLB refill (Bool is_io_channel)
    (* always_ready *) method Bool can_put_footer_req();
    method Action put_footer_req(BankHandle h, Bool is_io_channel);
    (* always_ready *) method Bool has_footer_rsp();
    (* always_ready *) method Tuple3#(BankHandle, Bool, BankPageFooterBits) peek_footer_rsp();
    method Action ack_footer_rsp();
    // 0-BRAM-port 4-page local forward/backward footer batch walk for Barbell Deque
    (* always_ready *) method Bool can_put_footer_batch_req();
    method Action put_footer_batch_req(IoFooterBatchReqBits req_bits);
    (* always_ready *) method Bool has_footer_batch_rsp();
    (* always_ready *) method IoFooterBatchRspBits peek_footer_batch_rsp();
    method Action ack_footer_batch_rsp();
    // Emits handles lazily evicted LOC_ONCHIP -> LOC_OFFCHIP so VSC updates its local SRAM bitmap
    (* always_ready *) method Bool has_evicted_handle();
    (* always_ready *) method BankHandle peek_evicted_handle();
    (* always_ready *) method Action ack_evicted_handle();
    (* always_ready, always_enabled *)
    method Action set_prefetch_reserve_cfg(PrefetchReserveCfgBits cfg_bits);
endinterface

interface LocalBankClientPortIfc;
    (* always_ready, always_enabled *)
    method Action put_status_snap(LocalBankStatusSnapBits snap_bits);
    (* always_ready *) method PrefetchReserveCfgBits reserve_cfg_out();
    (* always_ready *) method Bool active_store_busy_out();
    (* always_ready *) method Bool has_alloc_req();
    (* always_ready *) method Tuple3#(VTMAllocPolicy, EvictPri, Bool) peek_alloc_req();
    method Action put_alloc_rsp(Maybe#(Tuple2#(BankHandle, Bool)) rsp);
    interface Get#(BankHandle)                       free_req;
    (* always_ready *) method Bool has_write_req();
    (* always_ready *) method LocalBankWriteReqBits peek_write_req();
    method Action ack_write_req();
    interface Get#(LocalBankFooterUpdBits)           footer_upd_req;
    (* always_ready *) method Bool has_rd_req();
    (* always_ready *) method Tuple3#(BankHandle, FrameOffset, RobTag) peek_rd_req();
    method Action ack_rd_req();
    (* always_ready *) method Bool can_put_rd_rsp();
    method Action put_rd_rsp(LocalBankReadRspBits rsp_bits);
    interface Get#(Tuple2#(BankHandle, Bool))        footer_rd_req;
    (* always_ready *) method Bool can_put_footer_rsp();
    method Action put_footer_rsp(Tuple3#(BankHandle, Bool, BankPageFooterBits) rsp);
    interface Get#(IoFooterBatchReqBits)             footer_batch_rd_req;
    (* always_ready *) method Bool can_put_footer_batch_rsp();
    method Action put_footer_batch_rsp(IoFooterBatchRspBits rsp_bits);
    (* always_ready *)
    method Action notify_evicted_handle(BankHandle ev_h);
endinterface

interface DonorBankServerPortIfc;
    // Space lease requests arriving at this PMU from neighbors
    (* always_ready *) method Bool can_put_space_req();
    method Action put_space_req(PMUReqSpaceBits req_bits, Bit#(2) in_dir);
    (* always_ready *) method Bool has_space_rsp();
    (* always_ready *) method Tuple2#(Bit#(2), PMURspSpaceBits) peek_space_rsp();
    method Action ack_space_rsp();
    // Remote page deallocation arriving at this donor
    (* always_ready *) method Bool can_put_dealloc();
    method Action put_dealloc(VirtualPointer donor_vp);
    // Remote data read or frame_limit==0 BankPageFooter prefetch requests arriving at this donor
    (* always_ready *) method Bool can_put_req_data();
    method Action put_req_data(PMUReqDataBits req_bits);
    // Incoming bulk NoC messages targeting this donor (RemoteStore, in-band NocClose link/seal, RemoteAccum)
    (* always_ready *) method Bool can_put_noc_msg();
    method Action put_noc_msg(PMUNocBits msg_bits);
    // Outgoing donor load / footer-prefetch replies (PMUNocBits) & remote accum completions
    (* always_ready *) method Bool has_noc_reply();
    (* always_ready *) method PMUNocBits peek_noc_reply();
    method Action ack_noc_reply();
    (* always_ready *) method Bool has_accum_ack();
    (* always_ready *) method PMUAccumCompletionBits peek_accum_ack();
    method Action ack_accum_ack();
endinterface

interface PhysicalTileBankServerIfc;
    method Action set_spill_origin(PMUCoord ox, PMUCoord oy, Bit#(NUM_DIRS) cross_dirs);
    (* always_ready, always_enabled *)
    method Action set_active_store_busy(Bool busy);
    interface LocalBankServerPortIfc portL;
    interface DonorBankServerPortIfc portN;
    (* always_ready *) method Bool offchip_read_credit_wanted();
    (* always_ready *) method Bool offchip_write_credit_wanted();
    (* always_ready, always_enabled *) method Action offchip_read_credit_grant(Bool g);
    (* always_ready, always_enabled *) method Action offchip_write_credit_grant(Bool g);
    method Action print_bank_stats();
endinterface

// Client <-> Mesh Router packet channels (all registered FIFOs inside router -> CF!)
interface SpillMeshClientSideIfc;
    // Outgoing client space lease broadcast/probe (mask of directions 0..3)
    (* always_ready *) method Bool can_send_space_req(Bit#(NUM_DIRS) dir_mask);
    method Action send_space_req(Bit#(NUM_DIRS) dir_mask, PMUReqSpaceBits req_bits);
    (* always_ready *) method Bool has_space_rsp();
    (* always_ready *) method Tuple2#(Bit#(2), PMURspSpaceBits) peek_space_rsp();
    method Action ack_space_rsp();
    // Outgoing client remote deallocation
    interface Put#(PMUDeallocBits)         send_dealloc;
    // Outgoing client remote read or footer-prefetch request
    interface Put#(PMUReqDataBits)         send_req_data;
    // Outgoing client bulk NoC message (RemoteStore, FIFO-ordered NocClose link/seal, RemoteAccum)
    interface Put#(PMUNocBits)             send_noc;
    // Incoming load & footer-prefetch responses targeting this client
    interface Get#(PMUNocBits)             recv_load_rsp;
    // Incoming remote accumulation completions targeting this client
    interface Get#(PMUAccumCompletionBits) recv_accum_ack;
endinterface

interface SpillMeshDonorSideIfc;
    interface Get#(Tuple2#(Bit#(2), PMUReqSpaceBits)) donor_space_req;
    interface Put#(Tuple2#(Bit#(2), PMURspSpaceBits)) donor_space_rsp;
    interface Get#(VirtualPointer)                    donor_dealloc;
    interface Get#(PMUReqDataBits)                    donor_req_data;
    interface Get#(PMUNocBits)                        donor_noc_in;
    interface Put#(PMUNocBits)                        donor_noc_reply;
    interface Put#(PMUAccumCompletionBits)            donor_accum_ack;
endinterface

interface PMUSpillMeshRouterIfc;
    method Action set_spill_origin(PMUCoord ox, PMUCoord oy, Bit#(NUM_DIRS) cross_dirs);
    interface SpillMeshClientSideIfc clientPort;
    interface SpillMeshDonorSideIfc  donorPort;
    // External chiplet/group PMUSpillEndpoint mesh channels
    interface Vector#(NUM_DIRS, Get#(PMUReqSpaceBits))        out_req_space;
    interface Vector#(NUM_DIRS, Get#(PMURspSpaceBits))        out_rsp_space;
    interface Vector#(NUM_DIRS, Get#(PMUDeallocBits))         out_dealloc;
    interface Vector#(NUM_DIRS, Get#(PMUUpdBits))             out_upd;
    interface Vector#(NUM_DIRS, Get#(PMUAccumCompletionBits)) out_accum_ack;
    interface Vector#(NUM_DIRS, Get#(PMUReqDataBits))         out_req_data;
    interface Vector#(NUM_DIRS, Put#(PMUReqSpaceBits))        in_req_space;
    interface Vector#(NUM_DIRS, Put#(PMURspSpaceBits))        in_rsp_space;
    interface Vector#(NUM_DIRS, Put#(PMUDeallocBits))         in_dealloc;
    interface Vector#(NUM_DIRS, Put#(PMUUpdBits))             in_upd;
    interface Vector#(NUM_DIRS, Put#(PMUAccumCompletionBits)) in_accum_ack;
    interface Vector#(NUM_DIRS, Put#(PMUReqDataBits))         in_req_data;
    interface Get#(PMUNocBits) noc_out;
    interface Put#(PMUNocBits) noc_in;
    (* always_ready *) method Bool has_remote_output();
    (* always_ready *) method Bool mesh_queues_empty();
endinterface

// Connectable glue between DonorBankServerPortIfc and SpillMeshDonorSideIfc
instance Connectable#(SpillMeshDonorSideIfc, DonorBankServerPortIfc);
    module mkConnection#(SpillMeshDonorSideIfc rtr, DonorBankServerPortIfc bnk)(Empty);
        rule fwd_space_req (bnk.can_put_space_req());
            let {d, req} <- rtr.donor_space_req.get();
            bnk.put_space_req(req, d);
        endrule
        rule fwd_space_rsp (bnk.has_space_rsp());
            let rsp = bnk.peek_space_rsp();
            rtr.donor_space_rsp.put(rsp);
            bnk.ack_space_rsp();
        endrule
        rule fwd_dealloc (bnk.can_put_dealloc());
            let vp <- rtr.donor_dealloc.get();
            bnk.put_dealloc(vp);
        endrule
        rule fwd_req_data (bnk.can_put_req_data());
            let req <- rtr.donor_req_data.get();
            bnk.put_req_data(req);
        endrule
        rule fwd_noc_in (bnk.can_put_noc_msg());
            let msg <- rtr.donor_noc_in.get();
            bnk.put_noc_msg(msg);
        endrule
        rule fwd_noc_reply (bnk.has_noc_reply());
            rtr.donor_noc_reply.put(bnk.peek_noc_reply());
            bnk.ack_noc_reply();
        endrule
        rule fwd_accum_ack (bnk.has_accum_ack());
            rtr.donor_accum_ack.put(bnk.peek_accum_ack());
            bnk.ack_accum_ack();
        endrule
    endmodule
endinstance

interface SpillMeshClientPortIfc;
    (* always_ready *) method Bool has_space_req();
    (* always_ready *) method Tuple2#(Bit#(NUM_DIRS), PMUReqSpaceBits) peek_space_req();
    method Action ack_space_req();
    (* always_ready *) method Bool can_put_space_rsp();
    method Action put_space_rsp(Tuple2#(Bit#(2), PMURspSpaceBits) rsp);
    interface Get#(PMUDeallocBits)         dealloc_out;
    interface Get#(PMUReqDataBits)         req_data_out;
    interface Get#(PMUNocBits)             noc_out;
    interface Put#(PMUNocBits)             load_rsp_in;
    interface Put#(PMUAccumCompletionBits) accum_ack_in;
endinterface

instance Connectable#(LocalBankClientPortIfc, PhysicalTileBankServerIfc);
    module mkConnection#(LocalBankClientPortIfc cli, PhysicalTileBankServerIfc srv)(Empty);
        (* fire_when_enabled, no_implicit_conditions *)
        rule fwd_status_and_cfg;
            cli.put_status_snap(srv.portL.status_snap());
            srv.portL.set_prefetch_reserve_cfg(cli.reserve_cfg_out());
            srv.set_active_store_busy(cli.active_store_busy_out());
        endrule
        rule fwd_evict (srv.portL.has_evicted_handle());
            cli.notify_evicted_handle(srv.portL.peek_evicted_handle());
            srv.portL.ack_evicted_handle();
        endrule
        rule fwd_alloc (cli.has_alloc_req() && srv.portL.can_alloc_handle(tpl_1(cli.peek_alloc_req()), tpl_3(cli.peek_alloc_req())));
            let {pol, pri, spec} = cli.peek_alloc_req();
            let rsp <- srv.portL.alloc_handle(pol, pri, spec);
            cli.put_alloc_rsp(rsp);
        endrule
        rule fwd_free;
            let h <- cli.free_req.get();
            srv.portL.free_handle(h);
        endrule
        rule fwd_write (cli.has_write_req() && srv.portL.write_ready(0, RMW_OVERWRITE));
            srv.portL.put_write_or_rmw(cli.peek_write_req());
            cli.ack_write_req();
        endrule
        rule fwd_footer_upd;
            let upd <- cli.footer_upd_req.get();
            srv.portL.upd_footer_or_seal(upd);
        endrule
        rule fwd_rd_req (cli.has_rd_req() && srv.portL.can_put_rd_req(0));
            let {h, idx, tag} = cli.peek_rd_req();
            srv.portL.put_rd_req(h, idx, tag);
            cli.ack_rd_req();
        endrule
        rule fwd_rd_rsp (srv.portL.has_rd_rsp() && cli.can_put_rd_rsp());
            cli.put_rd_rsp(srv.portL.peek_rd_rsp());
            srv.portL.ack_rd_rsp();
        endrule
        rule fwd_footer_rd_req (srv.portL.can_put_footer_req());
            let {h, is_io} <- cli.footer_rd_req.get();
            srv.portL.put_footer_req(h, is_io);
        endrule
        rule fwd_footer_rd_rsp (srv.portL.has_footer_rsp() && cli.can_put_footer_rsp());
            cli.put_footer_rsp(srv.portL.peek_footer_rsp());
            srv.portL.ack_footer_rsp();
        endrule
        rule fwd_footer_batch_req (srv.portL.can_put_footer_batch_req());
            let breq <- cli.footer_batch_rd_req.get();
            srv.portL.put_footer_batch_req(breq);
        endrule
        rule fwd_footer_batch_rsp (srv.portL.has_footer_batch_rsp() && cli.can_put_footer_batch_rsp());
            cli.put_footer_batch_rsp(srv.portL.peek_footer_batch_rsp());
            srv.portL.ack_footer_batch_rsp();
        endrule
    endmodule
endinstance

instance Connectable#(SpillMeshClientPortIfc, SpillMeshClientSideIfc);
    module mkConnection#(SpillMeshClientPortIfc cli, SpillMeshClientSideIfc rtr)(Empty);
        rule fwd_sreq (cli.has_space_req() && rtr.can_send_space_req(tpl_1(cli.peek_space_req())));
            let {mask, req} = cli.peek_space_req();
            rtr.send_space_req(mask, req);
            cli.ack_space_req();
        endrule
        rule fwd_srsp (rtr.has_space_rsp() && cli.can_put_space_rsp());
            cli.put_space_rsp(rtr.peek_space_rsp());
            rtr.ack_space_rsp();
        endrule
        mkConnection(cli.dealloc_out, rtr.send_dealloc);
        mkConnection(cli.req_data_out, rtr.send_req_data);
        mkConnection(cli.noc_out, rtr.send_noc);
        mkConnection(rtr.recv_load_rsp, cli.load_rsp_in);
        mkConnection(rtr.recv_accum_ack, cli.accum_ack_in);
    endmodule
endinstance

// ============================================================================
// 5. Radius-Independent Virtual Spill Client (Module 5) & OoO Prefetch AG (Module 9)
// ============================================================================
// mkVirtualSpillClient is 100% stream/context/list-agnostic and operates directly
// on self-describing PageHandle = VPReference { x, y, vp } (NO 896-page remote_vpt
// cap -- supports thousands of leased pages across BFS_DEPTH = 1..64!):
//   - portMode (CH_MODE ROB slots 0..15, backed by mode_ready_q[8] 64-tile cushion)
//   - portIO   (CH_IO   ROB slots 16..31, backed by io_ready_pages[16] 128-tile cushion)
// mkOoOPrefetchAG (Reset Domain B, persistent across reconfigure) encapsulates
// all 16 OoO contexts, unbounded forward VPReference chains via BankPageFooter +
// 512-entry sliding Link-TLB, O(1) 128-entry local-SRAM ooo_prev_sram for dynamic
// OoO removal (tail-drop/rewind), Total / (Total - K) reserve_k, and occ_tier.

typedef struct {
    UInt#(16) io_ready_free_pages;      // Free pre-leased pages in VSC io_ready_pages + available SRAM
    UInt#(16) total_io_allocated_pages; // Total pages currently leased to IO (local + arbitrary multi-hop donors)
    UInt#(9)  free_sram_sets;           // Current free local on-chip SRAM sets
    UInt#(9)  sram_capacity_sets;       // Total runtime local SRAM sets (DAM_PMU_SETS)
    Bool      local_sram_below_reserve; // True when free_sram_sets <= effective reserve_k sets
} VSCIOStatusSnap deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(VSCIOStatusSnap)) VSCIOStatusSnapBits;

typedef struct {
    PrefetchReserveCfg reserve_cfg;
    Bool               reservation_demand;
    Bool               in_order_demand;
    Bool               speculative_ooo_active;
} VSCIOControlSnap deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(VSCIOControlSnap)) VSCIOControlSnapBits;

typedef struct {
    PageSlotId         slot;
    PMUTaggedTile      tile;
    Bool               page_complete;
    Bool               terminal_none;
    Maybe#(PageHandle) next_page;
} VSCIOWriteReq deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(VSCIOWriteReq)) VSCIOWriteReqBits;

typedef struct {
    PageHandle         page;
    FrameOffset        idx;
    Maybe#(PageHandle) next_page;     // Valid -> links page@idx -> next_page (local or FIFO-ordered NocClose)
    Bool               terminal_none; // True  -> closes open tail page@idx
    Bool               seal_evict;
} VSCIOLinkSealReq deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(VSCIOLinkSealReq)) VSCIOLinkSealReqBits;

interface VSCModeServerPortIfc;
    (* always_ready *) method Bit#(4) can_alloc_mode_mask();
    (* always_ready *) method ActionValue#(PageHandle) alloc_mode_page(VTMAllocPolicy pol, EvictPri pri);
    method Action free_mode_page(PageHandle page);
    (* always_ready *) method Bool write_ready(PageHandle page, VTMRmwKind kind);
    (* always_ready *) method Action write_slot(PageSlotId slot, PMUTaggedTileBits tile_bits,
                             VTMRmwOpBits rmw_bits, Bool page_complete,
                             Bool terminal_none, EvictPri pri);
    // Updates BankPageFooter locally or via FIFO-ordered noc_out NocClose (link prev->next and/or seal/close tail)
    (* always_ready *) method Bool can_link_or_seal_mode_page(PageHandle page);
    (* always_ready *) method Action link_or_seal_page(PageHandle page, FrameOffset idx,
                                    Maybe#(PageHandle) next_page, Bool terminal_none,
                                    Bool seal_evict, EvictPri pri);
    (* always_ready *) method Bool is_onchip_sram(PageHandle page);

    // Explicit BankPageFooter prefetch / Frame-0 echo channel for > 512-page Link-TLB refill
    (* always_ready *) method Bool can_request_mode_footer();
    (* always_ready *) method Action request_mode_footer(PageHandle page);
    (* always_ready *) method Bool has_mode_footer_rsp();
    (* always_ready *) method PageFooterRspBits peek_mode_footer_rsp();
    method Action ack_mode_footer_rsp();

    (* always_ready *) method Bool can_issue_mode_read(PageHandle page);
    (* always_ready *) method Action issue_mode_read(PageSlotId slot, ChRobSlot mode_tag,
                                  Bool free_page_on_retire, Bool is_final_chunk_refund,
                                  Bool is_final_par_tile_refund);
    (* always_ready *) method Bool mode_resp_valid(ChRobSlot head_tag);
    (* always_ready *) method PMUTaggedTileBits mode_resp_peek(ChRobSlot head_tag);
    method Action mode_resp_ack(ChRobSlot head_tag);

    // Registered remote/offchip refund counters for GH #75 canon_rank_count
    (* always_ready *) method UInt#(2) peek_remote_oc_chunk_refunds();
    method Action clear_remote_oc_chunk_refunds();
    (* always_ready *) method UInt#(2) peek_remote_oc_par_tile_refunds();
    method Action clear_remote_oc_par_tile_refunds();

    // Cut-through linear ordering & Mode phase-reconfiguration drain
    (* always_ready *) method Bool mode_vtm_inflight_zero();
    (* always_ready *) method Bool mode_exec_empty();
    method Action reset_mode_context();
endinterface

interface VSCIOServerPortIfc;
    (* always_ready *) method VSCIOStatusSnapBits io_status_snap();
    (* always_ready, always_enabled *)
    method Action put_io_ctrl(VSCIOControlSnapBits ctrl_bits);
    // Notification whenever a local SRAM page (x==px, y==py, vp<128) is lazily evicted LOC_ONCHIP -> LOC_OFFCHIP
    (* always_ready *) method Maybe#(PageHandle) evicted_vp_out();
    // Pre-leased IO page stream from VSC io_ready_pages[16]: tuple2(page, is_onchip_sram)
    (* always_ready *) method Bool has_leased_io_page();
    (* always_ready *) method Tuple2#(PageHandle, Bool) peek_leased_io_page();
    method Action ack_leased_io_page();
    // Page release (serves both ordered drain retirement and dynamic OoO removal tail-drop)
    (* always_ready *) method Bool can_free_io_page();
    method Action free_io_page(PageHandle page);
    // Tile write into PageSlotId (local SRAM or arbitrary multi-hop neighbor donor)
    (* always_ready *) method Bool can_write_io_slot(PageHandle page);
    method Action write_io_slot(VSCIOWriteReqBits req_bits);
    (* always_ready *) method Bool can_link_or_seal_io_page(PageHandle page);
    method Action link_or_seal_io_page(VSCIOLinkSealReqBits req_bits);
    // BankPageFooter prefetch channel for unbounded (> 512-page) IO chains
    (* always_ready *) method Bool can_request_io_footer();
    method Action request_io_footer(PageHandle page);
    (* always_ready *) method Bool has_io_footer_rsp();
    (* always_ready *) method PageFooterRspBits peek_io_footer_rsp();
    method Action ack_io_footer_rsp();
    // 4-page forward (next_ref) / backward (prev_ref) Barbell footer batch channel
    (* always_ready *) method Bool can_request_io_footer_batch();
    method Action request_io_footer_batch(IoFooterBatchReqBits req_bits);
    (* always_ready *) method Bool has_io_footer_batch_rsp();
    (* always_ready *) method IoFooterBatchRspBits peek_io_footer_batch_rsp();
    method Action ack_io_footer_batch_rsp();
    // Ordered CH_IO ROB (slots 32..63) read issue, donor-chained bursts & in-order head retirement
    (* always_ready *) method Bool can_issue_io_read(PageHandle page);
    method Action issue_io_read(PageSlotId slot, Bool free_page_on_retire);
    (* always_ready *) method Bool can_issue_io_chain_read(UInt#(2) pages_m1);
    method Action issue_io_chain_read(PageHandle start_pg, UInt#(2) pages_m1, Bool free_pages_on_retire);
    (* always_ready *) method Bool has_io_chain_done();
    (* always_ready *) method Tuple3#(UInt#(6), PageHandle, Maybe#(PageHandle)) peek_io_chain_done();
    method Action ack_io_chain_done();
    (* always_ready *) method Bool io_resp_valid();
    (* always_ready *) method PMUTaggedTileBits io_resp_peek();
    method Action io_resp_ack();
endinterface

interface VSCIOClientPortIfc;
    (* always_ready, always_enabled *)
    method Action put_io_status(VSCIOStatusSnapBits snap_bits);
    (* always_ready *) method VSCIOControlSnapBits io_ctrl_out();
    (* always_ready, always_enabled *)
    method Action notify_evicted_vp(Maybe#(PageHandle) ev_vp);
    (* always_ready *) method Bool can_accept_leased_io_page();
    method Action put_leased_io_page(Tuple2#(PageHandle, Bool) leased);
    interface Get#(PageHandle)                       free_vp_req;
    (* always_ready *) method Bool has_io_write();
    (* always_ready *) method VSCIOWriteReqBits peek_io_write();
    method Action ack_io_write();
    (* always_ready *) method Bool has_io_link_seal();
    (* always_ready *) method VSCIOLinkSealReqBits peek_io_link_seal();
    method Action ack_io_link_seal();
    interface Get#(PageHandle)                       footer_prefetch_req;
    (* always_ready *) method Bool can_put_io_footer_rsp();
    method Action put_io_footer_rsp(PageFooterRspBits rsp_bits);
    interface Get#(IoFooterBatchReqBits)             footer_batch_req;
    (* always_ready *) method Bool can_put_io_footer_batch_rsp();
    method Action put_io_footer_batch_rsp(IoFooterBatchRspBits rsp_bits);
    (* always_ready *) method Bool has_io_rd_req();
    (* always_ready *) method Tuple2#(PageSlotId, Bool) peek_io_rd_req();
    method Action ack_io_rd_req();
    (* always_ready *) method Bool has_io_chain_rd_req();
    (* always_ready *) method Tuple3#(PageHandle, UInt#(2), Bool) peek_io_chain_rd_req();
    method Action ack_io_chain_rd_req();
    (* always_ready *) method Bool can_put_io_chain_done();
    method Action put_io_chain_done(Tuple3#(UInt#(6), PageHandle, Maybe#(PageHandle)) done_info);
    (* always_ready *) method Bool can_put_ordered_io_resp();
    method Action put_ordered_io_resp(PMUTaggedTileBits tile_bits);
endinterface

instance Connectable#(VSCIOClientPortIfc, VSCIOServerPortIfc);
    module mkConnection#(VSCIOClientPortIfc cli, VSCIOServerPortIfc srv)(Empty);
        (* fire_when_enabled, no_implicit_conditions *)
        rule fwd_io_status_ctrl;
            cli.put_io_status(srv.io_status_snap());
            srv.put_io_ctrl(cli.io_ctrl_out());
            cli.notify_evicted_vp(srv.evicted_vp_out());
        endrule
        rule fwd_io_lease (srv.has_leased_io_page() && cli.can_accept_leased_io_page());
            cli.put_leased_io_page(srv.peek_leased_io_page());
            srv.ack_leased_io_page();
        endrule
        rule fwd_io_free (srv.can_free_io_page());
            let pg <- cli.free_vp_req.get();
            srv.free_io_page(pg);
        endrule
        rule fwd_io_write (cli.has_io_write() && srv.can_write_io_slot(unpack(0)));
            srv.write_io_slot(cli.peek_io_write());
            cli.ack_io_write();
        endrule
        rule fwd_io_link_seal (cli.has_io_link_seal() && srv.can_link_or_seal_io_page(unpack(0)));
            srv.link_or_seal_io_page(cli.peek_io_link_seal());
            cli.ack_io_link_seal();
        endrule
        rule fwd_io_footer_req (srv.can_request_io_footer());
            let pg <- cli.footer_prefetch_req.get();
            srv.request_io_footer(pg);
        endrule
        rule fwd_io_footer_rsp (srv.has_io_footer_rsp() && cli.can_put_io_footer_rsp());
            cli.put_io_footer_rsp(srv.peek_io_footer_rsp());
            srv.ack_io_footer_rsp();
        endrule
        rule fwd_io_footer_batch_req (srv.can_request_io_footer_batch());
            let breq <- cli.footer_batch_req.get();
            srv.request_io_footer_batch(breq);
        endrule
        rule fwd_io_footer_batch_rsp (srv.has_io_footer_batch_rsp() && cli.can_put_io_footer_batch_rsp());
            cli.put_io_footer_batch_rsp(srv.peek_io_footer_batch_rsp());
            srv.ack_io_footer_batch_rsp();
        endrule
        rule fwd_io_rd_req (cli.has_io_rd_req() && srv.can_issue_io_read(unpack(0)));
            let {slot, free_on_ret} = cli.peek_io_rd_req();
            srv.issue_io_read(slot, free_on_ret);
            cli.ack_io_rd_req();
        endrule
        rule fwd_io_chain_rd_req (!cli.has_io_rd_req() && cli.has_io_chain_rd_req() && srv.can_issue_io_chain_read(tpl_2(cli.peek_io_chain_rd_req())));
            let {start_pg, pages_m1, free_on_ret} = cli.peek_io_chain_rd_req();
            srv.issue_io_chain_read(start_pg, pages_m1, free_on_ret);
            cli.ack_io_chain_rd_req();
        endrule
        rule fwd_io_chain_done (srv.has_io_chain_done() && cli.can_put_io_chain_done());
            cli.put_io_chain_done(srv.peek_io_chain_done());
            srv.ack_io_chain_done();
        endrule
        rule fwd_io_rd_rsp (srv.io_resp_valid() && cli.can_put_ordered_io_resp());
            cli.put_ordered_io_resp(srv.io_resp_peek());
            srv.io_resp_ack();
        endrule
    endmodule
endinstance

interface VirtualSpillClientIfc;
    method Action set_spill_origin(PMUCoord ox, PMUCoord oy, Bit#(NUM_DIRS) cross_dirs);
    (* always_ready *) method UInt#(32) total_borrowed_remote_pages();

    // Sub-ports wired via mkConnection to PhysicalTileBankServer & PMUSpillMeshRouter
    interface LocalBankClientPortIfc to_local_bank;
    interface SpillMeshClientPortIfc to_mesh_router;

    // Symmetric pure PageSlotId ports (zero StreamID / ChannelMessage / list state!)
    interface VSCModeServerPortIfc   portMode;
    interface VSCIOServerPortIfc     portIO;
endinterface

interface OoOPrefetchAGIfc;
    (* always_ready, always_enabled *)
    method Action set_prefetch_reserve_cfg(PrefetchReserveCfgBits cfg_bits);
    (* always_ready, always_enabled *)
    method Action set_regular_mode_pressure(Bool active_mode_demand);
    method Action set_spill_origin(PMUCoord ox, PMUCoord oy);

    // Public IO Prefetch & FIFO Context API (persistent across Mode reconfigure!)
    interface PMUFifoContextIfc fifo_context;
    (* always_ready *) method Bool can_put_fifo_beat();
    method Action put_fifo_beat(ChannelMessageBits cm_bits);
    (* always_ready *) method Bool ch_io_has_beat();
    // Bool is_end_token == True -> end of current fifo_output_owner stream; else PMUTaggedTile
    (* always_ready *) method Tuple3#(GlobalPortID, Bool, PMUTaggedTileBits) ch_io_peek_beat();
    (* always_ready *) method Action ch_io_ack_beat();
    (* always_ready *) method Bool fifo_replay_active();
    (* always_ready *) method Bit#(2) offchip_read_occ_tier();

    // Monomorphic Connectable port to mkVirtualSpillClient.portIO
    interface VSCIOClientPortIfc to_vsc_io;
endinterface

// ============================================================================
// 6. Stage 3 Streaming Diagonal Transpose Filter (Module 8 -- UNCHANGED!)
// ============================================================================

typedef struct {
    PMUTaggedTile ptt;          // Tile + stored st + t_st (0 if synthetic_zero)
    GlobalPortID  stream_id;
    UInt#(5)      blk_len;      // 1..16 valid tokens in current 2D transpose block
    UInt#(5)      split2d_row;  // Selected row index for rt_is_split2d
    Bool          t_last;       // Chunk / row close marker from 2D Batch AG
    Bool          batch_last;   // 2D batch close marker
    Bool          rep_last;     // Final repeat pass marker
    Bool          is_eos;       // Standalone Tag_EndToken beat
} VTMStreamBeat deriving (Bits, Eq, FShow);

typedef Bit#(SizeOf#(VTMStreamBeat))         VTMStreamBeatBits;
typedef Bit#(SizeOf#(RetileTransposeConfig)) RetileTransposeCfgBits;

// Proven schedule: {can_accept_beat, put_beat} CF {has_output, peek_output, ack_output}
interface DiagonalTranspose32StageIfc;
    method Action configure(Bool enable, RetileTransposeCfgBits cfg_bits);
    (* always_ready *) method Bool stage_empty();
    (* always_ready *) method Bool stage_active();
    (* always_ready *) method Bool can_accept_beat();
    method Action put_beat(VTMStreamBeatBits beat_bits);
    (* always_ready *) method Bool has_output();
    (* always_ready *) method ChannelMessageBits peek_output();
    method Action ack_output();
endinterface

// ============================================================================
// 7. Radius-Independent O(1) 512-Entry Link-TLB Descriptor Core (Module 4)
// ============================================================================

typedef struct {
    Bit#(1)     gen;
    FrameOffset commit_idx;
    Bool        terminal_none;
} PageTermEntry deriving (Bits, Eq, FShow);

typedef struct {
    Bit#(1)     gen;
    FrameOffset link_idx;
    PageHandle  next_vpage; // Kept as next_vpage (PageHandle) for PMUPatternCore parity
} PageLinkEntry deriving (Bits, Eq, FShow);

typedef struct {
    Bool               tlb_hit;       // False -> caller requests BankPageFooter refill for slot.page
    Bool               payload_ready; // True  -> frame <= commit_idx is committed and readable
    NextKind           nk;            // NEXT_FRAME / NEXT_SET / NEXT_NONE / NEXT_PENDING
    Maybe#(PageHandle) next_page;     // Valid when nk == NEXT_SET
    QSlotTicket        next_qslot;    // Queue slot ticket of next_page (12'd0 if spilled)
} VPTraverseRes deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(VPTraverseRes)) VPTraverseResBits;

interface VPDescriptorCoreIfc;
    method ActionValue#(QSlotTicket) init_page_gen(PageHandle freshly_leased_page);
    method Action write_slot(TaggedPage cur, FrameOffset idx, Bool is_chunk_term,
                             Maybe#(Tuple2#(TaggedPage, FrameOffset)) prev_to_link);
    method Action close_open_tail(TaggedPage tail_page, FrameOffset tail_idx);
    method Action install_refilled_footer(PageFooterRspBits rsp_bits);
    method Action notify_page_retired(PageHandle retired_page, QSlotTicket retired_qslot);
    (* always_ready *) method Tuple4#(Bool, Bool, PageHandle, QSlotTicket) lookup_cached_link(PageHandle page, QSlotTicket qslot);
    (* always_ready *) method VPTraverseResBits traverse_next(PageSlotId slot, QSlotTicket qslot);
    method Action reset_descriptors();
endinterface

// ============================================================================
// 8. Frontend Mode Config, Write-AG (Module 2) & Read-AG (Module 3)
// ============================================================================

typedef struct {
    Bool                          active;
    StopToken                     rank;
    Bool                          release_on_et;
    EvictPri                      evict_pri;
    Maybe#(StopToken)             accum_rank;
    PMUArithType                  accum_dtype;
    UInt#(16)                     internal_repeat;
    StopToken                     repeat_rank;
    Bool                          repeat_promotes;
    Maybe#(ParallelConfig)        parallel_cfg;
    Bool                          accum_reduces_t_st;
    Bool                          token_promotes_t_st;
    Bool                          passthrough;
    // Fast short-stream SmallPool
    Bool                          small_enabled;
    UInt#(16)                     small_slots;
    UInt#(16)                     small_repeats;
    UInt#(16)                     small_length;
    // 128-bucket Shuffle
    Bool                          shuffle_enabled;
    StopToken                     shuffle_logical_rank;
    UInt#(8)                      shuffle_num_buckets;
    ShuffleOffset                 shuffle_index_offset;
    // 2D RetileTranspose memory-staged configuration (Invalid when 1D or non-RT)
    Maybe#(RetileTransposeConfig) rt_cfg;
} PMUModeConfig deriving (Bits, Eq, FShow);

typedef Bit#(SizeOf#(PMUModeConfig)) PMUModeCfgBits;

// Note: 2D RetileTranspose memory-staged batches use ALLOC_LOCAL_PLUS_OC (local
// pages on the owner PMU), with base_page holding the batch's starting PageHandle
// (or contiguous batch pages tracked via ReadAG / base_page.vp + page_delta).
typedef struct {
    PageHandle    base_page;
    UInt#(5)      n_tok;
    UInt#(12)     b_cnt;
    UInt#(16)     entries;
    StopToken     batch_st;
    TileSt        batch_tst;
} RT2DBatchDesc deriving (Bits, Eq, FShow);

typedef enum {
    WRITE_APPEND_TILE = 3'd0, // Normal / Parallel / Shuffle / SmallPool / Passthrough / 2D-RT write
    WRITE_ACCUM_RMW   = 3'd1, // In-place RMW addend / MergeRows onto existing PageSlotId
    WRITE_ACCUM_DRAIN = 3'd2, // Final RMW addend (or +0 force-drain) + publish token
    WRITE_SMALL_FOLD  = 3'd3, // SmallPool rank=1, ar=2 frame-0 register fold (0 BRAM writes!)
    WRITE_DROP_TILE   = 3'd4, // Shuffle unmasked item drop (mask == 0)
    WRITE_CLOSE_END   = 3'd5  // Tag_EndToken stream close (with optional release_close / seal_page)
} WriteActionKind deriving (Bits, Eq, FShow);

typedef struct {
    WriteActionKind       kind;
    PMUTaggedTile         stamped_tile;
    VTMAllocPolicy        alloc_policy;
    VTMRmwOp              rmw_op;
    Maybe#(PageSlotId)    explicit_slot;     // Valid for RMW cursor or 2D-RT strided slot
    Bool                  close_chunk;       // Marks terminal_none & advances to fresh page
    Bool                  seal_partial_page; // Seals open partial page on close/EOS
    Bool                  emit_token;        // Publishes TokenOut to lookahead/token_out
    PMUTokenDescriptor    token_desc;
    Bool                  record_row_head;   // Parallel (0..255) or Shuffle (0..127) head capture
    Bit#(8)               row_or_bucket_idx; // 8-bit index for MAX_PARALLEL_HEADS = 256
    Bool                  switch_bucket;     // Shuffle multi-hot bucket cursor switch
    Bit#(7)               next_bucket_idx;
    Bool                  push_rt2d_batch;   // Pushes completed 2D-RT batch to ReadAG
    RT2DBatchDesc         rt2d_batch;
} WritePlan deriving (Bits, Eq, FShow);

typedef Bit#(SizeOf#(WritePlan)) WritePlanBits;

interface WriteAGIfc;
    (* always_ready *) method WritePlanBits peek_step(ChannelMessageBits cm_bits, Bool has_open_head);
    method Action commit_step(ChannelMessageBits cm_bits, PageSlotId committed_slot,
                              Maybe#(PageSlotId) next_accum_slot);
    (* always_ready *) method Bool wants_shuffle_mask();
    method Action accept_shuffle_mask(Bit#(128) local_mask, StopToken idx_st);
    method Action reconfigure(PMUModeCfgBits cfg_bits);
    (* always_ready *) method Bool accum_reducing();
    (* always_ready *) method Bool par_matrix_buffered();
    (* always_ready *) method Bool data_stream_closed();
endinterface

typedef enum {
    TRAV_SEQ_NEXT    = 3'd0, // Advance along linked list (idx+1 or NEXT_SET, or chain repeat/lookahead)
    TRAV_SEEK_HEAD   = 3'd1, // Jump to row_head_rf / cur_cursor_rf[slot_idx] (Parallel or Shuffle)
    TRAV_SEEK_OFFSET = 3'd2, // Strided 2D page offset (RetileTranspose 2D batch ring)
    TRAV_PT_PREVIEW  = 3'd3, // Emit payload of unclosed live passthrough tail without advancing/freeing
    TRAV_PT_RESOLVE  = 3'd4  // Metadata-only retirement of previewed frame once link settles (0 portB reads!)
} TraversalOp deriving (Bits, Eq, FShow);

typedef struct {
    TraversalOp   op;
    PageSlotId    target_slot;
    QSlotTicket   target_qslot;
    Bool          dealloc_page;         // Frees target_slot.page upon ROB retirement
    Bool          is_final_chunk_read;  // Drives GH #75 chunk refund (local issue or ROB capture)
    Bool          is_final_par_tile;    // Drives GH #75 parallel tile refund
    Bool          is_final_matrix_beat; // Resets parallel matrix buffered gate on retire
    Bool          is_et_last_beat;      // Triggers trailing data_out Tag_EndToken after retire
    StopToken     out_st_override;
    Bool          use_st_override;
    TileSt        out_tst_override;
    Bool          use_tst_override;
    Bool          promote_tst;
    StopToken     token_rel_st;
    Bool          par_read;
    Bool          synthetic_zero;       // PR #3 Phase 15 ragged 2D OOB zero-pad (0 portB reads!)
    Bit#(8)       retire_head_idx;
    // Stage-3 2D RetileTranspose stream metadata
    UInt#(5)      rt_blk_len;
    UInt#(5)      rt_split2d_row;
    Bool          rt_t_last;
    Bool          rt_batch_last;
    Bool          rt_rep_last;
} ReadIssuePlan deriving (Bits, Eq, FShow);

typedef Bit#(SizeOf#(ReadIssuePlan)) ReadIssuePlanBits;

typedef struct {
    PageHandle    page;
    QSlotTicket   qslot;
    Bool          free_vp;
    Bit#(8)       head_idx;
    Bool          matrix_done;
    Bool          shuffle_bucket_done;
    Bool          is_et_last;
} ModeRetireEntry deriving (Bits, Eq, FShow); // Payload-free retire_q!

typedef Bit#(SizeOf#(ModeRetireEntry)) ModeRetireEntryBits;

typedef struct {
    PageSlotId    slot;
    QSlotTicket   qslot;
    Bool          free_vp;
    Bool          pt_resolve;
    Bool          par_read;
    Bool          matrix_done;
    Bool          shuffle_bucket_done;
    Bool          is_et_last;
    Bit#(8)       head_idx;
    StopToken     out_st_override;
    Bool          use_st_override;
    TileSt        out_tst_override;
    Bool          use_tst_override;
    Bool          promote_tst;
    StopToken     token_rel_st;
    UInt#(5)      rt_blk_len;
    UInt#(5)      rt_split2d_row;
    Bool          rt_t_last;
    Bool          rt_batch_last;
    Bool          rt_rep_last;
} ModeRobMeta deriving (Bits, Eq, FShow);

typedef Bit#(SizeOf#(ModeRobMeta)) ModeRobMetaBits;

interface ReadAGIfc;
    (* always_ready *) method Bool can_accept_token();
    method Action accept_token(PMUTokenDescBits tok_bits);
    method Action accept_token_end();
    method Action notify_passthrough_head(PageHandle head_page, QSlotTicket head_qslot);
    method Action notify_stream_end_loc(Maybe#(PageSlotId) final_slot);
    method Action push_rt2d_batch(Bit#(SizeOf#(RT2DBatchDesc)) batch_bits);
    (* always_ready *) method Bool has_active_read();
    (* always_ready *) method Bit#(8) lookup_head_idx();
    (* always_ready *)
    method Maybe#(ReadIssuePlanBits) peek_issue(Bool payload_ready, NextKind nk,
                                                Maybe#(PageHandle) next_page,
                                                QSlotTicket next_qslot,
                                                PageSlotId head_slot,
                                                QSlotTicket head_qslot);
    method Action commit_issue(NextKind nk, Maybe#(PageHandle) next_page,
                               QSlotTicket next_qslot, PageSlotId head_slot,
                               QSlotTicket head_qslot);
    method Action on_retire(ModeRetireEntryBits retired_bits);
    (* always_ready *) method Maybe#(PMUTokenDescBits) pending_self_token();
    method Action ack_self_token();
    method Action reconfigure(PMUModeCfgBits cfg_bits);
endinterface

endpackage
