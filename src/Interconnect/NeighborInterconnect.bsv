import FIFOF::*;
import Vector::*;
import Connectable::*;
import SpecialFIFOs::*;
import GetPut::*;
import InterconnectTypes::*;
import Types::*;
import CommitIfc::*;
import Parameters::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_INTERCONNECT
`define DEBUG_INTERCONNECT_DISPLAY(args) $display args
`else
`define DEBUG_INTERCONNECT_DISPLAY(args) if (False) $display args
`endif

interface NeighborInputIfc;
    method ActionValue#(DataFlit) get_next();
    interface RecvCommit#(DataWithTarget) recv;
endinterface

module mkNeighborInput#(Integer x, Integer y) (NeighborInputIfc);
    Wire#(DataWithTarget) data_attached <- mkWire;
    Wire#(Bool) accepted <- mkDWire(False);
    FIFOF#(DataWithTarget) data_in <- mkPipelineFIFOF;

    rule handle_input;
        let t <- get_time();
        `DEBUG_INTERCONNECT_DISPLAY(("[CC: %d] Neighbor CU -> Interconnect: Flit: ", t, fshow(data_attached)));
        data_in.enq(data_attached);
        accepted <= True;
    endrule

    method ActionValue#(DataFlit) get_next();
        data_in.deq;
        return DataFlit { data: data_in.first.data, src_x: fromInteger(x), src_y: fromInteger(y), x: data_in.first.x, y: data_in.first.y };
    endmethod

    interface RecvCommit recv;
        method Action datain(DataWithTarget data);
            data_attached <= data;
        endmethod
        method Bool accept();
            return accepted;
        endmethod
    endinterface
endmodule

interface NeighborOutputIfc;
    interface FIFOF#(DataFlit) put;
    interface SendCommit#(ChannelMessage) send;
    interface SendCommit#(Maybe#(ChannelMessage)) send_maybe;
endinterface

module mkNeighborOutput#(Integer x, Integer y) (NeighborOutputIfc);
    FIFOF#(DataFlit) data_out <- mkPipelineFIFOF;

    interface FIFOF put;
        method Action enq(DataFlit data);
            data_out.enq(data);
        endmethod
        method Bool notFull();
            return data_out.notFull;
        endmethod
        method DataFlit first();
            let _unused = `DEBUG_INTERCONNECT_DISPLAY(("NeighborOutput.first not supported"));
            let z = $finish(-1);
            return ?;
        endmethod
        method Action deq();
            let _unused = `DEBUG_INTERCONNECT_DISPLAY(("NeighborOutput.deq not supported"));
            let z = $finish(-1);
        endmethod
    endinterface

    interface SendCommit send;
        method ChannelMessage dataout() if (data_out.notEmpty);
            return data_out.first.data;
        endmethod
        method Action ack();
            if (data_out.notEmpty) begin
                let data <- toGet(data_out).get;
                let t <- get_time();
                `DEBUG_INTERCONNECT_DISPLAY(("[CC: %d] Interconnect -> Neighbor CU: Flit: ", t, fshow(data)));
            end
        endmethod
    endinterface

    interface SendCommit send_maybe;
        method Maybe#(ChannelMessage) dataout();
            Maybe#(ChannelMessage) result = tagged Invalid;
            if (data_out.notEmpty) begin
                result = tagged Valid data_out.first.data;
            end
            return result;
        endmethod
        method Action ack();
            if (data_out.notEmpty) begin
                let data <- toGet(data_out).get;
                let t <- get_time();
                `DEBUG_INTERCONNECT_DISPLAY(("[CC: %d] Interconnect -> Neighbor CU (maybe): Flit: ", t, fshow(data)));
            end
        endmethod
    endinterface
endmodule

interface NeighborInterconnectIfc#(numeric type width, numeric type height);
    interface Vector#(height, Vector#(width, RecvCommit#(DataWithTarget))) recv;
    interface Vector#(height, Vector#(width, SendCommit#(ChannelMessage))) get;
    interface Vector#(height, Vector#(width, SendCommit#(Maybe#(ChannelMessage)))) get_maybe;
endinterface

// Reuse mkRouter from Interconnect.bsv for XY routing
import Interconnect::*;

module mkNeighborInterconnect(NeighborInterconnectIfc#(width, height));
    Vector#(height, Vector#(width, NeighborInputIfc)) input_units = newVector;
    Vector#(height, Vector#(width, NeighborOutputIfc)) output_units = newVector;
    Vector#(height, Vector#(width, Router#(ChannelMessage))) data_routers = newVector;

    for (Integer y = 0; y < valueOf(height); y = y + 1) begin
        for (Integer x = 0; x < valueOf(width); x = x + 1) begin
            data_routers[y][x] <- mkChannelMessageRouter(fromInteger(x), fromInteger(y));
            input_units[y][x] <- mkNeighborInput(x, y);
            output_units[y][x] <- mkNeighborOutput(x, y);
            mkConnection(input_units[y][x].get_next(), data_routers[y][x].put_ext());
            mkConnection(data_routers[y][x].into_ext(), output_units[y][x].put.enq());
        end
    end

    // Horizontal connections
    for (Integer y = 0; y < valueOf(height); y = y + 1) begin
        for (Integer x = 0; x < valueOf(width)-1; x = x + 1) begin
            mkConnection(data_routers[y][x].into_right(), data_routers[y][x+1].put_left());
            mkConnection(data_routers[y][x+1].into_left(), data_routers[y][x].put_right());
        end
    end

    // Vertical connections
    for (Integer y = 0; y < valueOf(height)-1; y = y + 1) begin
        for (Integer x = 0; x < valueOf(width); x = x + 1) begin
            mkConnection(data_routers[y][x].into_bottom(), data_routers[y+1][x].put_top());
            mkConnection(data_routers[y+1][x].into_top(), data_routers[y][x].put_bottom());
        end
    end

    function RecvCommit#(DataWithTarget) do_recv(NeighborInputIfc x) = x.recv;
    function SendCommit#(ChannelMessage) do_send(NeighborOutputIfc x) = x.send;
    function SendCommit#(Maybe#(ChannelMessage)) do_send_maybe(NeighborOutputIfc x) = x.send_maybe;

    interface recv = map(map(do_recv), input_units);
    interface get = map(map(do_send), output_units);
    interface get_maybe = map(map(do_send_maybe), output_units);
endmodule

// Convenience instantiation matching ModernHeteroSystem layout (5 x 4)
(* synthesize *)
module mkNeighborInterconnect_ModernHeteroSystem(NeighborInterconnectIfc#(5, 4));
    let ic <- mkNeighborInterconnect;
    return ic;
endmodule

// Convenience instantiation matching PMU grid size (NUM_PMUS_X x NUM_PMUS_Y)
(* synthesize *)
module mkNeighborInterconnect_PMUGrid(NeighborInterconnectIfc#(NUM_PMUS_X, NUM_PMUS_Y));
    let ic <- mkNeighborInterconnect;
    return ic;
endmodule
