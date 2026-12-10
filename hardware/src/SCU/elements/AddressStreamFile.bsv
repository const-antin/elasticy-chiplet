package AddressStreamFile;
import AddressStream::*;
import Configs::*;
import Parameters::*;
import Types::*;
import GetPut::*;
import FIFOF::*;
import PathForId::*;
import Vector::*;

`ifndef SYNTHESIS
`ifdef DAM_RUNTIME_KNOBS
import "BDPI" function ActionValue#(Bit#(32)) dam_file_open(Bit#(32) id, Bit#(2) mode);
`endif

// The detached runtime localizes file IDs per Bluesim instance.
`ifdef DAM_RUNTIME_KNOBS
`ifndef OPERATOR_DFSIM
`define USE_DAM_FILE_OPEN
`endif
`endif
function ActionValue#(File) openAddressImage(Int#(32) id, Bool write);
    actionvalue
`ifdef USE_DAM_FILE_OPEN
        let bits <- dam_file_open(pack(id), write ? 1 : 0);
        File f = unpack(bits);
        if (f == InvalidFile && write) begin
            let created <- dam_file_open(pack(id), 2);
            f = unpack(created);
        end
`else
        Int#(32) limit = fromInteger(PathForId::numPathIds);
        if (id < 0 || id >= limit)
            $fatal(1, "AddressStreamFile: file_path_id %0d exceeds the %0d-entry path table", id, limit);
        String path = PathForId::pathForId(unpack(truncate(pack(id))));
        File f <- $fopen(path, write ? "r+" : "r");
        if (f == InvalidFile && write) f <- $fopen(path, "w+");
`endif
        if (f == InvalidFile) $fatal(1, "AddressStreamFile: cannot open file id %0d", id);
        return f;
    endactionvalue
endfunction
`ifdef USE_DAM_FILE_OPEN
`undef USE_DAM_FILE_OPEN
`endif
`endif

// Compatibility for hand-authored linear configs. New compiler output embeds
// the table in AddressStreamCfg, so synthesis never depends on a file loader.
function ActionValue#(Maybe#(AddressStreamCfg)) resolveAddressStreamConfig(ReconfigurableIOUnitConfig oldCfg);
    actionvalue
        Maybe#(AddressStreamCfg) result = normalizeAddressStreamCfg(oldCfg);
        Bool literal = case (oldCfg) matches
`ifndef RTL_FREEZE
            tagged Tag_AR_Const .*: True;
`endif
            default: False;
        endcase;
        if (!isValid(result) && !literal)
            $fatal(1, "Invalid or unrepresentable legacy address configuration");
        `ifndef SYNTHESIS
        if (oldCfg matches tagged Tag_AR_Linear .x &&& x.ragged_file_path_id >= 0 &&& result matches tagged Valid .initialCfg) begin
            AddressStreamCfg c = initialCfg;
            let f <- openAddressImage(x.ragged_file_path_id, False);
            // Keep each entry's EOF predicate independent. Accumulating an
            // eof flag across this unrolled loop makes full IO elaboration
            // spend minutes comparing nested predicates. Repeated fgetc at
            // EOF returns -1 and leaves the remaining default extents intact.
            for (Integer i=0; i<64; i=i+1) begin
                Bit#(32) value = 0;
                Int#(32) ch <- $fgetc(f);
                if (ch != -1) begin
                    for (Integer k=0; k<8; k=k+1) begin
                        if (k != 0) ch <- $fgetc(f);
                        if (!((ch>=48 && ch<=57)||(ch>=65 && ch<=70)||(ch>=97 && ch<=102)))
                            $fatal(1, "Malformed ragged extent hex");
                        Bit#(4) digit = truncate(pack(ch<=57 ? ch-48 : (ch<=70 ? ch-55 : ch-87)));
                        value = (value << 4) | zeroExtend(digit);
                    end
                    Int#(32) newline <- $fgetc(f);
                    if (newline == 13) newline <- $fgetc(f);
                    if (newline != 10 && newline != -1) $fatal(1, "Malformed ragged extent line");
`ifndef RTL_FREEZE
                    c.ragged_extents[i] = unpack(value);
`endif
                end
            end
            $fclose(f);
            result = tagged Valid c;
        end
        `endif
        return result;
    endactionvalue
endfunction

// Simulation-only fixed-width hex words, LF terminated. Byte addresses refer
// to payload bytes, not ASCII positions. File navigation is sequential because
// Bluesim does not implement $fseek. RDA users connect the engine directly.
// A mocked read's payload: zero, or its byte address in every 64-bit lane so
// tests can check that each tile arrives exactly once and in order.
function Tile mockReadTile(Bool addressed, UInt#(64) address);
    Vector#(TAdd#(TDiv#(SizeOf#(Tile), 64), 1), UInt#(64)) lanes = replicate(address);
    return addressed ? unpack(truncate(pack(lanes))) : unpack(0);
endfunction

interface AddressStreamFile;
    method Action configure(Maybe#(AddressStreamCfg) cfg);
    method Bool idle();
    method Bool request_ready();
endinterface
module mkAddressStreamFileWithMode#(Get#(AddressRequest) requests, Put#(Tile) responses,
    Bool perRequest, Int#(32) requestFileId, Bool requestScalarMetadata,
    Bool requestCarriesIdentity)(AddressStreamFile);
    Reg#(Int#(32)) fileId <- mkReg(-1);
    Reg#(Bool) enabled <- mkReg(False);
    FIFOF#(Tile) pending <- mkAddressStreamQueue;
    Reg#(Bool) busy <- mkReg(False);
    Reg#(Bool) mockWrites <- mkReg(False);
    Reg#(Bool) mockReads <- mkReg(False);
    Reg#(Bool) mockAddressReads <- mkReg(False);
    Reg#(Bool) scalarMetadata <- mkReg(False);
    Reg#(AddressRequest) request <- mkRegU;
    Reg#(UInt#(64)) cursor <- mkReg(0);
    Reg#(UInt#(64)) target <- mkReg(0);
    Reg#(UInt#(32)) digitIndex <- mkReg(0);
    Reg#(Tile) accumulator <- mkReg(0);
    PulseWire reconfiguring <- mkPulseWire;
    `ifndef SYNTHESIS
    Reg#(File) handle <- mkRegU;
    `endif
    rule reply (pending.notEmpty && !reconfiguring);
        responses.put(pending.first); pending.deq;
    endrule
    rule start (enabled && !busy && pending.notFull && !reconfiguring);
        let req <- requests.get;
        request <= req;
        Int#(32) currentFileId=perRequest ? requestFileId : fileId;
        Bool currentScalarMetadata=perRequest ? requestScalarMetadata : scalarMetadata;
        `ifdef RAMULATOR_IO
        if (requestCarriesIdentity) begin
            currentFileId = req.file_id;
            currentScalarMetadata = req.scalar_metadata;
        end
        `endif
        `ifndef SYNTHESIS
        // Shape/control validation may discard tensor writes while preserving
        // engine requests and AW events. Real metadata reads are unaffected.
        // Tensor reads may likewise be mocked to zero: timing/control studies
        // do not depend on payload values, and a strided walk would otherwise
        // need a full address-indexed image rather than the dense per-tile
        // sidecar. Metadata streams (scalar_metadata) always read real files --
        // their values pick experts, offsets and sequence lengths.
        Bool mocked = (req.write && mockWrites)
                      || (!req.write && mockReads && !currentScalarMetadata);
        if (currentFileId >= 0 && !mocked) begin
            UInt#(64) bytes = zeroExtend((req.bits + 7) / 8);
            if (bytes == 0 || req.address % bytes != 0)
                $fatal(1, "AddressStreamFile: beat address must be aligned");
            let f <- openAddressImage(currentFileId, req.write);
            handle <= f;
            target <= (req.address / bytes) * (zeroExtend((req.bits + 3) / 4) + 1);
            cursor <= 0; busy <= True; digitIndex <= 0; accumulator <= 0;
        end else if (!req.write) pending.enq(mockReadTile(mockAddressReads, req.address));
        `else
        $fatal(1, "Connect mkReconfigurableIOUnitRDA to memory for synthesis");
        `endif
    endrule
    `ifndef SYNTHESIS
    rule seek (busy && cursor < target && !reconfiguring);
        Int#(32) ch <- $fgetc(handle);
        if (ch == -1) begin
            if (!request.write) $fatal(1, "AddressStreamFile: read past EOF");
            // Extend an output image with explicit zero words.
            if (cursor % (zeroExtend(((request.bits+3)/4))+1) == zeroExtend(((request.bits+3)/4)))
                $fwrite(handle, "\n");
            else $fwrite(handle, "0");
        end
        cursor <= cursor + 1;
    endrule
    rule transfer (busy && cursor == target && digitIndex < (request.bits+3)/4 && !reconfiguring);
        if (request.write) begin
            UInt#(32) shift = (((request.bits+3)/4)-1-digitIndex)*4;
            Bit#(4) digit = truncate(request.data >> shift);
            $fwrite(handle, "%h", digit);
        end else begin
            Int#(32) ch <- $fgetc(handle);
            if (!((ch >= 48 && ch <= 57) || (ch >= 65 && ch <= 70) || (ch >= 97 && ch <= 102)))
                $fatal(1, "AddressStreamFile: short or malformed hex word");
            Bit#(4) digit = truncate(pack(ch <= 57 ? ch-48 : (ch <= 70 ? ch-55 : ch-87)));
            accumulator <= (accumulator << 4) | zeroExtend(digit);
        end
        digitIndex <= digitIndex + 1;
    endrule
    rule close_word (busy && cursor == target && digitIndex == (request.bits+3)/4 && !reconfiguring);
        if (request.write) $fwrite(handle, "\n");
        $fclose(handle);
        busy <= False;
        if (!request.write) pending.enq(accumulator);
    endrule
    `endif
    method Action configure(Maybe#(AddressStreamCfg) c) if (!busy && !pending.notEmpty);
        reconfiguring.send; enabled <= requestCarriesIdentity || isValid(c);
        fileId <= isValid(c) ? fromMaybe(?, c).file_path_id : -1;
        scalarMetadata <= isValid(c) && fromMaybe(?, c).scalar_metadata;
        `ifndef SYNTHESIS
        Bool mock <- $test$plusargs("mock-tensor-writes");
        mockWrites <= mock;
        Bool mockRd <- $test$plusargs("mock-tensor-reads");
        mockReads <= mockRd;
        Bool mockAddressed <- $test$plusargs("mock-tensor-reads-address");
        mockAddressReads <= mockAddressed;
        `endif
    endmethod
    method Bool request_ready = enabled && !busy && pending.notFull && !reconfiguring;
    method Bool idle = !busy && !pending.notEmpty;
endmodule
// Local prefetch uses the issuing descriptor's identity without changing the
// request wire format. Composed memory instead receives identity on each beat.
module mkAddressStreamFileWithIdentity#(Get#(AddressRequest) requests, Put#(Tile) responses,
    Bool perRequest, Int#(32) requestFileId, Bool requestScalarMetadata)(AddressStreamFile);
    let adapter <- mkAddressStreamFileWithMode(requests, responses,
        perRequest, requestFileId, requestScalarMetadata, False);
    return adapter;
endmodule
module mkAddressStreamFileImpl#(Bool perRequestConfig,
    Get#(AddressRequest) requests, Put#(Tile) responses)(AddressStreamFile);
    let adapter <- mkAddressStreamFileWithMode(requests, responses,
        False, -1, False, perRequestConfig);
    return adapter;
endmodule
// The old config-bound API remains byte-for-byte equivalent in behavior.
module mkAddressStreamFile#(Get#(AddressRequest) requests, Put#(Tile) responses)(AddressStreamFile);
    let adapter <- mkAddressStreamFileWithIdentity(requests,responses,False,-1,False);
    return adapter;
endmodule
endpackage
