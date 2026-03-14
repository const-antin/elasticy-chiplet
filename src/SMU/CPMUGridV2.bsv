package CPMUGridV2;
import Types::*;
import PMUTypes::*;
import PMU::*;
import Vector::*;
import Parameters::*;
import Configs::*;
import Operation::*;

// ====================================================================
// BDPI imports for PMU v2 (wire+ack interface)
// ====================================================================
import "BDPI" function ActionValue#(int) c_pmu_grid_create(int w, int h);
import "BDPI" function Action c_pmu_tick_compute();
import "BDPI" function Action c_pmu_tick_commit();
import "BDPI" function Action c_pmu_tick();
import "BDPI" function Action c_pmu_set_rank(int x, int y, int rank);

// Data channel: BSV -> C
import "BDPI" function Bool c_pmu_can_put_data(int x, int y);
import "BDPI" function Action c_pmu_attach_data(int x, int y,
    Bit#(32) tag, Int#(32) st, Bit#(64) loc_bits, Bit#(32) dealloc,
    Bit#(TILE_SIZE_PMU) tile);
import "BDPI" function Bool c_pmu_data_accepted(int x, int y);

// Token channel: BSV -> C
import "BDPI" function Bool c_pmu_can_put_token(int x, int y);
import "BDPI" function Action c_pmu_attach_token(int x, int y,
    Bit#(32) tag, Int#(32) st, Bit#(64) loc_bits, Bit#(32) dealloc);
import "BDPI" function Bool c_pmu_token_accepted(int x, int y);

// Data channel: C -> BSV
import "BDPI" function Bool c_pmu_has_dataout(int x, int y);
import "BDPI" function ActionValue#(Bit#(CmsgBitsWidth)) c_pmu_get_dataout(int x, int y);
import "BDPI" function Action c_pmu_ack_dataout(int x, int y);

// Token channel: C -> BSV
import "BDPI" function Bool c_pmu_has_tokenout(int x, int y);
import "BDPI" function ActionValue#(Bit#(192)) c_pmu_get_tokenout(int x, int y);
import "BDPI" function Action c_pmu_deq_tokenout(int x, int y);

// NoC channel
import "BDPI" function Bool c_pmu_noc_can_put(int x, int y);
import "BDPI" function Action c_pmu_noc_put(int x, int y, NocChBits m);
import "BDPI" function Bool c_pmu_noc_can_get(int x, int y);
import "BDPI" function ActionValue#(NocChBits) c_pmu_noc_get(int x, int y);

// Reconfigure
import "BDPI" function ActionValue#(Bit#(512)) c_pmu_reconfigure(int x, int y, int rank);
import "BDPI" function Action c_pmu_restore(int x, int y, Bit#(512) state);

// ====================================================================
// Tile size constants (same as old CPMUGrid)
// ====================================================================
typedef 256 TILE_SIZE_PMU;
typedef TDiv#(TILE_SIZE_PMU, 32) NOC_CH_TILE_WORDS;
typedef TAdd#(NOC_CH_HEADER_WORDS, NOC_CH_TILE_WORDS) NOC_CH_WORDS;
typedef TMul#(NOC_CH_WORDS, 32) NOC_CH_BITS_WIDTH;
typedef Bit#(NOC_CH_BITS_WIDTH) NocChBits;

// ====================================================================
// NoC payload encode/decode (same layout as old, but with packed
// StorageLocation in loc/next fields)
// ====================================================================
function Bit#(32) getWord(NocChBits bits, Integer idx);
    return bits[32*idx + 31 : 32*idx];
endfunction

function NocChBits encodeNoCPayloadV2(NoCPayload p);
    Bit#(32) w0  = pack(p.tag);
    Bit#(32) w1  = zeroExtend(pack(p.origin.x));
    Bit#(32) w2  = zeroExtend(pack(p.origin.y));
    Bit#(32) w3  = zeroExtend(pack(p.target.x));
    Bit#(32) w4  = zeroExtend(pack(p.target.y));
    Bit#(32) w5  = zeroExtend(pack(p.data.st));

    // Pack loc as two 32-bit words (using the shared packed layout)
    Bit#(64) loc_packed = packStorageAddrAsLoc(p.loc);
    Bit#(32) w6  = loc_packed[31:0];
    Bit#(32) w7  = loc_packed[63:32];

    // Pack next as OptStorageLocation (bit 63 = valid)
    Bit#(64) next_packed = p.has_next ? (packStorageAddrAsLoc(p.next) | 64'h8000_0000_0000_0000)
                                       : 64'h0;
    Bit#(32) w8  = next_packed[31:0];
    Bit#(32) w9  = next_packed[63:32];

    Bit#(32) w10 = zeroExtend(pack(p.data.st));  // StopToken for the tile

    NocChBits bits = 0;
    bits[31:0]    = w0;
    bits[63:32]   = w1;
    bits[95:64]   = w2;
    bits[127:96]  = w3;
    bits[159:128] = w4;
    bits[191:160] = w5;
    bits[223:192] = w6;
    bits[255:224] = w7;
    bits[287:256] = w8;
    bits[319:288] = w9;
    bits[351:320] = w10;

    Integer hdrBits = valueOf(NOC_CH_HEADER_WORDS) * 32;
    Bit#(TILE_SIZE_PMU) tileBits = pack(p.data.t);
    bits[hdrBits + valueOf(TILE_SIZE_PMU) - 1 : hdrBits] = tileBits;
    return bits;
endfunction

function NoCPayload decodeNoCPayloadV2(NocChBits bits);
    NoCPayload p;
    let w0  = getWord(bits, 0);
    let w1  = getWord(bits, 1);
    let w2  = getWord(bits, 2);
    let w3  = getWord(bits, 3);
    let w4  = getWord(bits, 4);
    let w5  = getWord(bits, 5);
    let w6  = getWord(bits, 6);
    let w7  = getWord(bits, 7);
    let w8  = getWord(bits, 8);
    let w9  = getWord(bits, 9);
    let w10 = getWord(bits, 10);

    p.tag    = unpack(truncate(w0));
    p.origin = Coords{ x: unpack(truncate(w1)), y: unpack(truncate(w2)) };
    p.target = Coords{ x: unpack(truncate(w3)), y: unpack(truncate(w4)) };

    StopToken st = unpack(truncate(w5));

    Bit#(64) loc_packed = {w7, w6};
    p.loc = unpackLocAsStorageAddr(loc_packed);

    Bit#(64) next_packed = {w9, w8};
    p.has_next = (next_packed[63] == 1);
    p.next = p.has_next ? unpackLocAsStorageAddr(next_packed) : unpack(0);

    Integer hdrBits = valueOf(NOC_CH_HEADER_WORDS) * 32;
    Bit#(TILE_SIZE_PMU) tileBits = bits[hdrBits + valueOf(TILE_SIZE_PMU) - 1 : hdrBits];
    Tile t = unpack(tileBits);
    p.data = PMUTaggedTile{ t: t, st: st };

    return p;
endfunction

// ====================================================================
// StorageAddr <-> packed StorageLocation conversion
// These bridge the old BSV StorageAddr type with the new C packed layout.
// ====================================================================
// Pack Maybe#(StorageAddr) into 64-bit packed StorageLocation
// Used by ReconfigurableMemoryUnit for pause/resume state encoding
function Bit#(64) packStorageAddrMaybe(Maybe#(StorageAddr) m);
    case (m) matches
        tagged Valid .a: return packStorageAddrAsLoc(a) | 64'h8000_0000_0000_0000;
        tagged Invalid: return 0;
    endcase
endfunction

function Maybe#(StorageAddr) unpackStorageAddrMaybe(Bit#(64) w);
    if (w[63] == 0)
        return tagged Invalid;
    else
        return tagged Valid unpackLocAsStorageAddr(w);
endfunction

function Bit#(64) packStorageAddrAsLoc(StorageAddr a);
    Bit#(1)  kind  = 0;  // on-chip
    Bit#(8)  xb    = zeroExtend(pack(a.coords.x));
    Bit#(8)  yb    = zeroExtend(pack(a.coords.y));
    Bit#(16) setb  = zeroExtend(pack(a.set));
    Bit#(16) idxb  = zeroExtend(pack(a.frame));
    return zeroExtend(kind)
         | (zeroExtend(xb)   << 1)
         | (zeroExtend(yb)   << 9)
         | (zeroExtend(setb) << 17)
         | (zeroExtend(idxb) << 33);
endfunction

function StorageAddr unpackLocAsStorageAddr(Bit#(64) w);
    StorageAddr a;
    // bit 0 = kind (ignored, assume on-chip)
    a.coords.x = unpack(truncate(w[8:1]));
    a.coords.y = unpack(truncate(w[16:9]));
    a.set       = unpack(truncate(w[32:17]));
    a.frame     = unpack(truncate(w[48:33]));
    return a;
endfunction

// ====================================================================
// CPortMsg wire format (matches C side CPortMsg)
// ====================================================================
typedef enum { C_DATA, C_TOKEN, C_END } CTag deriving (Bits, Eq);

// ====================================================================
// Convert ChannelMessage to BDPI wire args
// ====================================================================
function Tuple4#(Bit#(32), Int#(32), Bit#(64), Bit#(32)) encodeForC(ChannelMessage m);
    Bit#(32) tag = zeroExtend(pack(C_END));
    Int#(32) st_val = 0;
    Bit#(64) loc = 0;
    Bit#(32) dealloc = 0;

    case (m.body) matches
        tagged Tag_Data .triple: begin
            let d   = tpl_1(triple);
            let st  = tpl_2(triple);
            let end_tok = tpl_3(triple);
            st_val = unpack(zeroExtend(pack(st)));

            if (end_tok == 1) begin
                tag = zeroExtend(pack(C_END));
            end else begin
                case (d) matches
                    tagged Tag_Tile .*: tag = zeroExtend(pack(C_DATA));
                    tagged Tag_Ref .r: begin
                        tag = zeroExtend(pack(C_TOKEN));
                        loc = tpl_1(r);
                        dealloc = tpl_2(r) ? 1 : 0;
                    end
                    default: tag = zeroExtend(pack(C_END));
                endcase
            end
        end
        default: tag = zeroExtend(pack(C_END));
    endcase

    return tuple4(tag, st_val, loc, dealloc);
endfunction

function Tile extractTile(ChannelMessage m);
    case (m.body) matches
        tagged Tag_Data .triple: begin
            let d = tpl_1(triple);
            case (d) matches
                tagged Tag_Tile .t: return t;
                default: return 0;
            endcase
        end
        default: return 0;
    endcase
endfunction

// ====================================================================
// Decode C output to ChannelMessage
// ====================================================================
function ChannelMessage decodeDataOut(Bit#(CmsgBitsWidth) bits);
    Bit#(32) tag_bits    = bits[31:0];
    Bit#(64) loc_bits    = bits[95:32];
    Int#(32) st_raw      = unpack(bits[127:96]);
    Bit#(32) dealloc_bits = bits[159:128];
    Bit#(TILE_SIZE_PMU) tile_bits = bits[159 + valueOf(TILE_SIZE_PMU) : 160];

    Bit#(2) tag2 = truncate(tag_bits);
    CTag t = unpack(tag2);

    case (t)
        C_DATA: begin
            Tile tile = unpack(tile_bits);
            StopToken st = unpack(truncate(pack(st_raw)));
            return ChannelMessage{body: tagged Tag_Data tuple3(tagged Tag_Tile tile, st, 0)};
        end
        C_TOKEN: begin
            Bool dealloc = (dealloc_bits != 0);
            StopToken st = unpack(truncate(pack(st_raw)));
            return ChannelMessage{body: tagged Tag_Data tuple3(
                tagged Tag_Ref tuple2(loc_bits, dealloc), st, 0)};
        end
        C_END: begin
            return ChannelMessage{body: tagged Tag_Data tuple3(tagged Tag_Scalar 0, 0, 1)};
        end
    endcase
endfunction

function ChannelMessage decodeTokenOut(Bit#(192) bits);
    Bit#(32) tag_bits    = bits[31:0];
    Bit#(64) loc_bits    = bits[95:32];
    Int#(32) st_raw      = unpack(bits[127:96]);
    Bit#(32) dealloc_bits = bits[159:128];

    Bool dealloc = (dealloc_bits != 0);
    StopToken st = unpack(truncate(pack(st_raw)));
    return ChannelMessage{body: tagged Tag_Data tuple3(
        tagged Tag_Ref tuple2(loc_bits, dealloc), st, 0)};
endfunction

`include "DebugFlags.bsv"
`ifdef DEBUG_CPMUGRID
`define DEBUG_V2_DISPLAY(args) $display args
`else
`define DEBUG_V2_DISPLAY(args) if (False) $display args
`endif

// ====================================================================
// mkCPMUCellV2 -- single PMU cell with wire+ack BDPI interface
// ====================================================================
module mkCPMUCellV2#(Integer x, Integer y)(PMU_IFC);
    interface Operation_IFC operation;
        method Action put(Int#(32) i, ChannelMessage m);
            match {.tag, .st, .loc, .dealloc} = encodeForC(m);
            Tile t = extractTile(m);
            if (i == 0)
                c_pmu_attach_data(fromInteger(x), fromInteger(y), tag, st, loc, dealloc, pack(t));
            else
                c_pmu_attach_token(fromInteger(x), fromInteger(y), tag, st, loc, dealloc);
        endmethod

        method ActionValue#(ChannelMessage) get(Int#(32) i);
            if (i == 0) begin
                Bit#(192) bits <- c_pmu_get_tokenout(fromInteger(x), fromInteger(y));
                c_pmu_deq_tokenout(fromInteger(x), fromInteger(y));
                return decodeTokenOut(bits);
            end else begin
                Bit#(CmsgBitsWidth) bits <- c_pmu_get_dataout(fromInteger(x), fromInteger(y));
                c_pmu_ack_dataout(fromInteger(x), fromInteger(y));
                return decodeDataOut(bits);
            end
        endmethod
    endinterface

    method Action put_data(ChannelMessage m) if (c_pmu_can_put_data(fromInteger(x), fromInteger(y)));
        match {.tag, .st, .loc, .dealloc} = encodeForC(m);
        Tile t = extractTile(m);
        c_pmu_attach_data(fromInteger(x), fromInteger(y), tag, st, loc, dealloc, pack(t));
    endmethod

    method ActionValue#(ChannelMessage) get_token() if (c_pmu_has_tokenout(fromInteger(x), fromInteger(y)));
        Bit#(192) bits <- c_pmu_get_tokenout(fromInteger(x), fromInteger(y));
        c_pmu_deq_tokenout(fromInteger(x), fromInteger(y));
        return decodeTokenOut(bits);
    endmethod

    method Action put_token(ChannelMessage m) if (c_pmu_can_put_token(fromInteger(x), fromInteger(y)));
        match {.tag, .st, .loc, .dealloc} = encodeForC(m);
        c_pmu_attach_token(fromInteger(x), fromInteger(y), tag, st, loc, dealloc);
    endmethod

    method ActionValue#(ChannelMessage) get_data() if (c_pmu_has_dataout(fromInteger(x), fromInteger(y)));
        Bit#(CmsgBitsWidth) bits <- c_pmu_get_dataout(fromInteger(x), fromInteger(y));
        c_pmu_ack_dataout(fromInteger(x), fromInteger(y));
        return decodeDataOut(bits);
    endmethod

    method Int#(32) get_cycle_count(); return 0; endmethod
endmodule

// ====================================================================
// mkCPMUGridV2 -- grid of PMU cells
// ====================================================================
module mkCPMUGridV2(Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, PMU_IFC)));
    Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, PMU_IFC)) pmus = newVector;

    Reg#(Bool) rg_inited <- mkReg(False);
    Reg#(int)  rg_dummy  <- mkReg(0);

    (* no_implicit_conditions *)
    rule init_grid (!rg_inited);
        let res <- c_pmu_grid_create(fromInteger(valueOf(NUM_PMUS_X)),
                                      fromInteger(valueOf(NUM_PMUS_Y)));
        rg_dummy  <= res;
        rg_inited <= True;
    endrule

    for (Integer y = 0; y < valueOf(NUM_PMUS_Y); y = y + 1) begin
        pmus[y] = newVector;
        for (Integer x = 0; x < valueOf(NUM_PMUS_X); x = x + 1)
            pmus[y][x] <- mkCPMUCellV2(x, y);
    end

    (* fire_when_enabled, no_implicit_conditions *)
    rule tick_grid (rg_inited);
        c_pmu_tick_compute();
        c_pmu_tick_commit();
        c_pmu_tick();
    endrule

    return pmus;
endmodule

endpackage
