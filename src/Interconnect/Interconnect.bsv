import FIFOF::*;
import Vector::*;
import Connectable::*;
import SpecialFIFOs::*;
import FShow::*;
import GetPut::*;
import StmtFSM::*;
import InterconnectTypes::*;
import Types::*;

interface Router#(type data_t);
    method ActionValue#(Flit#(data_t)) into_top();
    method ActionValue#(Flit#(data_t)) into_bottom();
    method ActionValue#(Flit#(data_t)) into_left();
    method ActionValue#(Flit#(data_t)) into_right();
    method ActionValue#(Flit#(data_t)) into_ext();
    method Action put_top(Flit#(data_t) flit);
    method Action put_bottom(Flit#(data_t) flit);
    method Action put_left(Flit#(data_t) flit);
    method Action put_right(Flit#(data_t) flit);
    method Action put_ext(Flit#(data_t) flit);
endinterface

// XY routing: 
// First route x, then route y.
module mkRouter#(
    UInt#(32) x_loc_int,
    UInt#(32) y_loc_int
) (Router#(data_t)) provisos (Bits#(data_t, data_t_size));
    XLoc x_loc = truncate(x_loc_int);
    YLoc y_loc = truncate(y_loc_int);
    FIFOF#(Flit#(data_t)) bottom_in <- mkPipelineFIFOF;
    FIFOF#(Flit#(data_t)) left_in <- mkPipelineFIFOF;
    FIFOF#(Flit#(data_t)) right_in <- mkPipelineFIFOF;
    FIFOF#(Flit#(data_t)) top_in <- mkPipelineFIFOF;
    FIFOF#(Flit#(data_t)) ext_in <- mkPipelineFIFOF;

    method ActionValue#(Flit#(data_t)) into_top() if (
        (left_in.notEmpty &&& left_in.first.x == x_loc &&& left_in.first.y < y_loc) ||
        (right_in.notEmpty &&& right_in.first.x == x_loc &&& right_in.first.y < y_loc) ||
        (bottom_in.notEmpty &&& bottom_in.first.x == x_loc &&& bottom_in.first.y < y_loc) ||
        (ext_in.notEmpty &&& ext_in.first.x == x_loc &&& ext_in.first.y < y_loc)
    );
        Flit#(data_t) data = ?;
        if (left_in.notEmpty &&& left_in.first.x == x_loc &&& left_in.first.y < y_loc) begin
            data = left_in.first;
            left_in.deq;
        end else if (right_in.notEmpty &&& right_in.first.x == x_loc &&& right_in.first.y < y_loc) begin
            data = right_in.first;
            right_in.deq;
        end else if (bottom_in.notEmpty &&& bottom_in.first.x == x_loc &&& bottom_in.first.y < y_loc) begin
            data = bottom_in.first;
            bottom_in.deq;
        end else if (ext_in.notEmpty &&& ext_in.first.x == x_loc &&& ext_in.first.y < y_loc) begin
            data = ext_in.first;
            ext_in.deq;
        end
        return data;
    endmethod

    method ActionValue#(Flit#(data_t)) into_bottom() if (
        (left_in.notEmpty &&& left_in.first.x == x_loc &&& left_in.first.y > y_loc) ||
        (right_in.notEmpty &&& right_in.first.x == x_loc &&& right_in.first.y > y_loc) ||
        (top_in.notEmpty &&& top_in.first.x == x_loc &&& top_in.first.y > y_loc) ||
        (ext_in.notEmpty &&& ext_in.first.x == x_loc &&& ext_in.first.y > y_loc)
    );
        Flit#(data_t) data = ?;
        if (left_in.notEmpty &&& left_in.first.x == x_loc &&& left_in.first.y > y_loc) begin
            data = left_in.first;
            left_in.deq;
        end else if (right_in.notEmpty &&& right_in.first.x == x_loc &&& right_in.first.y > y_loc) begin
            data = right_in.first;
            right_in.deq;
        end else if (top_in.notEmpty &&& top_in.first.x == x_loc &&& top_in.first.y > y_loc) begin
            data = top_in.first;
            top_in.deq;
        end else if (ext_in.notEmpty &&& ext_in.first.x == x_loc &&& ext_in.first.y > y_loc) begin
            data = ext_in.first;
            ext_in.deq;
        end
        return data;
    endmethod

    method ActionValue#(Flit#(data_t)) into_left() if (
        (right_in.notEmpty &&& right_in.first.x < x_loc) ||
        (ext_in.notEmpty &&& ext_in.first.x < x_loc)
    );
        Flit#(data_t) data = ?;
        if (right_in.notEmpty &&& right_in.first.x < x_loc) begin
            data = right_in.first;
            right_in.deq;
        end else if (ext_in.notEmpty &&& ext_in.first.x < x_loc) begin
            data = ext_in.first;
            ext_in.deq;
        end
        return data;
    endmethod

    method ActionValue#(Flit#(data_t)) into_right() if (
        (left_in.notEmpty &&& left_in.first.x > x_loc) ||
        (ext_in.notEmpty &&& ext_in.first.x > x_loc)
    );
        Flit#(data_t) data = ?;
        if (left_in.notEmpty &&& left_in.first.x > x_loc) begin
            data = left_in.first;
            left_in.deq;
        end else if (ext_in.notEmpty &&& ext_in.first.x > x_loc) begin
            data = ext_in.first;
            ext_in.deq;
        end
        return data;
    endmethod

    method ActionValue#(Flit#(data_t)) into_ext() if (
        (left_in.notEmpty &&& left_in.first.x == x_loc &&& left_in.first.y == y_loc) ||
        (right_in.notEmpty &&& right_in.first.x == x_loc &&& right_in.first.y == y_loc) ||
        (top_in.notEmpty &&& top_in.first.x == x_loc &&& top_in.first.y == y_loc) ||
        (bottom_in.notEmpty &&& bottom_in.first.x == x_loc &&& bottom_in.first.y == y_loc) ||
        (ext_in.notEmpty &&& ext_in.first.x == x_loc &&& ext_in.first.y == y_loc)
    );
        Flit#(data_t) data = ?;
        if (left_in.notEmpty &&& left_in.first.x == x_loc &&& left_in.first.y == y_loc) begin
            data = left_in.first;
            left_in.deq;
        end else if (right_in.notEmpty &&& right_in.first.x == x_loc &&& right_in.first.y == y_loc) begin
            data = right_in.first;
            right_in.deq;
        end else if (top_in.notEmpty &&& top_in.first.x == x_loc &&& top_in.first.y == y_loc) begin
            data = top_in.first;
            top_in.deq;
        end else if (bottom_in.notEmpty &&& bottom_in.first.x == x_loc &&& bottom_in.first.y == y_loc) begin
            data = bottom_in.first;
            bottom_in.deq;
        end else if (ext_in.notEmpty &&& ext_in.first.x == x_loc &&& ext_in.first.y == y_loc) begin
            data = ext_in.first;
            ext_in.deq;
        end
        return data;
    endmethod

    method Action put_top(Flit#(data_t) flit) = top_in.enq(flit);
    method Action put_bottom(Flit#(data_t) flit) = bottom_in.enq(flit);
    method Action put_left(Flit#(data_t) flit) = left_in.enq(flit);
    method Action put_right(Flit#(data_t) flit) = right_in.enq(flit);
    method Action put_ext(Flit#(data_t) flit) = ext_in.enq(flit);
endmodule 
 
interface InputUnitIfc;
    method ActionValue#(DataFlit) get_next();
    method Action put_credit(CreditFlit credit);
    interface Put#(DataWithTarget) put;
endinterface

module mkInputUnit#(
    Integer initial_credit,
    Integer x, Integer y,
    Bit#(4) port_id
) (InputUnitIfc);

    FIFOF#(DataWithTarget) data_in <- mkFIFOF;
    Reg#(CreditCount) credit_reg[2] <- mkCReg(2, fromInteger(initial_credit));

    rule cannot_enqueue if (credit_reg[1] == 0);
        $display("Input unit at (%d, %d, %d) cannot enqueue", fromInteger(x), fromInteger(y), port_id);
    endrule

    method ActionValue#(DataFlit) get_next() if (credit_reg[1] > 0);
        credit_reg[1] <= credit_reg[1] - 1;
        data_in.deq;
        $display("CU -> Interconnect [Port %d]: Flit: ", port_id, fshow(data_in.first));
        $display("Input unit at (%d, %d, %d) has %d credits left", fromInteger(x), fromInteger(y), port_id, credit_reg[1] - 1);
        return DataFlit { data: data_in.first.data, src_x: fromInteger(x), src_y: fromInteger(y), x: data_in.first.x, y: data_in.first.y };
    endmethod

    method Action put_credit(CreditFlit credit);
        credit_reg[0] <= credit_reg[0] + 1;
        $display("Input unit at (%d, %d, %d) received credit", fromInteger(x), fromInteger(y), port_id);
        $display("Input unit at (%d, %d, %d) has %d credits left", fromInteger(x), fromInteger(y), port_id, credit_reg[0] + 1);
    endmethod

    interface Put put = toPut(data_in);
endmodule


interface OutputUnitIfc;
    interface FIFOF#(DataFlit) put;
    method ActionValue#(CreditFlit) get_credit();
    interface Get#(ChannelMessage) get;
endinterface

module mkOutputUnit#(Integer x, Integer y, Integer num_credits, Bit#(4) port_id) (OutputUnitIfc);
    FIFOF#(CreditFlit) credit_fifo <- mkPipelineFIFOF;
    Reg#(UInt#(64)) counter <- mkReg(0);
    FIFOF#(DataFlit) data_out <- mkSizedBypassFIFOF(num_credits);

    interface FIFOF put; 
        method Action enq(DataFlit data);
            data_out.enq(data);
        endmethod

        method Bool notFull();
            return data_out.notFull && credit_fifo.notFull;
        endmethod

        method DataFlit first();
            let y = $display("Not implemented");
            let z = $finish(-1);
            return ?;
        endmethod

        method Action deq();
            let x = $display("Not implemented");
            let z = $finish(-1);
        endmethod
    endinterface 

    method ActionValue#(CreditFlit) get_credit();
        let x = credit_fifo.first;
        credit_fifo.deq;
        return x;
    endmethod

    interface Get get; 
        method ActionValue#(ChannelMessage) get() if (data_out.notEmpty);
            let data <- toGet(data_out).get;
            $display("Interconnect -> CU [Port %d]: Flit: ", port_id, fshow(data));
            credit_fifo.enq(CreditFlit {
                src_x: fromInteger(x),
                src_y: fromInteger(y),
                x: data.src_x,
                y: data.src_y
            });
            return data.data;
        endmethod
    endinterface
    
endmodule

(* synthesize *)
module mkChannelMessageRouter#(UInt#(32) x, UInt#(32) y) (
    Router#(ChannelMessage)
    );
    let r <- mkRouter(x, y);
    return r;
endmodule

(* synthesize *)
module mkCreditRouter#(UInt#(32) x, UInt#(32) y) (
    Router#(Credit)
    );
    let r <- mkRouter(x, y);
    return r;
endmodule

interface InterconnectIfc#(numeric type width, numeric type height);
    interface Vector#(height, Vector#(width, Put#(DataWithTarget))) put;
    interface Vector#(height, Vector#(width, Get#(ChannelMessage))) get;
endinterface

module mkInterconnect#(
    Integer initial_credit,
    Bit#(4) port_id
) (InterconnectIfc#(width, height));
    Vector#(height, Vector#(width, InputUnitIfc)) input_units = newVector;
    Vector#(height, Vector#(width, OutputUnitIfc)) output_units = newVector;
    Vector#(height, Vector#(width, Router#(ChannelMessage))) data_routers = newVector;
    Vector#(height, Vector#(width, Router#(Credit))) credit_routers = newVector;

    // xy == top left
    for (Integer y = 0; y < valueOf(height); y = y + 1) begin
        for (Integer x = 0; x < valueOf(width); x = x + 1) begin
            data_routers[y][x] <- mkChannelMessageRouter(fromInteger(x), fromInteger(y));
            credit_routers[y][x] <- mkCreditRouter(fromInteger(x), fromInteger(y));
            input_units[y][x] <- mkInputUnit(initial_credit, x, y, port_id);
            output_units[y][x] <- mkOutputUnit(x, y, initial_credit, port_id);
            mkConnection(input_units[y][x].get_next(), data_routers[y][x].put_ext());
            mkConnection(credit_routers[y][x].into_ext(), input_units[y][x].put_credit());

            mkConnection(output_units[y][x].get_credit(), credit_routers[y][x].put_ext());
            mkConnection(data_routers[y][x].into_ext(), output_units[y][x].put.enq());
        end
    end

    // Horizontal connections (left-right, right-left)
    for (Integer y = 0; y < valueOf(height); y = y + 1) begin
        for (Integer x = 0; x < valueOf(width)-1; x = x + 1) begin
            // Left to right
            mkConnection(data_routers[y][x].into_right(), data_routers[y][x+1].put_left());
            mkConnection(credit_routers[y][x].into_right(), credit_routers[y][x+1].put_left());
            // Right to left
            mkConnection(data_routers[y][x+1].into_left(), data_routers[y][x].put_right());
            mkConnection(credit_routers[y][x+1].into_left(), credit_routers[y][x].put_right());
        end
    end

    // Vertical connections (top-down, bottom-up)
    for (Integer y = 0; y < valueOf(height)-1; y = y + 1) begin
        for (Integer x = 0; x < valueOf(width); x = x + 1) begin
            // Top down 
            mkConnection(data_routers[y][x].into_bottom(), data_routers[y+1][x].put_top());
            mkConnection(credit_routers[y][x].into_bottom(), credit_routers[y+1][x].put_top());
            // Bottom up
            mkConnection(data_routers[y+1][x].into_top(), data_routers[y][x].put_bottom());
            mkConnection(credit_routers[y+1][x].into_top(), credit_routers[y][x].put_bottom());
        end
    end

    function Put#(DataWithTarget) do_put(InputUnitIfc x) = x.put;
    function Get#(ChannelMessage) do_get(OutputUnitIfc x) = x.get;

    interface put = map(map(do_put), input_units);
    interface get = map(map(do_get), output_units);

endmodule

module mkTestbench(Empty);
    InterconnectIfc#(3, 3) interconnect <- mkInterconnect(2, 0);

    let fsm <- mkAutoFSM(seq
        interconnect.put[0][0].put(DataWithTarget { data: unpack(0), x: 1, y: 1 });    
        action 
            let x <- interconnect.get[1][1].get();
        endaction 
        $finish();
    endseq);
    

endmodule