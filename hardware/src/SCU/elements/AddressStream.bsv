`ifdef RTL_FREEZE
package AddressStream;
import Configs::*;
import Parameters::*;
import Types::*;
import Vector::*;
import GetPut::*;
import FIFOF::*;
import CommitIfc::*;
import Transpose_tile::*;

typedef struct {
    UInt#(64) address;
    UInt#(32) bits;
    Tile data;
    Bool write;
} AddressRequest deriving (Bits, Eq, FShow);

interface AddressStream;
    method Action set_config(Maybe#(AddressStreamCfg) cfg, StreamID sid);
    interface RecvCommit#(ChannelMessageBits) recv_control0;
    interface RecvCommit#(ChannelMessageBits) recv_control1;
    interface RecvCommit#(ChannelMessageBits) recv_data;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_data;
    method Bool done();
    method Bool error;
    method Bool request_ready();
    interface Get#(AddressRequest) request;
    interface Put#(Tile) response;
endinterface

// Return stop rank, logical tile stop, and carry out. The two innermost
// active dimensions constitute a physical tile; logical stops omit them.
function Tuple3#(StopToken, TileSt, Bool) addressStreamStops(Vector#(8, UInt#(32)) shape, Vector#(8, UInt#(32)) idx);
    StopToken st = 0; TileSt lt = 0;
    StopToken rank = 0; Bool carry = True; Bool logicalCarry = True;
    for (Integer d=7; d>=0; d=d-1) if (shape[d] != 0) begin
        rank = rank + 1;
        Bool last = idx[d] == shape[d]-1;
        carry = carry && last;
        if (carry) st = rank;
        if (rank > 2) begin
            logicalCarry = logicalCarry && last;
            if (logicalCarry) lt = rank-2;
        end
    end
    return tuple3(st, lt, carry);
endfunction

function Maybe#(UInt#(64)) addressStreamControlValue(ChannelMessage m);
    Maybe#(UInt#(64)) result = tagged Invalid;
    if (m.body matches tagged Tag_Data {.d, .st, .lt}) begin
        case (d) matches
            tagged Tag_Tile .t: result = tagged Valid unpack(truncate(t));
            tagged Tag_Scalar .s: result = tagged Valid zeroExtend(unpack(pack(s)));
            default: begin end
        endcase
    end
    return result;
endfunction

// Structured simulation events consumed by analyze_cross_sim_io.py.
// Emit data only when a memory request accepts its input, and End only after
// every required control/data stream has ended. No tracing hardware is added.
`ifndef SYNTHESIS
function Action traceWriterEvent(AddressStreamCfg c, StopToken st, Bool endToken);
    action
        Vector#(8, UInt#(32)) shape = replicate(0);
        UInt#(4) dimension = 0;
        for (Integer i=0; i<8; i=i+1) if (c.shape[i] != 0) begin
            shape[dimension] = c.shape[i];
            dimension = dimension + 1;
        end
        let ticks <- $time;
        if (endToken)
            $display("[AW_END CC:%0d file_path_id:%0d tensor_shape:%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d st:0 end:1]",
                ticks/10, c.file_path_id, shape[0], shape[1], shape[2], shape[3], shape[4], shape[5], shape[6], shape[7]);
        else
            $display("[AW_TRACE CC:%0d file_path_id:%0d tensor_shape:%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d st:%0d end:0]",
                ticks/10, c.file_path_id, shape[0], shape[1], shape[2], shape[3], shape[4], shape[5], shape[6], shape[7], st);
    endaction
endfunction
`endif

// Bounded pipeline FIFO: dequeue precedes enqueue, including when full.
// The ordered occupancy ports avoid a scheduler cycle between the producer's
// notFull check and the consumer's notEmpty check.
module mkAddressStreamQueue(FIFOF#(t)) provisos (Bits#(t, width));
    Vector#(8, Reg#(t)) slots <- replicateM(mkRegU);
    Reg#(UInt#(3)) head <- mkReg(0);
    Reg#(UInt#(3)) tail <- mkReg(0);
    Reg#(UInt#(4)) count[2] <- mkCReg(2, 0);
    method Bool notEmpty = count[0] != 0;
    method t first if (count[0] != 0) = slots[head];
    method Action deq if (count[0] != 0);
        head <= head + 1; count[0] <= count[0] - 1;
    endmethod
    method Bool notFull = count[1] < 8;
    method Action enq(t value) if (count[1] < 8);
        slots[tail] <= value; tail <= tail + 1; count[1] <= count[1] + 1;
    endmethod
    method Action clear;
        head <= 0; tail <= 0; count[1] <= 0;
    endmethod
endmodule

module mkAddressStream(AddressStream);
    Vector#(32,PulseWire) faultPulse <- replicateM(mkPulseWireOR);
    Reg#(Bool) streamError <- mkReg(False);
    rule record_fault;
        Bool anyFault = False;
        for(Integer i=0;i<32;i=i+1) anyFault = anyFault || faultPulse[i];
        if(anyFault) streamError <= True;
    endrule
    function Action streamFault(Integer site, String reason);
        action
`ifdef RTL_FREEZE
            faultPulse[site].send;
`else
            $fatal(1, "%s", reason);
`endif
        endaction
    endfunction
    Reg#(AddressStreamCfg) cfg <- mkReg(defaultAddressStreamCfg());
    Reg#(GlobalPortID) id <- mkRegU;
    Reg#(Bool) enabled <- mkReg(False);
    // Port 0 advances the current beat; port 1 can launch the next command
    // in that same cycle, without a bubble between short invocations.
    Reg#(Bool) active[2] <- mkCReg(2, False);
    FIFOF#(Tuple2#(StopToken, TileSt)) readMetadata <- mkAddressStreamQueue;
    // Reserve an output slot at issue, releasing it only at downstream ack.
    // Thus every pending response can drain even if output is stalled, and
    // reconfiguration can cancel buffered data without a circular wait.
    Reg#(UInt#(4)) occupied[2] <- mkCReg(2, 0);
    Reg#(Bool) controlEnded <- mkReg(True);
    Reg#(Bool) dataEnded <- mkReg(True);
    Reg#(Bool) finished <- mkReg(True);
    Reg#(Bool) eofQueued <- mkReg(False);
    Reg#(Vector#(8, UInt#(32))) idx[2] <- mkCReg(2, replicate(0));
    Reg#(UInt#(64)) runBase[2] <- mkCReg(2, 0);
    Reg#(UInt#(64)) beatOffset[2] <- mkCReg(2, 0);
    Reg#(UInt#(64)) remaining[2] <- mkCReg(2, 1);
    Reg#(StopToken) inputSt <- mkReg(0);
    Reg#(TileSt) inputLt <- mkReg(0);
    FIFOF#(ChannelMessageBits) outputQueue <- mkAddressStreamQueue;
    Wire#(Maybe#(ChannelMessage)) c0 <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) c1 <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) wd <- mkDWire(tagged Invalid);
    PulseWire ack0 <- mkPulseWire;
    PulseWire ack1 <- mkPulseWire;
    PulseWire ackData <- mkPulseWire;
    PulseWire reconfiguring <- mkPulseWire;

    function Bool idle();
        return enabled && !active[0] && !readMetadata.notEmpty && !reconfiguring;
    endfunction

    function Bool requestReady();
        return !streamError && enabled && active[0] && (!addressStreamReads(cfg) || occupied[1] < 8) && !reconfiguring &&
            (addressStreamReads(cfg) || isValid(wd));
    endfunction


    function Action advance();
        action
            let ext = cfg.shape;
            match {.st, .lt, .last} = addressStreamStops(ext, idx[0]);
            Vector#(8, UInt#(32)) next = idx[0];
            Bool carry = True;
            for (Integer d=7; d>=0; d=d-1) if (cfg.shape[d] != 0 && carry) begin
                if (idx[0][d] == ext[d]-1) next[d] = 0;
                else begin next[d] = idx[0][d]+1; carry = False; end
            end
            idx[0] <= next;
            if (last) begin
                if (remaining[0] > 1) begin
                    remaining[0] <= remaining[0]-1;
                    if (cfg.start matches tagged KV .k) begin
                        if (runBase[0] > maxBound-k.position_stride) streamFault(0, "AddressStream address overflow");
                        runBase[0] <= runBase[0]+k.position_stride;
                    end
                end else active[0] <= False;
            end
        endaction
    endfunction


    rule start_control (enabled && !active[1] && !reconfiguring && !controlEnded &&& c0 matches tagged Valid .m0);
        Bool needsPair = case (cfg.start) matches tagged KV .*: True; default: False; endcase;
        Bool pairReady = !needsPair || isValid(c1);
        ChannelMessage m1 = fromMaybe(?, c1);
        if (pairReady) begin
            Bool end0 = m0.body == tagged Tag_EndToken;
            Bool end1 = m1.body == tagged Tag_EndToken;
            if (needsPair && end0 != end1) streamFault(2, "AddressStream mismatched control EOF");
            else if (end0) begin
                controlEnded <= True; ack0.send;
                if (needsPair) ack1.send;
            end else if (m0.body matches tagged Tag_Data {.d, .st, .lt}) begin
                let value0 = addressStreamControlValue(m0);
                let value1 = addressStreamControlValue(m1);
                UInt#(132) base = zeroExtend(cfg.base);
                UInt#(64) count = 1;
                Bool launch = True;
                case (cfg.start) matches
                    tagged Pulse .p: launch = st >= p.trigger_rank;
                    tagged IndexedPulse .p: begin
                        launch = st >= p.trigger_rank;
                        if (!isValid(value0)) streamFault(3, "AddressStream invalid indexed pulse payload");
                        base = base + zeroExtend(fromMaybe(0,value0))*zeroExtend(p.scale);
                    end
                    tagged Address .a: begin
                        if (!isValid(value0)) streamFault(4, "AddressStream invalid address payload");
                        base = base + zeroExtend(fromMaybe(0,value0))*zeroExtend(a.scale);
                    end
                    tagged KV .k: begin
                        if (!isValid(value0) || !isValid(value1)) streamFault(5, "AddressStream invalid KV payload");
                        UInt#(64) len = fromMaybe(0,value1);
                        base = base + zeroExtend(fromMaybe(0,value0))*zeroExtend(k.row_stride);
                        if (k.last_only) base = base + zeroExtend(len == 0 ? 0 : len-1)*zeroExtend(k.position_stride);
                        else count = len;
                        launch = count != 0;
                    end
                    default: launch = False;
                endcase
                ack0.send; if (needsPair) ack1.send;
                if (launch) begin
                    if (!addressStreamReads(cfg) && dataEnded) streamFault(6, "AddressStream request after write EOF");
                    if (base > zeroExtend(UInt#(64)'(maxBound))) streamFault(7, "AddressStream address overflow");
                    runBase[1] <= truncate(base); remaining[1] <= count; idx[1] <= replicate(0); beatOffset[1] <= 0;
                    inputSt <= st; inputLt <= lt; active[1] <= True;
                end
            end else streamFault(8, "AddressStream invalid control message");
        end
    endrule

    // EOF is a stream message, never an RDA request. A short write stream or
    // extra data after the configured walk is a protocol error, not success.
    // Do not fire on ordinary active write data: this rule shares ackData
    // with request.get and can otherwise starve the file adapter's start rule.
    rule write_end (enabled && !addressStreamReads(cfg) && !dataEnded && !reconfiguring &&&
        wd matches tagged Valid .m &&&
        (m.body == tagged Tag_EndToken || (!active[0] && controlEnded)));
        if (m.body == tagged Tag_EndToken) begin
            if (active[0]) streamFault(9, "AddressStream premature write EOF");
            else begin dataEnded <= True; ackData.send; end
        end else if (!active[0] && controlEnded) streamFault(10, "AddressStream excess write data");
    endrule

    rule finish (idle() && controlEnded && dataEnded && !finished && !eofQueued);
        if (addressStreamReads(cfg)) begin
            outputQueue.enq(pack(ChannelMessage {id: id, body: tagged Tag_EndToken}));
            eofQueued <= True;
        end else begin
            finished <= True;
            `ifndef SYNTHESIS
            traceWriterEvent(cfg, 0, True);
            `endif
        end
    endrule

    interface Get request;
        method ActionValue#(AddressRequest) get if (requestReady());
            UInt#(128) address = zeroExtend(runBase[0]) + zeroExtend(beatOffset[0]);
            for (Integer d=0; d<8; d=d+1) address = address + zeroExtend(idx[0][d])*zeroExtend(cfg.stride[d]);
            Bool invalidRequest = address > zeroExtend(UInt#(64)'(maxBound));
            if (invalidRequest) streamFault(11, "AddressStream address overflow");
            Tile data = 0;
            if (addressStreamReads(cfg)) begin
                let ext = cfg.shape;
                match {.st, .lt, .last} = addressStreamStops(ext, idx[0]);
                StopToken trigger = 0; StopToken addSt = 0; TileSt addLt = 0;
                Bool merge = False;
                case (cfg.start) matches
                    tagged Pulse .p: begin trigger = p.trigger_rank; addSt = inputSt; addLt = inputLt; merge = True; end
                    tagged IndexedPulse .p: begin trigger = p.trigger_rank; addSt = inputSt; addLt = inputLt; merge = True; end
                    tagged KV .k: if (!k.last_only) begin
                        trigger = k.trigger_rank; merge = True;
                        if (remaining[0] == 1) begin
                            if (inputSt == maxBound || inputLt == maxBound) streamFault(12, "AddressStream KV stop overflow");
                            addSt = inputSt+1; addLt = inputLt+1;
                        end
                    end
                    default: begin end
                endcase
                // Widen before arithmetic so malformed ranks cannot silently wrap.
                if (merge) begin
                    UInt#(16) sumSt = zeroExtend(st)+zeroExtend(addSt);
                    UInt#(16) sumLt = zeroExtend(lt)+zeroExtend(addLt);
                    TileSt ltTrigger = trigger > 2 ? trigger-2 : 0;
                    Bool finalLogical = True;
                    StopToken rank = 0;
                    for (Integer d=7; d>=0; d=d-1) if (cfg.shape[d] != 0) begin
                        rank = rank+1;
                        if (rank > 2) finalLogical = finalLogical && idx[0][d] == ext[d]-1;
                    end
                    if (last) begin
                        if (sumSt < zeroExtend(trigger) || sumSt-zeroExtend(trigger) > zeroExtend(StopToken'(maxBound)))
                            streamFault(13, "AddressStream stop rank underflow/overflow");
                        st = truncate(sumSt-zeroExtend(trigger));
                    end
                    if (finalLogical) begin
                        if (sumLt < zeroExtend(ltTrigger) || sumLt-zeroExtend(ltTrigger) > zeroExtend(TileSt'(maxBound)))
                            streamFault(14, "AddressStream logical stop rank underflow/overflow");
                        lt = truncate(sumLt-zeroExtend(ltTrigger));
                    end
                end
                // Scalar metadata carries no logical-tile level; the
                // pipelined path computes stops here rather than in put.
                if (cfg.scalar_metadata) lt = 0;
                readMetadata.enq(tuple2(st, lt));
                occupied[1] <= occupied[1] + 1;
                advance();
            end
            else begin
                ChannelMessage m = fromMaybe(?, wd);
                if (m.body matches tagged Tag_Data {.d, .st, .lt} &&& d matches tagged Tag_Tile .t) begin
                    data = cfg.transposed ? transpose_tile(t) : t;
                    Tile mask = '1;
                    if (cfg.bits_per_beat < fromInteger(valueOf(SizeOf#(Tile)))) mask = (1 << cfg.bits_per_beat)-1;
                    data = data & mask;
                    ackData.send;
                    `ifndef SYNTHESIS
                    traceWriterEvent(cfg, st, False);
                    `endif
                    if (cfg.write_advance_rank matches tagged Valid .rank &&& st < rank) begin
                        UInt#(64) bytes = (zeroExtend(cfg.bits_per_beat)+7)/8;
                        if (beatOffset[0] > maxBound-bytes) streamFault(15, "AddressStream address overflow");
                        beatOffset[0] <= beatOffset[0] + bytes;
                    end
                    else begin beatOffset[0] <= 0; advance(); end
                end else begin invalidRequest = True; streamFault(16, "AddressStream writes require Tag_Tile"); end
            end
            return AddressRequest {address: truncate(address), bits: invalidRequest ? 0 : cfg.bits_per_beat, data: data, write: !addressStreamReads(cfg)};
        endmethod
    endinterface

    interface Put response;
        method Action put(Tile tile) if (addressStreamReads(cfg) && readMetadata.notEmpty && outputQueue.notFull && !reconfiguring);
            match {.st, .lt} = readMetadata.first;
            Tile t = cfg.transposed ? transpose_tile(tile) : tile;
            // Bits above the useful width are deterministic zero, including selectors.
            Tile mask = '1;
            if (cfg.bits_per_beat < fromInteger(valueOf(SizeOf#(Tile)))) mask = (1 << cfg.bits_per_beat)-1;
            outputQueue.enq(pack(ChannelMessage {id: id, body: tagged Tag_Data tuple3(tagged Tag_Tile (t & mask), st, lt)}));
            readMetadata.deq;
        endmethod
    endinterface

    interface RecvCommit recv_control0;
        method Action datain(ChannelMessageBits m); c0 <= tagged Valid unpack(m); endmethod
        method Bool accept = ack0;
    endinterface
    interface RecvCommit recv_control1;
        method Action datain(ChannelMessageBits m); c1 <= tagged Valid unpack(m); endmethod
        method Bool accept = ack1;
    endinterface
    interface RecvCommit recv_data;
        method Action datain(ChannelMessageBits m); wd <= tagged Valid unpack(m); endmethod
        method Bool accept = ackData;
    endinterface
    interface SendCommit send_data;
        method Maybe#(ChannelMessageBits) dataout = outputQueue.notEmpty ? tagged Valid outputQueue.first : tagged Invalid;
        method Action ack;
            if (outputQueue.notEmpty) begin
                ChannelMessage m = unpack(outputQueue.first);
                outputQueue.deq;
                if (m.body == tagged Tag_EndToken) finished <= True;
                else occupied[0] <= occupied[0] - 1;
            end
        endmethod
    endinterface

    // Responses are ordered. Reconfiguration waits for every accepted read
    // response before changing its transform/configuration. Buffered output
    // may be cancelled, matching the existing reconfiguration contract.
    method Action set_config(Maybe#(AddressStreamCfg) newCfg, StreamID sid) if (!readMetadata.notEmpty);
        reconfiguring.send;
        outputQueue.clear; occupied[1] <= 0; eofQueued <= False;
        idx[1] <= replicate(0); remaining[1] <= 1; beatOffset[1] <= 0;
        if (newCfg matches tagged Valid .c) begin
            if (c.bits_per_beat == 0 || c.bits_per_beat > fromInteger(valueOf(SizeOf#(Tile))))
                streamFault(17, "AddressStream invalid bits_per_beat");
            if (c.transposed && c.bits_per_beat != fromInteger(valueOf(SizeOf#(Tile))))
                streamFault(18, "AddressStream transpose requires full Tile");
            for (Integer d=0; d<8; d=d+1)
                if (c.ragged[d]) streamFault(19+d, "AddressStream ragged extent tables removed; use KV streams");
            cfg <= c; enabled <= True; finished <= False;
            Bool selfStart = c.start == tagged Self;
            active[1] <= selfStart; controlEnded <= selfStart; dataEnded <= addressStreamReads(c);
            runBase[1] <= c.base; inputSt <= 0; inputLt <= 0;
            PortID port = 0;
            if (c.direction matches tagged Read .r) port = r.output_idx;
            id <= GlobalPortID {sid: sid, pid: port};
        end else begin
            enabled <= False; active[1] <= False; finished <= True;
            controlEnded <= True; dataEnded <= True;
        end
    endmethod
    method Bool error = streamError;
    method Bool done = finished && !streamError;
    method Bool request_ready = requestReady();
endmodule
endpackage
`else
package AddressStream;
import Configs::*;
import Parameters::*;
import Types::*;
import Vector::*;
import GetPut::*;
import FIFOF::*;
`ifdef RAMULATOR_IO
import RegFile::*;
`endif
import CommitIfc::*;
import Transpose_tile::*;

typedef struct {
    UInt#(64) address;
    UInt#(32) bits;
    Tile data;
    Bool write;
`ifdef RAMULATOR_IO
    Int#(32) file_id;
    Bool scalar_metadata;
`endif
} AddressRequest deriving (Bits, Eq, FShow);

interface AddressStream;
    method Action set_config(Maybe#(AddressStreamCfg) cfg, StreamID sid);
    interface RecvCommit#(ChannelMessageBits) recv_control0;
    interface RecvCommit#(ChannelMessageBits) recv_control1;
    interface RecvCommit#(ChannelMessageBits) recv_data;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_data;
    method Bool done();
    method Bool error;
    method Bool request_ready();
`ifdef IO_ASYNC_DIAGNOSTICS
    method Int#(32) diagnostic_file_id();
`endif
    interface Get#(AddressRequest) request;
    interface Put#(Tile) response;
endinterface

// Return stop rank, logical tile stop, and carry out. The two innermost
// active dimensions constitute a physical tile; logical stops omit them.
function Tuple3#(StopToken, TileSt, Bool) addressStreamStops(Vector#(8, UInt#(32)) shape, Vector#(8, UInt#(32)) idx);
    StopToken st = 0; TileSt lt = 0;
    StopToken rank = 0; Bool carry = True; Bool logicalCarry = True;
    for (Integer d=7; d>=0; d=d-1) if (shape[d] != 0) begin
        rank = rank + 1;
        Bool last = idx[d] == shape[d]-1;
        carry = carry && last;
        if (carry) st = rank;
        if (rank > 2) begin
            logicalCarry = logicalCarry && last;
            if (logicalCarry) lt = rank-2;
        end
    end
    return tuple3(st, lt, carry);
endfunction

function Maybe#(UInt#(64)) addressStreamControlValue(ChannelMessage m);
    Maybe#(UInt#(64)) result = tagged Invalid;
    if (m.body matches tagged Tag_Data {.d, .st, .lt}) begin
        case (d) matches
            tagged Tag_Tile .t: result = tagged Valid unpack(truncate(t));
            tagged Tag_Scalar .s: result = tagged Valid zeroExtend(unpack(pack(s)));
            default: begin end
        endcase
    end
    return result;
endfunction

typedef Vector#(64, UInt#(7)) AddressStreamSuffixPrefix;
typedef Vector#(8, AddressStreamSuffixPrefix) AddressStreamSuffixes;

function Bool addressStreamRagged(AddressStreamCfg c);
    Bool result = False;
    for (Integer d=0; d<8; d=d+1) result = result || c.ragged[d];
    return result;
endfunction

// prefix[n-1] is one plus the last coordinate below n whose entire suffix
// has a leaf, or zero if none does. A child can have nonzero extent but no
// leaves; consulting its prefix recursively removes those empty subtrees.
function AddressStreamSuffixPrefix addressStreamSuffixPrefix(AddressStreamCfg c, Integer d, AddressStreamSuffixPrefix child);
    AddressStreamSuffixPrefix result = replicate(0);
    UInt#(7) last = 0;
    for (Integer i=0; i<64; i=i+1) begin
        UInt#(32) limit = c.shape[d+1] == 0 ? 1 : c.shape[d+1];
        if (c.shape[d+1] != 0 && c.ragged[d]) limit = min(limit,c.ragged_extents[i]);
        UInt#(6) childIndex = truncate(min(limit,64)-1);
        if (limit != 0 && child[childIndex] != 0) last = fromInteger(i+1);
        result[i] = last;
    end
    return result;
endfunction

function Vector#(8, UInt#(32)) addressStreamExtents(AddressStreamCfg c, Vector#(8, UInt#(32)) idx, AddressStreamSuffixes suffixes);
    Vector#(8, UInt#(32)) ext = c.shape;
    for (Integer d=1; d<8; d=d+1)
        if (c.ragged[d-1] && c.shape[d] != 0)
            ext[d] = min(c.shape[d], c.ragged_extents[UInt#(6)'(truncate(idx[d-1]))]);
    if (addressStreamRagged(c))
        for (Integer d=0; d<8; d=d+1) if (ext[d] != 0) begin
            UInt#(7) last = suffixes[d][UInt#(6)'(truncate(min(ext[d],64)-1))];
            // A dimension exceeding 64 cannot index the ragged table (this
            // is validated at configuration), so its children are identical.
            if (ext[d] <= 64 || last == 0) ext[d] = zeroExtend(last);
        end
    return ext;
endfunction

function Bool addressStreamEmpty(AddressStreamCfg c, Vector#(8, UInt#(32)) idx, AddressStreamSuffixes suffixes);
    let ext = addressStreamExtents(c,idx,suffixes);
    Bool empty = False;
    for (Integer d=0; d<8; d=d+1) empty = empty || (c.shape[d] != 0 && ext[d] == 0);
    return empty;
endfunction

// Structured simulation events consumed by analyze_cross_sim_io.py.
// Emit data only when a memory request accepts its input, and End only after
// every required control/data stream has ended. No tracing hardware is added.
`ifndef SYNTHESIS
function Action traceWriterEvent(AddressStreamCfg c, StopToken st, Bool endToken);
    action
        Vector#(8, UInt#(32)) shape = replicate(0);
        UInt#(4) dimension = 0;
        for (Integer i=0; i<8; i=i+1) if (c.shape[i] != 0) begin
            shape[dimension] = c.shape[i];
            dimension = dimension + 1;
        end
        let ticks <- $time;
        if (endToken)
            $display("[AW_END CC:%0d file_path_id:%0d tensor_shape:%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d st:0 end:1]",
                ticks/10, c.file_path_id, shape[0], shape[1], shape[2], shape[3], shape[4], shape[5], shape[6], shape[7]);
        else
            $display("[AW_TRACE CC:%0d file_path_id:%0d tensor_shape:%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d st:%0d end:0]",
                ticks/10, c.file_path_id, shape[0], shape[1], shape[2], shape[3], shape[4], shape[5], shape[6], shape[7], st);
    endaction
endfunction
`endif

// Bounded pipeline FIFO: dequeue precedes enqueue, including when full.
// The ordered occupancy ports avoid a scheduler cycle between the producer's
// notFull check and the consumer's notEmpty check.
module mkAddressStreamQueue(FIFOF#(t)) provisos (Bits#(t, width));
    Vector#(8, Reg#(t)) slots <- replicateM(mkRegU);
    Reg#(UInt#(3)) head <- mkReg(0);
    Reg#(UInt#(3)) tail <- mkReg(0);
    Reg#(UInt#(4)) count[2] <- mkCReg(2, 0);
    method Bool notEmpty = count[0] != 0;
    method t first if (count[0] != 0) = slots[head];
    method Action deq if (count[0] != 0);
        head <= head + 1; count[0] <= count[0] - 1;
    endmethod
    method Bool notFull = count[1] < 8;
    method Action enq(t value) if (count[1] < 8);
        slots[tail] <= value; tail <= tail + 1; count[1] <= count[1] + 1;
    endmethod
    method Action clear;
        head <= 0; tail <= 0; count[1] <= 0;
    endmethod
endmodule

`ifdef RAMULATOR_IO
// SRAM-backed output reservations with the same dequeue-before-enqueue
// contract as mkAddressStreamQueue. A conventional FIFOF creates a scheduling
// cycle through SendCommit.dataout/ack and can starve response delivery.
module mkAddressStreamHBMQueue(FIFOF#(t)) provisos (Bits#(t, width));
    RegFile#(Bit#(8),t) slots <- mkRegFileFull;
    Reg#(Bit#(8)) head <- mkReg(0);
    Reg#(Bit#(8)) tail <- mkReg(0);
    Reg#(UInt#(9)) count[2] <- mkCReg(2,0);
    method Bool notEmpty = count[0] != 0;
    method t first if(count[0] != 0) = slots.sub(head);
    method Action deq if(count[0] != 0);
        head <= head+1; count[0] <= count[0]-1;
    endmethod
    method Bool notFull = count[1] < 256;
    method Action enq(t value) if(count[1] < 256);
        slots.upd(tail,value); tail <= tail+1; count[1] <= count[1]+1;
    endmethod
    method Action clear;
        head <= 0; tail <= 0; count[1] <= 0;
    endmethod
endmodule
`endif

module mkAddressStreamWithWindow#(Bool compact)(AddressStream);
    `ifndef SYNTHESIS
    Reg#(Bool) traceReads <- mkReg(False);
    `endif
    Reg#(AddressStreamCfg) cfg <- mkReg(defaultAddressStreamCfg());
    Reg#(GlobalPortID) id <- mkRegU;
    Reg#(Bool) enabled <- mkReg(False);
    // Port 0 advances the current beat; port 1 can launch the next command
    // in that same cycle, without a bubble between short invocations.
    Reg#(Bool) active[2] <- mkCReg(2, False);
`ifdef RAMULATOR_IO
    FIFOF#(Tuple2#(StopToken, TileSt)) readMetadata <- mkSizedFIFOF(compact ? 8 : 256);
`else
    FIFOF#(Tuple2#(StopToken, TileSt)) readMetadata <- mkAddressStreamQueue;
`endif
    // Reserve an output slot at issue, releasing it only at downstream ack.
    // Thus every pending response can drain even if output is stalled, and
    // reconfiguration can cancel buffered data without a circular wait.
`ifdef RAMULATOR_IO
    Reg#(UInt#(9)) occupied[2] <- mkCReg(2, 0);
    Integer readWindow=compact ? 8 : 256;
`else
    Reg#(UInt#(4)) occupied[2] <- mkCReg(2, 0);
    Integer readWindow=8;
`endif
    Reg#(Bool) controlEnded <- mkReg(True);
    Reg#(Bool) dataEnded <- mkReg(True);
    Reg#(Bool) finished <- mkReg(True);
    Reg#(Bool) eofQueued <- mkReg(False);
    Reg#(AddressStreamSuffixes) suffixes <- mkReg(replicate(replicate(0)));
    Reg#(UInt#(3)) suffixDim <- mkReg(7);
    Reg#(Bool) metadataReady <- mkReg(False);
    Reg#(Vector#(8, UInt#(32))) idx[2] <- mkCReg(2, replicate(0));
    Reg#(UInt#(64)) runBase[2] <- mkCReg(2, 0);
    Reg#(UInt#(64)) beatOffset[2] <- mkCReg(2, 0);
    Reg#(UInt#(64)) remaining[2] <- mkCReg(2, 1);
    Reg#(StopToken) inputSt <- mkReg(0);
    Reg#(TileSt) inputLt <- mkReg(0);
`ifdef RAMULATOR_IO
    // Every accepted read reserves its eventual output slot. Even a stopped
    // consumer cannot prevent all outstanding responses draining for reconfig.
    FIFOF#(ChannelMessageBits) outputQueue <- compact ? mkAddressStreamQueue : mkAddressStreamHBMQueue;
`else
    FIFOF#(ChannelMessageBits) outputQueue <- mkAddressStreamQueue;
`endif
    Wire#(Maybe#(ChannelMessage)) c0 <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) c1 <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) wd <- mkDWire(tagged Invalid);
    PulseWire ack0 <- mkPulseWire;
    PulseWire ack1 <- mkPulseWire;
    PulseWire ackData <- mkPulseWire;
    PulseWire reconfiguring <- mkPulseWire;

    function Bool idle();
        return enabled && metadataReady && !active[0] && !readMetadata.notEmpty && !reconfiguring;
    endfunction

    function Bool requestReady();
        return enabled && metadataReady && active[0] && (!addressStreamReads(cfg) || occupied[1] < fromInteger(readWindow)) && !reconfiguring &&
            !addressStreamEmpty(cfg,idx[0],suffixes) && (addressStreamReads(cfg) || isValid(wd));
    endfunction

`ifdef IO_ASYNC_DIAGNOSTICS
    Reg#(Maybe#(Bit#(256))) diag_previous_reader <- mkReg(tagged Invalid);
    // Only beginning-of-cycle registers/queue ports are sampled. Reading
    // requestReady() here would mix occupied port1 with output port0 and
    // make this observer conflict with output acknowledgement.
    rule diagnostic_reader_state (enabled);
        Bool preReady = metadataReady && active[0]
            && (!addressStreamReads(cfg) || occupied[0] < fromInteger(readWindow))
            && !addressStreamEmpty(cfg,idx[0],suffixes);
        // Dynamic write-data availability and reconfiguration are deliberately
        // excluded: this field is pre-state, not the actual request firing guard.
        Bit#(256) state=zeroExtend(pack(tuple8(cfg.file_path_id,id,active[0],finished,metadataReady,
            occupied[0],remaining[0],tuple4(preReady,readMetadata.notEmpty,outputQueue.notEmpty,eofQueued))));
        if(diag_previous_reader != tagged Valid state) begin
            let t <- $time;
            $display("ASYNC_READER cc=%0d file=%0d sid=%0d active=%0d done=%0d metadata=%0d occupied=%0d window=%0d remaining=%0d pre_request_ready=%0d outstanding=%0d queued=%0d eof=%0d compact=%0d",
                t/10,cfg.file_path_id,id.sid.id,pack(active[0]),pack(finished),pack(metadataReady),
                occupied[0],readWindow,remaining[0],pack(preReady),pack(readMetadata.notEmpty),
                pack(outputQueue.notEmpty),pack(eofQueued),pack(compact));
            diag_previous_reader <= tagged Valid state;
        end
    endrule
`endif
    // Eight setup cycles for ragged configurations; rectangular walks need
    // no table. Build bottom-up through registers instead of a recursively
    // expanded combinational network in every memory-request guard.
    rule prepare_suffixes (enabled && !metadataReady && !reconfiguring);
        AddressStreamSuffixes next = suffixes;
        if (suffixDim == 7)
            for (Integer i=0; i<64; i=i+1) next[7][i] = fromInteger(i+1);
        for (Integer d=0; d<7; d=d+1)
            if (suffixDim == fromInteger(d)) next[d] = addressStreamSuffixPrefix(cfg,d,suffixes[d+1]);
        suffixes <= next;
        if (suffixDim == 0) metadataReady <= True;
        else suffixDim <= suffixDim-1;
    endrule

    function Action advance();
        action
            let ext = addressStreamExtents(cfg,idx[0],suffixes);
            match {.st, .lt, .last} = addressStreamStops(ext, idx[0]);
            Vector#(8, UInt#(32)) next = idx[0];
            Bool carry = True;
            for (Integer d=7; d>=0; d=d-1) if (cfg.shape[d] != 0 && carry) begin
                if (idx[0][d] == ext[d]-1) next[d] = 0;
                else begin next[d] = idx[0][d]+1; carry = False; end
            end
            idx[0] <= next;
            if (last) begin
                if (remaining[0] > 1) begin
                    remaining[0] <= remaining[0]-1;
                    if (cfg.start matches tagged KV .k) begin
                        if (runBase[0] > maxBound-k.position_stride) $fatal(1, "AddressStream address overflow");
                        runBase[0] <= runBase[0]+k.position_stride;
                    end
                end else active[0] <= False;
            end
        endaction
    endfunction

    // Skip empty ragged subtrees without issuing a phantom memory beat.
    rule skip_empty (enabled && metadataReady && active[0] && !reconfiguring && addressStreamEmpty(cfg,idx[0],suffixes));
        let ext = addressStreamExtents(cfg,idx[0],suffixes);
        Vector#(8, UInt#(32)) next = idx[0];
        Int#(5) emptyDim = 8;
        for (Integer d=7; d>=0; d=d-1)
            if (cfg.shape[d] != 0 && ext[d] == 0) emptyDim = fromInteger(d);
        Bool carry = True;
        for (Integer d=7; d>=0; d=d-1) begin
            if (fromInteger(d) >= emptyDim) next[d] = 0;
            else if (cfg.shape[d] != 0 && carry) begin
                if (idx[0][d] == ext[d]-1) next[d] = 0;
                else begin next[d] = idx[0][d]+1; carry = False; end
            end
        end
        idx[0] <= next;
        if (carry) begin
            if (remaining[0] > 1) begin
                remaining[0] <= remaining[0]-1;
                if (cfg.start matches tagged KV .k) begin
                    if (runBase[0] > maxBound-k.position_stride) $fatal(1, "AddressStream address overflow");
                    runBase[0] <= runBase[0]+k.position_stride;
                end
            end else active[0] <= False;
        end
    endrule

    rule start_control (enabled && metadataReady && !active[1] && !reconfiguring && !controlEnded &&& c0 matches tagged Valid .m0);
        Bool needsPair = case (cfg.start) matches tagged KV .*: True; default: False; endcase;
        Bool pairReady = !needsPair || isValid(c1);
        ChannelMessage m1 = fromMaybe(?, c1);
        if (pairReady) begin
            Bool end0 = m0.body == tagged Tag_EndToken;
            Bool end1 = m1.body == tagged Tag_EndToken;
            if (needsPair && end0 != end1) $fatal(1, "AddressStream mismatched control EOF");
            else if (end0) begin
                controlEnded <= True; ack0.send;
                if (needsPair) ack1.send;
            end else if (m0.body matches tagged Tag_Data {.d, .st, .lt}) begin
                let value0 = addressStreamControlValue(m0);
                let value1 = addressStreamControlValue(m1);
                UInt#(132) base = zeroExtend(cfg.base);
                UInt#(64) count = 1;
                Bool launch = True;
                case (cfg.start) matches
                    tagged Pulse .p: launch = st >= p.trigger_rank;
                    tagged IndexedPulse .p: begin
                        launch = st >= p.trigger_rank;
                        if (!isValid(value0)) $fatal(1, "AddressStream invalid indexed pulse payload");
                        base = base + zeroExtend(fromMaybe(0,value0))*zeroExtend(p.scale);
                    end
                    tagged Address .a: begin
                        if (!isValid(value0)) $fatal(1, "AddressStream invalid address payload");
                        base = base + zeroExtend(fromMaybe(0,value0))*zeroExtend(a.scale);
                    end
                    tagged KV .k: begin
                        if (!isValid(value0) || !isValid(value1)) $fatal(1, "AddressStream invalid KV payload");
                        UInt#(64) len = fromMaybe(0,value1);
                        base = base + zeroExtend(fromMaybe(0,value0))*zeroExtend(k.row_stride);
                        if (k.last_only) base = base + zeroExtend(len == 0 ? 0 : len-1)*zeroExtend(k.position_stride);
                        else count = len;
                        launch = count != 0;
                    end
                    default: launch = False;
                endcase
                ack0.send; if (needsPair) ack1.send;
                if (launch) begin
                    if (!addressStreamReads(cfg) && dataEnded) $fatal(1, "AddressStream request after write EOF");
                    if (base > zeroExtend(UInt#(64)'(maxBound))) $fatal(1, "AddressStream address overflow");
                    runBase[1] <= truncate(base); remaining[1] <= count; idx[1] <= replicate(0); beatOffset[1] <= 0;
                    inputSt <= st; inputLt <= lt; active[1] <= True;
                end
            end else $fatal(1, "AddressStream invalid control message");
        end
    endrule

    // EOF is a stream message, never an RDA request. A short write stream or
    // extra data after the configured walk is a protocol error, not success.
    // Do not fire on ordinary active write data: this rule shares ackData
    // with request.get and can otherwise starve the file adapter's start rule.
    rule write_end (enabled && metadataReady && !addressStreamReads(cfg) && !dataEnded && !reconfiguring &&
        (!active[0] || !addressStreamEmpty(cfg,idx[0],suffixes)) &&& wd matches tagged Valid .m &&&
        (m.body == tagged Tag_EndToken || (!active[0] && controlEnded)));
        if (m.body == tagged Tag_EndToken) begin
            if (active[0]) $fatal(1, "AddressStream premature write EOF");
            else begin dataEnded <= True; ackData.send; end
        end else if (!active[0] && controlEnded) $fatal(1, "AddressStream excess write data");
    endrule

    rule finish (idle() && controlEnded && dataEnded && !finished && !eofQueued);
        if (addressStreamReads(cfg)) begin
            outputQueue.enq(pack(ChannelMessage {id: id, body: tagged Tag_EndToken}));
            eofQueued <= True;
        end else begin
            finished <= True;
            `ifndef SYNTHESIS
            traceWriterEvent(cfg, 0, True);
            `endif
        end
    endrule

    interface Get request;
        method ActionValue#(AddressRequest) get if (requestReady());
            UInt#(128) address = zeroExtend(runBase[0]) + zeroExtend(beatOffset[0]);
            for (Integer d=0; d<8; d=d+1) address = address + zeroExtend(idx[0][d])*zeroExtend(cfg.stride[d]);
            if (address > zeroExtend(UInt#(64)'(maxBound))) $fatal(1, "AddressStream address overflow");
            Tile data = 0;
            if (addressStreamReads(cfg)) begin
                `ifndef SYNTHESIS
                if (traceReads) begin
                    let ticks <- $time;
                    $display("[AR_TRACE CC:%0d file_path_id:%0d address:%0d bits:%0d]",
                        ticks/10, cfg.file_path_id, address, cfg.bits_per_beat);
                end
                `endif
                let ext = addressStreamExtents(cfg,idx[0],suffixes);
                match {.st, .lt, .last} = addressStreamStops(ext, idx[0]);
                StopToken trigger = 0; StopToken addSt = 0; TileSt addLt = 0;
                Bool merge = False;
                case (cfg.start) matches
                    tagged Pulse .p: begin trigger = p.trigger_rank; addSt = inputSt; addLt = inputLt; merge = True; end
                    tagged IndexedPulse .p: begin trigger = p.trigger_rank; addSt = inputSt; addLt = inputLt; merge = True; end
                    tagged KV .k: if (!k.last_only) begin
                        trigger = k.trigger_rank; merge = True;
                        if (remaining[0] == 1) begin
                            if (inputSt == maxBound || inputLt == maxBound) $fatal(1, "AddressStream KV stop overflow");
                            addSt = inputSt+1; addLt = inputLt+1;
                        end
                    end
                    default: begin end
                endcase
                // Widen before arithmetic so malformed ranks cannot silently wrap.
                if (merge) begin
                    UInt#(16) sumSt = zeroExtend(st)+zeroExtend(addSt);
                    UInt#(16) sumLt = zeroExtend(lt)+zeroExtend(addLt);
                    TileSt ltTrigger = trigger > 2 ? trigger-2 : 0;
                    Bool finalLogical = True;
                    StopToken rank = 0;
                    for (Integer d=7; d>=0; d=d-1) if (cfg.shape[d] != 0) begin
                        rank = rank+1;
                        if (rank > 2) finalLogical = finalLogical && idx[0][d] == ext[d]-1;
                    end
                    if (last) begin
                        if (sumSt < zeroExtend(trigger) || sumSt-zeroExtend(trigger) > zeroExtend(StopToken'(maxBound)))
                            $fatal(1, "AddressStream stop rank underflow/overflow");
                        st = truncate(sumSt-zeroExtend(trigger));
                    end
                    if (finalLogical) begin
                        if (sumLt < zeroExtend(ltTrigger) || sumLt-zeroExtend(ltTrigger) > zeroExtend(TileSt'(maxBound)))
                            $fatal(1, "AddressStream logical stop rank underflow/overflow");
                        lt = truncate(sumLt-zeroExtend(ltTrigger));
                    end
                end
                // Scalar metadata carries no logical-tile level; the
                // pipelined path computes stops here rather than in put.
                if (cfg.scalar_metadata) lt = 0;
                readMetadata.enq(tuple2(st, lt));
                occupied[1] <= occupied[1] + 1;
                advance();
            end
            else begin
                ChannelMessage m = fromMaybe(?, wd);
                if (m.body matches tagged Tag_Data {.d, .st, .lt} &&& d matches tagged Tag_Tile .t) begin
                    data = cfg.transposed ? transpose_tile(t) : t;
                    Tile mask = '1;
                    if (cfg.bits_per_beat < fromInteger(valueOf(SizeOf#(Tile)))) mask = (1 << cfg.bits_per_beat)-1;
                    data = data & mask;
                    ackData.send;
                    `ifndef SYNTHESIS
                    traceWriterEvent(cfg, st, False);
                    `endif
                    if (cfg.write_advance_rank matches tagged Valid .rank &&& st < rank) begin
                        UInt#(64) bytes = (zeroExtend(cfg.bits_per_beat)+7)/8;
                        if (beatOffset[0] > maxBound-bytes) $fatal(1, "AddressStream address overflow");
                        beatOffset[0] <= beatOffset[0] + bytes;
                    end
                    else begin beatOffset[0] <= 0; advance(); end
                end else $fatal(1, "AddressStream writes require Tag_Tile");
            end
            return AddressRequest {address: truncate(address), bits: cfg.bits_per_beat, data: data, write: !addressStreamReads(cfg)
`ifdef RAMULATOR_IO
                ,file_id: cfg.file_path_id, scalar_metadata: cfg.scalar_metadata
`endif
            };
        endmethod
    endinterface

    interface Put response;
        method Action put(Tile tile) if (addressStreamReads(cfg) && readMetadata.notEmpty && outputQueue.notFull && !reconfiguring);
            match {.st, .lt} = readMetadata.first;
            Tile t = cfg.transposed ? transpose_tile(tile) : tile;
            // Bits above the useful width are deterministic zero, including selectors.
            Tile mask = '1;
            if (cfg.bits_per_beat < fromInteger(valueOf(SizeOf#(Tile)))) mask = (1 << cfg.bits_per_beat)-1;
            outputQueue.enq(pack(ChannelMessage {id: id, body: tagged Tag_Data tuple3(tagged Tag_Tile (t & mask), st, lt)}));
            readMetadata.deq;
        endmethod
    endinterface

    interface RecvCommit recv_control0;
        method Action datain(ChannelMessageBits m); c0 <= tagged Valid unpack(m); endmethod
        method Bool accept = ack0;
    endinterface
    interface RecvCommit recv_control1;
        method Action datain(ChannelMessageBits m); c1 <= tagged Valid unpack(m); endmethod
        method Bool accept = ack1;
    endinterface
    interface RecvCommit recv_data;
        method Action datain(ChannelMessageBits m); wd <= tagged Valid unpack(m); endmethod
        method Bool accept = ackData;
    endinterface
    interface SendCommit send_data;
        method Maybe#(ChannelMessageBits) dataout = outputQueue.notEmpty ? tagged Valid outputQueue.first : tagged Invalid;
        method Action ack;
            if (outputQueue.notEmpty) begin
                ChannelMessage m = unpack(outputQueue.first);
                outputQueue.deq;
                if (m.body == tagged Tag_EndToken) finished <= True;
                else occupied[0] <= occupied[0] - 1;
            end
        endmethod
    endinterface

    // Responses are ordered. Reconfiguration waits for every accepted read
    // response before changing its transform/configuration. Buffered output
    // may be cancelled, matching the existing reconfiguration contract.
    method Action set_config(Maybe#(AddressStreamCfg) newCfg, StreamID sid) if (!readMetadata.notEmpty);
        reconfiguring.send;
        `ifndef SYNTHESIS
        Bool tracing <- $test$plusargs("trace-memory-addresses");
        traceReads <= tracing;
        `endif
        outputQueue.clear; occupied[1] <= 0; eofQueued <= False;
        idx[1] <= replicate(0); remaining[1] <= 1; beatOffset[1] <= 0;
        if (newCfg matches tagged Valid .c) begin
            if (c.bits_per_beat == 0 || c.bits_per_beat > fromInteger(valueOf(SizeOf#(Tile))))
                $fatal(1, "AddressStream invalid bits_per_beat");
            if (c.transposed && c.bits_per_beat != fromInteger(valueOf(SizeOf#(Tile))))
                $fatal(1, "AddressStream transpose requires full Tile");
            for (Integer d=0; d<7; d=d+1)
                if (c.ragged[d] && c.shape[d] > 64) $fatal(1, "AddressStream ragged table index exceeds 63");
            cfg <= c; enabled <= True; finished <= False;
            metadataReady <= !addressStreamRagged(c); suffixDim <= 7;
            Bool selfStart = c.start == tagged Self;
            active[1] <= selfStart; controlEnded <= selfStart; dataEnded <= addressStreamReads(c);
            runBase[1] <= c.base; inputSt <= 0; inputLt <= 0;
            PortID port = 0;
            if (c.direction matches tagged Read .r) port = zeroExtend(r.output_idx);
            id <= GlobalPortID {sid: sid, pid: port};
        end else begin
            enabled <= False; active[1] <= False; finished <= True;
            controlEnded <= True; dataEnded <= True;
        end
    endmethod
    method Bool error = False;
    method Bool done = finished;
    method Bool request_ready = requestReady();
`ifdef IO_ASYNC_DIAGNOSTICS
    method Int#(32) diagnostic_file_id = cfg.file_path_id;
`endif
endmodule
module mkAddressStream(AddressStream);
    let engine <- mkAddressStreamWithWindow(False);
    return engine;
endmodule
endpackage
`endif
