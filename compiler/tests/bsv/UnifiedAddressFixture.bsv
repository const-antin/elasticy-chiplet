package UnifiedAddressFixture;
import Configs::*;
import Parameters::*;
import Vector::*;
import List::*;
import AddressStream::*;
import Types::*;
import GetPut::*;
import CommitIfc::*;
import FIFOF::*;
import StmtFSM::*;
function Vector#(n, t) vecFromListPad(List#(t) xs, t pad)
  provisos (Bits#(t, _));

  function Vector#(n, t) fill(Integer i, List#(t) lst, Vector#(n, t) acc);
    Vector#(n, t) out;
    if (i >= valueOf(n)) begin
      out = acc;
    end else begin
      case (lst) matches
        tagged Nil: begin
          out = acc;
        end
        default: begin
          let h    = List::head(lst);
          let rest = List::tail(lst);
          Vector#(n, t) tmp = acc;
          tmp[i] = h;
          out = fill(i + 1, rest, tmp);
        end
      endcase
    end
    return out;
  endfunction

  return fill(0, xs, replicate(pad));
endfunction

function Maybe#(ReconfigurableIOUnitConfig) fixture0();
return tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 3}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(2, Cons(1, Cons(3, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons((3 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((3 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: True, file_path_id: 10, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid });
endfunction
function Maybe#(ReconfigurableIOUnitConfig) fixture1();
return tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 3}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(2, Cons(1, Cons(3, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons((3 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((3 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: True, file_path_id: 10, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(True, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: vecFromListPad(Cons(0, Cons(3, Cons(4294967295, Cons(4, Cons(5, Cons(6, Cons(7, Cons(8, Cons(9, Cons(10, Cons(11, Cons(12, Cons(13, Cons(14, Cons(15, Cons(16, Cons(17, Cons(18, Cons(19, Cons(20, Cons(21, Cons(22, Cons(23, Cons(24, Cons(25, Cons(26, Cons(27, Cons(28, Cons(29, Cons(30, Cons(31, Cons(32, Cons(33, Cons(34, Cons(35, Cons(36, Cons(37, Cons(38, Cons(39, Cons(40, Cons(41, Cons(42, Cons(43, Cons(44, Cons(45, Cons(46, Cons(47, Cons(48, Cons(49, Cons(50, Cons(51, Cons(52, Cons(53, Cons(54, Cons(55, Cons(56, Cons(57, Cons(58, Cons(59, Cons(60, Cons(61, Cons(62, Cons(63, Cons(64, Nil)))))))))))))))))))))))))))))))))))))))))))))))))))))))))))))))), 0), write_advance_rank: tagged Invalid });
endfunction
function Maybe#(ReconfigurableIOUnitConfig) fixture2();
return tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 3}, start: tagged Pulse {input_idx: 0, trigger_rank: 2}, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(2, Cons(3, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons((6 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((3 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (2 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 11, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid });
endfunction
function Maybe#(ReconfigurableIOUnitConfig) fixture3();
return tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 3}, start: tagged Address {input_idx: 0, scale: (6 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8))}, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(3, Cons(2, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((3 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 4096, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: True, file_path_id: 12, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid });
endfunction
function Maybe#(ReconfigurableIOUnitConfig) fixture4();
return tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Write {input_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(2, Cons(1, Cons(3, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons((3 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((3 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (0 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 13, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid });
endfunction
function Maybe#(ReconfigurableIOUnitConfig) fixture5();
return tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Write {input_idx: 0}, start: tagged Address {input_idx: 1, scale: (6 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8))}, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(2, Cons(3, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((2 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 1099511627776, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: True, file_path_id: 14, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid });
endfunction
function Maybe#(ReconfigurableIOUnitConfig) fixture6();
return tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 3}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(2, Cons(1, Cons(2, Cons(3, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons((1 * 16), Cons((1 * 16), Cons(0, Cons(0, Nil)))))))), 0), base: 0, bits_per_beat: 128, transposed: False, file_path_id: 15, scalar_metadata: True, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid });
endfunction
function Maybe#(ReconfigurableIOUnitConfig) fixture7();
return tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 3}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(3, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons((3 * 4), Cons((1 * 4), Nil)))))))), 0), base: 0, bits_per_beat: 32, transposed: False, file_path_id: 16, scalar_metadata: True, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid });
endfunction
function Maybe#(ReconfigurableIOUnitConfig) fixture8();
return tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 3}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Nil)))))))), 0), base: 0, bits_per_beat: 32, transposed: False, file_path_id: 17, scalar_metadata: True, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid });
endfunction
function Maybe#(ReconfigurableIOUnitConfig) fixture9();
return tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 3}, start: tagged KV {idx_in_idx: 0, seq_len_in_idx: 1, row_stride: (32 * (6 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8))), position_stride: (6 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), last_only: False, trigger_rank: 2}, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(2, Cons(3, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons((6 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((3 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (0 + 0), bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 18, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid });
endfunction
function Maybe#(ReconfigurableIOUnitConfig) fixture10();
return tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Write {input_idx: 2}, start: tagged KV {idx_in_idx: 0, seq_len_in_idx: 1, row_stride: (65536 * (6 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8))), position_stride: (6 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), last_only: True, trigger_rank: 0}, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(4, Cons(2, Cons(3, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(2048, Cons((3 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 16384, bits_per_beat: fromInteger(256 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 19, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid });
endfunction
function Maybe#(ReconfigurableIOUnitConfig) fixture11();
return tagged Valid (tagged Tag_AR_Const AR_ConstCfg{ output_idx: 3, value: fromInteger(7), count: 2 });
endfunction
function Maybe#(ReconfigurableIOUnitConfig) realProgram0();
return tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Read {output_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(4, Cons(1, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons((0 * fromInteger((16 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((16 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((4 * fromInteger((16 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((16 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: 0, bits_per_beat: fromInteger(16 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 0, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid });
endfunction
function Maybe#(ReconfigurableIOUnitConfig) realProgram1();
return tagged Valid (tagged Tag_AR_Const AR_ConstCfg{ output_idx: 0, value: fromInteger(4), count: 1 });
endfunction
function Maybe#(ReconfigurableIOUnitConfig) realProgram2();
return tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Write {input_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(4, Cons(1, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons((1 * fromInteger((16 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((16 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((16 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (0 * fromInteger((16 * valueOf(SizeOf#(Scalar)) + 7) / 8)), bits_per_beat: fromInteger(16 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 3, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid });
endfunction
function Maybe#(ReconfigurableIOUnitConfig) realProgram3();
return tagged Valid (tagged Tag_AddressStream AddressStreamCfg{ direction: tagged Write {input_idx: 0}, start: tagged Self, shape: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(4, Cons(1, Cons(1, Nil)))))))), 0), stride: vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons((1 * fromInteger((16 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((16 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Cons((1 * fromInteger((16 * valueOf(SizeOf#(Scalar)) + 7) / 8)), Nil)))))))), 0), base: (0 * fromInteger((16 * valueOf(SizeOf#(Scalar)) + 7) / 8)), bits_per_beat: fromInteger(16 * valueOf(SizeOf#(Scalar))), transposed: False, file_path_id: 4, scalar_metadata: False, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Cons(False, Nil)))))))), False), ragged_extents: genWith(addressStreamDefaultExtent), write_advance_rank: tagged Invalid });
endfunction

function AddressStreamCfg stream(Maybe#(ReconfigurableIOUnitConfig) c);
    return case (fromMaybe(?, c)) matches
        tagged Tag_AddressStream .s: s;
        default: ?;
    endcase;
endfunction

function ChannelMessageBits fixtureData(UInt#(64) value, StopToken st, TileSt lt);
    return pack(ChannelMessage {id: GlobalPortID {sid: StreamID {id: 7, compute_type: ComputeType_IO}, pid: 0},
        body: tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(value)), st, lt)});
endfunction

(* synthesize *)
module mkUnifiedAddressFixture(Empty);
    // Keep this constant local: this Bluesim version emits an invalid dotted
    // C++ identifier for a package-level zero-argument wide-value helper.
    function ChannelMessageBits fixtureEOF();
        return pack(ChannelMessage {id: GlobalPortID {sid: StreamID {id: 7, compute_type: ComputeType_IO}, pid: 0}, body: tagged Tag_EndToken});
    endfunction
    AddressStream selectorCore <- mkAddressStream;
    AddressStream writerCore <- mkAddressStream;
    FIFOF#(ChannelMessageBits) idxInput <- mkFIFOF;
    FIFOF#(ChannelMessageBits) lenInput <- mkFIFOF;
    FIFOF#(ChannelMessageBits) dataInput <- mkFIFOF;
    FIFOF#(ChannelMessageBits) readControl <- mkFIFOF;
    Reg#(UInt#(32)) randomBeat <- mkReg(0);
    Reg#(Bool) checked <- mkReg(False);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(32)) readBeat <- mkReg(0);
    Reg#(UInt#(32)) writeBeat <- mkReg(0);
    Reg#(UInt#(32)) idxAccepted <- mkReg(0);
    Reg#(UInt#(32)) lenAccepted <- mkReg(0);
    Reg#(UInt#(32)) dataAccepted <- mkReg(0);
    rule watchdog;
        cycles <= cycles+1;
        if(cycles == 2000) $fatal(1, "generated core fixture timeout");
    endrule
    rule driveIdx; writerCore.recv_control0.datain(idxInput.first); endrule
    rule driveReadControl; selectorCore.recv_control0.datain(readControl.first); endrule
    rule popReadControl(selectorCore.recv_control0.accept); readControl.deq; endrule
    rule driveLen; writerCore.recv_control1.datain(lenInput.first); endrule
    rule driveData; writerCore.recv_data.datain(dataInput.first); endrule
    rule popIdx(writerCore.recv_control0.accept); idxInput.deq; idxAccepted <= idxAccepted+1; endrule
    rule popLen(writerCore.recv_control1.accept); lenInput.deq; lenAccepted <= lenAccepted+1; endrule
    rule popData(writerCore.recv_data.accept); dataInput.deq; dataAccepted <= dataAccepted+1; endrule
    rule check(!checked);
        UInt#(64) bytes = fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8);
        let linear = stream(fixture0());
        if (linear.base != bytes || linear.stride[5] != 3*bytes || linear.shape[5] != 2)
            $fatal(1, "linear byte/shape lowering");
        let ragged = stream(fixture1());
        if (!ragged.ragged[5] || ragged.ragged_extents[0] != 0 || ragged.ragged_extents[2] != maxBound)
            $fatal(1, "unsigned embedded ragged table");
        let randomWrite = stream(fixture5());
        if (randomWrite.base != 1099511627776) $fatal(1, "byte base narrowed");
        let selector = stream(fixture6());
        if (selector.shape[6] != 2 || selector.shape[7] != 3 || selector.bits_per_beat != 128)
            $fatal(1, "selector physical shape");
        // Two file words, six physical beats apiece: 0,0,0,0,0,0,
        // 16,16,16,16,16,16. This must never address a third file word.
        Vector#(8, UInt#(32)) pos = replicate(0);
        for (Integer i=0; i<12; i=i+1) begin
            UInt#(64) address = selector.base;
            for (Integer d=0; d<8; d=d+1) address = address + zeroExtend(pos[d])*selector.stride[d];
            if (address != fromInteger((i/6)*16)) $fatal(1, "selector repeat address at beat %0d: %0d", i, address);
            Bool carry = True;
            for (Integer d=7; d>=0; d=d-1) if (selector.shape[d] != 0 && carry) begin
                if (pos[d]+1 == selector.shape[d]) pos[d] = 0;
                else begin pos[d] = pos[d]+1; carry = False; end
            end
        end
        let metadata = stream(fixture7());
        if (metadata.shape[5] != 0 || metadata.shape[6] != 1 || metadata.shape[7] != 3 || metadata.bits_per_beat != 32)
            $fatal(1, "metadata scalar shape/width");
        let kvRead = stream(fixture9());
        if (kvRead.start matches tagged KV .k) begin
            if (k.row_stride != 32*6*bytes || k.position_stride != 6*bytes)
                $fatal(1, "KV read logical tile units");
        end else $fatal(1, "KV read start");
        let kvWrite = stream(fixture10());
        if (kvWrite.shape[5]*kvWrite.shape[6]*kvWrite.shape[7] != 24)
            $fatal(1, "KV write physical beat count");
        if (kvWrite.start matches tagged KV .k) begin
            if (k.row_stride != 65536*6*bytes || k.position_stride != 6*bytes || !k.last_only)
                $fatal(1, "KV write logical tile units");
            // Request idx=2, len=4: six consecutive physical beats in each
            // of four heads, separated by the compiler's 2048-byte head stride.
            UInt#(64) runBase = kvWrite.base + 2*k.row_stride + 3*k.position_stride;
            pos = replicate(0);
            for (Integer i=0; i<24; i=i+1) begin
                UInt#(64) address = runBase;
                for (Integer d=0; d<8; d=d+1) address = address + zeroExtend(pos[d])*kvWrite.stride[d];
                UInt#(64) expectedAddress = 16384 + 786450*bytes + fromInteger(i/6)*2048 + fromInteger(i%6)*bytes;
                if (address != expectedAddress) $fatal(1, "KV write address at beat %0d: %0d expected %0d", i, address, expectedAddress);
                Bool carry = True;
                for (Integer d=7; d>=0; d=d-1) if (kvWrite.shape[d] != 0 && carry) begin
                    if (pos[d]+1 == kvWrite.shape[d]) pos[d] = 0;
                    else begin pos[d] = pos[d]+1; carry = False; end
                end
            end
        end else $fatal(1, "KV write start");
        checked <= True;
    endrule
    mkAutoFSM(seq
        await(checked);
        selectorCore.set_config(tagged Valid stream(fixture6()), StreamID {id: 7, compute_type: ComputeType_IO});
        writerCore.set_config(tagged Valid stream(fixture10()), StreamID {id: 8, compute_type: ComputeType_IO});
        while(readBeat < 12) seq
            action
                let req <- selectorCore.request.get;
                UInt#(64) expectedAddress = readBeat < 6 ? 0 : 16;
                if(req.address != expectedAddress || req.write || req.bits != 128)
                    $fatal(1, "selector core request %0d: ", readBeat, fshow(req));
            endaction
            delay(2);
            selectorCore.response.put(zeroExtend(pack(readBeat + 100)));
            await(isValid(selectorCore.send_data.dataout));
            action
                ChannelMessage m = unpack(fromMaybe(?, selectorCore.send_data.dataout));
                StopToken expectedSt = readBeat == 11 ? 4 : (readBeat == 5 ? 3 : (readBeat % 3 == 2 ? 1 : 0));
                TileSt expectedLt = 0;
                case(m.body) matches
                    tagged Tag_Data {.d, .st, .lt}: begin
                        if(d != tagged Tag_Tile zeroExtend(pack(readBeat+100)) || st != expectedSt || lt != expectedLt)
                            $fatal(1, "selector core payload/st/t_st at %0d: ", readBeat, fshow(m));
                    end
                    default: $fatal(1, "selector core premature EOF");
                endcase
                if(selectorCore.done) $fatal(1, "selector completed before EOF ack");
                selectorCore.send_data.ack;
                readBeat <= readBeat+1;
            endaction
        endseq
        await(isValid(selectorCore.send_data.dataout));
        action
            ChannelMessage m = unpack(fromMaybe(?, selectorCore.send_data.dataout));
            if(m.body != tagged Tag_EndToken || selectorCore.done) $fatal(1, "selector core missing EOF/ack wait");
            selectorCore.send_data.ack;
        endaction
        await(selectorCore.done);
        idxInput.enq(fixtureData(2, 1, 1));
        delay(3);
        lenInput.enq(fixtureData(4, 1, 1));
        // Controls and data terminate independently. The first control EOF is
        // already offered while all 24 payload beats are still outstanding.
        idxInput.enq(fixtureEOF());
        while(writeBeat < 24) seq
            dataInput.enq(fixtureData(zeroExtend(writeBeat)+1000, writeBeat % 6 == 5 ? 2 : 0, 1));
            action
                let req <- writerCore.request.get;
                UInt#(64) bytes = fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8);
                UInt#(64) expectedAddress = 16384 + 786450*bytes + zeroExtend(writeBeat/6)*2048 + zeroExtend(writeBeat%6)*bytes;
                if(!req.write || req.address != expectedAddress || req.bits != fromInteger(256*valueOf(SizeOf#(Scalar))) || req.data != zeroExtend(pack(writeBeat+1000)))
                    $fatal(1, "KV writer core beat %0d expected address %0d: ", writeBeat, expectedAddress, fshow(req));
                writeBeat <= writeBeat+1;
            endaction
        endseq
        dataInput.enq(fixtureEOF());
        delay(4);
        action if(writerCore.done) $fatal(1, "writer completed before independent len EOF"); endaction
        lenInput.enq(fixtureEOF());
        await(writerCore.done);
        action
            if(!selectorCore.done || readBeat != 12 || writeBeat != 24 || idxAccepted != 2 || lenAccepted != 2 || dataAccepted != 25)
                $fatal(1, "generated core request/input/EOF counts");
        endaction
        // Original logical tile is 2x3. Transposed read emits a 3x2 walk;
        // transposed write consumes 2x3 and stores in a 3x2 layout.
        selectorCore.set_config(tagged Valid stream(fixture3()), StreamID {id: 7, compute_type: ComputeType_IO});
        readControl.enq(fixtureData(2, 2, 0));
        while(randomBeat < 6) seq
            action
                let req <- selectorCore.request.get;
                Vector#(6, UInt#(64)) offsets = replicate(0);
                offsets[0]=0; offsets[1]=3; offsets[2]=1; offsets[3]=4; offsets[4]=2; offsets[5]=5;
                UInt#(64) bytes = fromInteger((256*valueOf(SizeOf#(Scalar))+7)/8);
                if(req.write || req.address != 4096+(12+offsets[randomBeat])*bytes)
                    $fatal(1, "random transpose read address beat %0d: ", randomBeat, fshow(req));
            endaction
            selectorCore.response.put(1 << valueOf(SizeOf#(Scalar)));
            await(isValid(selectorCore.send_data.dataout));
            action
                ChannelMessage m = unpack(fromMaybe(?, selectorCore.send_data.dataout));
                StopToken expectedSt = randomBeat == 5 ? 2 : (randomBeat % 2 == 1 ? 1 : 0);
                case(m.body) matches
                    tagged Tag_Data {.d, .st, .lt}: begin
                        if(d != tagged Tag_Tile (1 << (16*valueOf(SizeOf#(Scalar)))) || st != expectedSt || lt != 0)
                            $fatal(1, "random read transpose payload/tokens: ", fshow(m));
                    end
                    default: $fatal(1, "random read premature EOF");
                endcase
                selectorCore.send_data.ack;
                randomBeat <= randomBeat+1;
            endaction
        endseq
        readControl.enq(fixtureEOF());
        await(isValid(selectorCore.send_data.dataout));
        action
            ChannelMessage m = unpack(fromMaybe(?, selectorCore.send_data.dataout));
            if(m.body != tagged Tag_EndToken) $fatal(1, "random read missing EOF");
            selectorCore.send_data.ack;
        endaction
        await(selectorCore.done);
        writerCore.set_config(tagged Valid stream(fixture5()), StreamID {id: 8, compute_type: ComputeType_IO});
        randomBeat <= 0;
        idxInput.enq(fixtureData(2, 2, 0));
        while(randomBeat < 6) seq
            dataInput.enq(fixtureData(1 << valueOf(SizeOf#(Scalar)), randomBeat == 5 ? 2 : (randomBeat % 3 == 2 ? 1 : 0), 0));
            action
                let req <- writerCore.request.get;
                Vector#(6, UInt#(64)) offsets = replicate(0);
                offsets[0]=0; offsets[1]=2; offsets[2]=4; offsets[3]=1; offsets[4]=3; offsets[5]=5;
                UInt#(64) bytes = fromInteger((256*valueOf(SizeOf#(Scalar))+7)/8);
                if(!req.write || req.address != 1099511627776+(12+offsets[randomBeat])*bytes || req.data != (1 << (16*valueOf(SizeOf#(Scalar)))))
                    $fatal(1, "random transpose write beat %0d: ", randomBeat, fshow(req));
                randomBeat <= randomBeat+1;
            endaction
        endseq
        idxInput.enq(fixtureEOF());
        dataInput.enq(fixtureEOF());
        await(writerCore.done);
        action
            if(!selectorCore.done || randomBeat != 6 || idxAccepted != 4 || lenAccepted != 2 || dataAccepted != 32)
                $fatal(1, "random core completion/counts");
            $display("PASS unified generated address configs: actual cores, selector 12 beats, KVWrite 24 beats, nonsquare random transpose read/write 6 beats each");
        endaction
    endseq);
endmodule
endpackage
