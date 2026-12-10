package StandaloneOperatorsTest;
import Vector::*;
import GetPut::*;
import AddressStream::*;
import Types::*;
import Parameters::*;
import Configs::*;
import StandaloneOperators::*;
import ReconfigurableIOUnit::*;

(* synthesize *)
module mkStandaloneOperatorsTest(Empty);
    let io <- mkStandaloneIO;
    Reg#(Bool) memoryPending <- mkReg(False);
    let mo <- mkStandaloneMO;
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(UInt#(3)) phase <- mkReg(0);
    Vector#(NUM_PORTS, Reg#(UInt#(8))) ioSent <- replicateM(mkReg(0));
    Vector#(NUM_PORTS, Reg#(UInt#(8))) moSent <- replicateM(mkReg(0));
    Reg#(UInt#(8)) ioReceived <- mkReg(0);
    Reg#(UInt#(8)) moReceived <- mkReg(0);
    let sid = StreamID {id: 7, compute_type: ComputeType_IO};
    let gid = GlobalPortID {sid: sid, pid: 0};
    function ChannelMessageBits message(Integer lane, UInt#(8) index);
        Tile data = pack(replicate(pack(index) + fromInteger(lane + 1)));
        return pack(ChannelMessage {id: GlobalPortID {
            sid: StreamID {id: 9, compute_type: ComputeType_IO}, pid: fromInteger(lane)},
            body: index == 7 ? tagged Tag_EndToken :
                tagged Tag_Data tuple3(tagged Tag_Tile data, truncate(index), 3)});
    endfunction
    rule tick;
        cycle <= cycle + 1;
        if (cycle == 200) begin $display("FAIL: standalone timeout"); $finish(1); end
    endrule
    rule identify;
        io.identity(tagged Valid gid);
        mo.identity(tagged Valid gid);
    endrule
    for (Integer p = 0; p < valueOf(NUM_PORTS); p = p + 1) begin
        Bool room = (cycle % 4 != fromInteger(p));
        rule drive;
            io.lanes[p].drive(phase == 0 && ioSent[p] < 8 ? tagged Valid message(p, ioSent[p]) : tagged Invalid, room);
            mo.lanes[p].drive(phase == 0 && moSent[p] < 8 ? tagged Valid message(p, moSent[p]) : tagged Invalid, room);
        endrule
        rule bypass_check(phase == 0 && (ioSent[p] < 8 || moSent[p] < 8));
            let a = io.lanes[p].produced;
            let b = mo.lanes[p].produced;
            Bool expectIO = room && ioSent[p] < 8;
            Bool expectMO = room && moSent[p] < 8;
            if (io.lanes[p].consumed != expectIO || isValid(a) != expectIO ||
                mo.lanes[p].consumed != expectMO || isValid(b) != expectMO) begin
                $display("FAIL: bypass handshake lane %0d cycle %0d", p, cycle); $finish(1);
            end
            if (a matches tagged Valid .bits) begin
                if (bits != message(p, ioSent[p])) begin $display("FAIL: IO bypass bits"); $finish(1); end
                ioSent[p] <= ioSent[p] + 1;
            end
            if (b matches tagged Valid .bits) begin
                if (bits != message(p, moSent[p])) begin $display("FAIL: MO bypass bits"); $finish(1); end
                moSent[p] <= moSent[p] + 1;
            end
        endrule
        rule no_consumption(phase == 2);
            if (io.lanes[p].consumed || mo.lanes[p].consumed ||
                ((!room || p != 1) && (isValid(io.lanes[p].produced) || isValid(mo.lanes[p].produced)))) begin
                $display("FAIL: configured lane guard"); $finish(1);
            end
        endrule
    end
    rule next_phase(phase == 0);
        Bool done = True;
        for (Integer p = 0; p < valueOf(NUM_PORTS); p = p + 1)
            done = done && ioSent[p] == 8 && moSent[p] == 8;
        if (done) phase <= 1;
    endrule
    rule memory_credit;
        io.control.offchip_read_credit_grant(io.control.offchip_read_credit_wanted);
        io.control.offchip_write_credit_grant(False);
    endrule
    rule memory_read(phase == 2 && !memoryPending);
        let req <- io.control.request.get;
        if (req.write || req.bits != fromInteger(valueOf(SizeOf#(Tile)))) begin
            $display("FAIL: IO memory request"); $finish(1);
        end
        memoryPending <= True;
    endrule
    rule memory_reply(memoryPending);
        io.control.response.put('1);
        memoryPending <= False;
    endrule
    rule configure(phase == 1);
        AddressStreamCfg cfg = defaultAddressStreamCfg();
        cfg.direction = tagged Read {output_idx: 1};
        cfg.shape[5] = 4;
        cfg.stride[5] = fromInteger(valueOf(SizeOf#(Tile))/8);
        io.control.set_new_config(tagged Valid tagged Tag_AddressStream cfg, sid);
        mo.set_new_config(tagged Valid tagged Tag_Counter CounterConfig {input_idx: tagged Invalid, output_idx: 1, max: 4}, sid);
        phase <= 2;
    endrule
    rule check_io(phase == 2);
        if (io.lanes[1].produced matches tagged Valid .bits) begin
            ChannelMessage m = unpack(bits);
            if (m.id != GlobalPortID {sid: sid, pid: 1}) begin $display("FAIL: IO identity"); $finish(1); end
            if (ioReceived < 4) begin
                if (m.body matches tagged Tag_Data {tagged Tag_Tile .value, .st, .tst}) begin
                    if (value != '1) begin $display("FAIL: IO memory data"); $finish(1); end
                end else begin $display("FAIL: IO data"); $finish(1); end
            end else if (ioReceived != 4 || m.body != tagged Tag_EndToken) begin $display("FAIL: IO end"); $finish(1); end
            ioReceived <= ioReceived + 1;
        end
    endrule
    rule check_mo(phase == 2);
        if (mo.lanes[1].produced matches tagged Valid .bits) begin
            ChannelMessage m = unpack(bits);
            if (m.id != GlobalPortID {sid: sid, pid: 1}) begin $display("FAIL: MO identity"); $finish(1); end
            if (moReceived < 4) begin
                if (m.body matches tagged Tag_Data {tagged Tag_Tile .value, .st, .tst}) begin
                    if (value != zeroExtend(pack(moReceived))) begin $display("FAIL: MO counter"); $finish(1); end
                end else begin $display("FAIL: MO data"); $finish(1); end
            end else if (moReceived != 4 || m.body != tagged Tag_EndToken) begin $display("FAIL: MO end"); $finish(1); end
            moReceived <= moReceived + 1;
        end
    endrule
    rule finish(phase == 2 && ioReceived == 5 && moReceived == 5);
        if (!io.control.all_outputs_end_token_dequeued || !mo.all_outputs_end_token_dequeued || io.control.error) begin
            $display("FAIL: standalone completion"); $finish(1);
        end
        $display("PASS: standalone IO/MO all-lane bypass, asymmetric backpressure, configured output, IDs and completion");
        $finish(0);
    endrule
endmodule
endpackage
