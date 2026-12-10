package FreezeAXI;
import BRAM::*;
import ClientServer::*;
import GetPut::*;
import FIFOF::*;

// AXI-style single-beat transactions. Size is extended to four bits: a tile
// beat is 512 bytes (size=9), beyond AXI4's three-bit size encoding. No IDs,
// bursts, or reordering; each master has at most one outstanding transaction.
typedef struct { Bit#(64) addr; Bit#(8) len; Bit#(4) size; Bit#(2) burst; }
    FreezeAXIAddr deriving (Bits, Eq, FShow);
typedef struct { Bit#(4096) data; Bit#(512) strb; Bool last; }
    FreezeAXIWrite deriving (Bits, Eq, FShow);
typedef struct { Bit#(4096) data; Bit#(2) resp; Bool last; }
    FreezeAXIRead deriving (Bits, Eq, FShow);
typedef struct { Bit#(2) resp; }
    FreezeAXIResponse deriving (Bits, Eq, FShow);
interface FreezeAXIMaster;
    interface Get#(FreezeAXIAddr) aw;
    interface Get#(FreezeAXIWrite) w;
    interface Put#(FreezeAXIResponse) b;
    interface Get#(FreezeAXIAddr) ar;
    interface Put#(FreezeAXIRead) r;
endinterface
interface FreezeMemory#(type a, type d);
    interface BRAM2Port#(a,d) memory;
    interface FreezeAXIMaster axi;
    method Bool pending();
    method Bool write_pending();
    method Bool error();
endinterface

// Each entry is a 512-byte aligned slot in this master's independent address
// space. Narrow words occupy the low bits; only occupied bytes are strobed.
// A write retires only on B, so a later read cannot pass it. Port A wins when
// both queues are nonempty. Errors are sticky until reset and returned read
// data is zeroed; the system must report error instead of normal completion.
module mkFreezeMemory(FreezeMemory#(a,d))
    provisos(Bits#(a,awidth), Bits#(d,dwidth), Add#(awidth,apad,64),
             Add#(dwidth,dpad,4096));
    FIFOF#(BRAMRequest#(a,d)) qa <- mkSizedFIFOF(2);
    FIFOF#(BRAMRequest#(a,d)) qb <- mkSizedFIFOF(2);
    FIFOF#(d) ra <- mkSizedFIFOF(2);
    FIFOF#(d) rb <- mkSizedFIFOF(2);
    FIFOF#(FreezeAXIAddr) awq <- mkSizedFIFOF(1);
    FIFOF#(FreezeAXIWrite) wq <- mkSizedFIFOF(1);
    FIFOF#(FreezeAXIAddr) arq <- mkSizedFIFOF(1);
    Reg#(Bool) busy <- mkReg(False);
    Reg#(Bool) writing <- mkReg(False);
    Reg#(Bool) port_b <- mkReg(False);
    Reg#(Bool) respond <- mkReg(False);
    Reg#(Bool) failed <- mkReg(False);
    Reg#(d) written <- mkRegU;
    function Action launch(BRAMRequest#(a,d) req, Bool bport) = action
        FreezeAXIAddr address = FreezeAXIAddr {
            addr: zeroExtend(pack(req.address)) << 9, len: 0, size: 9, burst: 1 };
        if (req.write) begin
            awq.enq(address);
            Bit#(512) mask = (1 << ((valueOf(dwidth)+7)/8)) - 1;
            wq.enq(FreezeAXIWrite {data: zeroExtend(pack(req.datain)), strb: mask, last: True});
        end else arq.enq(address);
        busy <= True;
        writing <= req.write;
        port_b <= bport;
        respond <= req.responseOnWrite;
        written <= req.datain;
    endaction;
    rule issue_a (!busy && qa.notEmpty);
        launch(qa.first, False); qa.deq;
    endrule
    rule issue_b (!busy && !qa.notEmpty && qb.notEmpty);
        launch(qb.first, True); qb.deq;
    endrule
    interface BRAM2Port memory;
        interface BRAMServer portA;
            interface request = toPut(qa);
            interface response = toGet(ra);
        endinterface
        interface BRAMServer portB;
            interface request = toPut(qb);
            interface response = toGet(rb);
        endinterface
        method Action portAClear(); ra.clear; endmethod
        method Action portBClear(); rb.clear; endmethod
    endinterface
    interface FreezeAXIMaster axi;
        interface aw = toGet(awq);
        interface w = toGet(wq);
        interface ar = toGet(arq);
        interface Put b;
            method Action put(FreezeAXIResponse response) if (busy && writing && !awq.notEmpty && !wq.notEmpty);
                if (response.resp != 0) failed <= True;
                if (respond) begin
                    if (port_b) rb.enq(written); else ra.enq(written);
                end
                busy <= False;
            endmethod
        endinterface
        interface Put r;
            method Action put(FreezeAXIRead response) if (busy && !writing && !arq.notEmpty);
                Bool ok = response.resp == 0 && response.last;
                if (!ok) failed <= True;
                d value = ok ? unpack(truncate(response.data)) : unpack(0);
                if (port_b) rb.enq(value); else ra.enq(value);
                busy <= False;
            endmethod
        endinterface
    endinterface
    method Bool pending = busy || qa.notEmpty || qb.notEmpty || ra.notEmpty || rb.notEmpty;
    method Bool write_pending = (busy && writing)
        || qa.notEmpty || qb.notEmpty;
    method Bool error = failed;
endmodule
endpackage
