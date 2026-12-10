package FreezeAddressMemory;
import GetPut::*;
import FIFOF::*;
import AddressStream::*;
import FreezeAXI::*;
import Types::*;
import Parameters::*;

interface FreezeAddressMemory;
    interface FreezeAXIMaster axi;
    method Bool pending;
    method Bool error;
endinterface

// One request outstanding. Byte addresses are preserved; narrow beats occupy
// their addressed byte lanes within an aligned 512-byte bus beat. AW and W
// dequeue independently; completion waits for B. Cross-beat requests fault.
module mkFreezeAddressMemory#(Get#(AddressRequest) requests, Put#(Tile) responses)(FreezeAddressMemory);
    FIFOF#(FreezeAXIAddr) awq <- mkFIFOF;
    FIFOF#(FreezeAXIAddr) arq <- mkFIFOF;
    FIFOF#(FreezeAXIWrite) wq <- mkFIFOF;
    Reg#(Bool) busy <- mkReg(False);
    Reg#(Bool) writing <- mkReg(False);
    Reg#(Bool) failed <- mkReg(False);
    Reg#(UInt#(12)) readShift <- mkReg(0);
    Reg#(Tile) readMask <- mkReg(0);
    rule issue (!busy && !failed);
        let req <- requests.get;
        UInt#(9) byteOffset = truncate(req.address);
        UInt#(10) offset = zeroExtend(byteOffset);
        UInt#(32) bytes = req.bits >> 3;
        UInt#(12) shift = zeroExtend(offset) << 3;
        if (req.bits == 0 || req.bits > 4096 || (req.bits & 7) != 0 || zeroExtend(offset)+bytes > 512) failed <= True;
        else begin
            let a = FreezeAXIAddr {addr: pack(req.address) & ~64'd511, len: 0, size: 9, burst: 1};
            if (req.write) begin
                awq.enq(a);
                Bit#(512) mask = '1;
                if (req.bits < 4096) mask = (1 << (req.bits >> 3))-1;
                wq.enq(FreezeAXIWrite {data: req.data << shift, strb: mask << offset, last: True});
            end else begin
                arq.enq(a);
                readShift <= shift;
                readMask <= req.bits == 4096 ? '1 : (1 << req.bits)-1;
            end
            busy <= True; writing <= req.write;
        end
    endrule
    interface FreezeAXIMaster axi;
        interface aw = toGet(awq);
        interface w = toGet(wq);
        interface ar = toGet(arq);
        interface Put b;
            method Action put(FreezeAXIResponse r) if (busy && writing && !awq.notEmpty && !wq.notEmpty);
                if (r.resp != 0) failed <= True;
                busy <= False;
            endmethod
        endinterface
        interface Put r;
            method Action put(FreezeAXIRead r) if (busy && !writing && !arq.notEmpty);
                if (r.resp != 0 || !r.last) failed <= True;
                else responses.put((r.data >> readShift) & readMask);
                busy <= False;
            endmethod
        endinterface
    endinterface
    method Bool pending = busy;
    method Bool error = failed;
endmodule
endpackage
