import FIFOF::*;
import Vector::*;
import Connectable::*;
import SpecialFIFOs::*;
import FShow::*;
import GetPut::*;
import StmtFSM::*;
import InterconnectTypes::*;
import Types::*;
import CommitIfc::*;
import Parameters::*;

`include "DebugFlagsShared.bsv"
`include "DebugCommon.bsv"
`define DEBUG_INTERCONNECT_DISPLAY(args) (`DEBUG_INTERCONNECT != 0 ? $display args : noAction)

/* Utility functions */
function Bool data_is_cancel(ChannelMessageBits data); 
    Bool is_cancel = False;
    ChannelMessage cm = unpack(data);
    if (cm.body matches tagged Tag_Terminate .canc) begin
        is_cancel = True;
    end
    return is_cancel;
endfunction

/* Important: The Position (0, 0) in the interconnect has a special treatment and is currently excluded from the credit system. */
/* This is because the preemption unit at the top left corner sends to MULTIPLE targets, and never sends more data than can be buffered within the target (at least when not accounting for divider/request/response messages). */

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
    interface RecvCommit#(DataWithTarget) recv;
endinterface

module mkInputUnit#(
    Integer initial_credit,
    Integer x, Integer y,
    Bit#(4) port_id
) (InputUnitIfc);

    Wire#(DataWithTarget) data_attached <- mkWire;
    Wire#(Bool) accepted <- mkDWire(False);
    FIFOF#(DataWithTarget) data_in <- mkPipelineFIFOF;
    Reg#(CreditCount) credit_reg[2] <- mkCReg(2, fromInteger(initial_credit));

    Reg#(Maybe#(Tuple2#(XLoc, YLoc))) last_target <- mkReg(tagged Invalid);

    Bool is_non_zero_dest = (data_attached.x != 0 || data_attached.y != 0);
    Bool is_credit_relevant = (x != 0 || y != 0) && is_non_zero_dest && !data_is_cancel(data_attached.data);

    Bool is_new_target = False;
    if (is_credit_relevant &&& last_target matches tagged Valid {.lx, .ly})
        is_new_target = (lx != data_attached.x || ly != data_attached.y);

    rule handle_input if (credit_reg[1] > 0 || (x == 0 && y == 0) || !is_non_zero_dest || data_is_cancel(data_attached.data) || is_new_target);
        let t <- get_time();
        // `DEBUG_INTERCONNECT_DISPLAY(("[CC: %d] CU -> Interconnect [Port %d]: Flit: ", t, port_id, fshow(data_attached)));

        if (is_credit_relevant) begin
            if (is_new_target) begin
                // `DEBUG_INTERCONNECT_DISPLAY(("New target detected, resetting credits to %d", fromInteger(initial_credit) - 1));
                credit_reg[1] <= fromInteger(initial_credit) - 1;
                last_target <= tagged Valid tuple2(data_attached.x, data_attached.y);
            end else begin
                // `DEBUG_INTERCONNECT_DISPLAY(("Consuming credit"));
                credit_reg[1] <= credit_reg[1] - 1;
                last_target <= tagged Valid tuple2(data_attached.x, data_attached.y);
            end
        end

        // `DEBUG_INTERCONNECT_DISPLAY(("Input unit at (%d, %d, %d) has %d credits left", fromInteger(x), fromInteger(y), port_id, credit_reg[1]));
        data_in.enq(data_attached);
        accepted <= True;
    endrule

    rule cannot_enqueue if (credit_reg[1] == 0 && (x != 0 || y != 0) && !is_new_target);
        // `DEBUG_INTERCONNECT_DISPLAY(("Input unit at (%d, %d, %d) cannot enqueue", fromInteger(x), fromInteger(y), port_id));
    endrule

    method ActionValue#(DataFlit) get_next();        
        data_in.deq;
        return DataFlit { data: data_in.first.data, src_x: fromInteger(x), src_y: fromInteger(y), x: data_in.first.x, y: data_in.first.y, route_yx: data_in.first.route_yx };
    endmethod

    method Action put_credit(CreditFlit credit);
        if ((x != 0 || y != 0) &&& (credit.src_x != 0 || credit.src_y != 0)) begin
            Bool accept_credit = True;
            if (last_target matches tagged Valid {.lx, .ly}) begin
                accept_credit = (credit.src_x == lx && credit.src_y == ly);
            end
            if (accept_credit) begin
                credit_reg[0] <= credit_reg[0] + 1;
                // `DEBUG_INTERCONNECT_DISPLAY(("Input unit at (%d, %d, %d) received credit from (%d, %d)", fromInteger(x), fromInteger(y), port_id, credit.src_x, credit.src_y));
                // `DEBUG_INTERCONNECT_DISPLAY(("Input unit at (%d, %d, %d) has %d credits left", fromInteger(x), fromInteger(y), port_id, credit_reg[0] + 1));
            end else begin
                // `DEBUG_INTERCONNECT_DISPLAY(("Input unit at (%d, %d, %d) dropping phantom credit from (%d, %d), current target is (%d, %d)", fromInteger(x), fromInteger(y), port_id, credit.src_x, credit.src_y, tpl_1(last_target.Valid), tpl_2(last_target.Valid)));
            end
        end
    endmethod

    interface RecvCommit recv; 
        method Action datain(DataWithTarget data);
            `DEBUG_INTERCONNECT_DISPLAY(("Attached data to input unit at (%d, %d, %d): ", fromInteger(x), fromInteger(y), port_id, fshow(data)));
            data_attached <= data;
        endmethod 

        method Bool accept();
            return accepted;
        endmethod 
    endinterface 
endmodule


interface OutputUnitIfc;
    interface FIFOF#(DataFlit) put;
    method ActionValue#(CreditFlit) get_credit();
    interface SendCommit#(ChannelMessageBits) send;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_maybe;
endinterface

module mkOutputUnit#(Integer x, Integer y, Integer num_credits, Bit#(4) port_id) (OutputUnitIfc);
    FIFOF#(CreditFlit) credit_fifo <- mkPipelineFIFOF;
    FIFOF#(DataFlit) data_out <- mkSizedBypassFIFOF(num_credits+5); // TODO: Ugly hack that should solve backpressure problem for now

    interface FIFOF put; 
        method Action enq(DataFlit data);
            data_out.enq(data);
        endmethod

        method Bool notFull();
            return data_out.notFull && credit_fifo.notFull;
        endmethod

        method DataFlit first();
            let _unused = `DEBUG_INTERCONNECT_DISPLAY(("Not implemented"));
            let z = $finish(-1);
            return ?;
        endmethod

        method Action deq();
            let _unused = `DEBUG_INTERCONNECT_DISPLAY(("Not implemented"));
            let z = $finish(-1);
        endmethod
    endinterface 

    method ActionValue#(CreditFlit) get_credit();
        let x = credit_fifo.first;
        credit_fifo.deq;
        return x;
    endmethod

    interface SendCommit send; 
        method ChannelMessageBits dataout() if (data_out.notEmpty && credit_fifo.notFull);
            return data_out.first.data;
        endmethod

        method Action ack();
            if (data_out.notEmpty && credit_fifo.notFull) begin
                let data <- toGet(data_out).get;
                let t <- get_time();
                ChannelMessage cm = unpack(data.data);
                // `DEBUG_INTERCONNECT_DISPLAY(("[CC: %d] Interconnect -> CU [Port %d]: Flit: ", t, port_id, fshow(cm)));
                if (!data_is_cancel(data.data)) begin
                    credit_fifo.enq(CreditFlit {
                        src_x: fromInteger(x),
                        src_y: fromInteger(y),
                        x: data.src_x,
                        y: data.src_y,
                        route_yx: data.route_yx
                    });
                end 
            end
        endmethod 
    endinterface

    interface SendCommit send_maybe; 
        method Maybe#(ChannelMessageBits) dataout();
            Maybe#(ChannelMessageBits) result = tagged Invalid;
            if (data_out.notEmpty && credit_fifo.notFull) begin
                result = tagged Valid pack(data_out.first.data);
            end
            return result;
        endmethod

        method Action ack();
            if (data_out.notEmpty && credit_fifo.notFull) begin
                let data <- toGet(data_out).get;
                let t <- get_time();
                // `DEBUG_INTERCONNECT_DISPLAY(("[CC: %d] Interconnect -> CU [Port %d]: Flit: ", t, port_id, fshow(data)));
                if (!data_is_cancel(data.data)) begin
                    credit_fifo.enq(CreditFlit {
                        src_x: fromInteger(x),
                        src_y: fromInteger(y),
                        x: data.src_x,
                        y: data.src_y,
                        route_yx: data.route_yx
                    });
                end 
            end
        endmethod 
    endinterface
endmodule

(* synthesize *)
module mkChannelMessageRouter#(UInt#(32) x, UInt#(32) y) (
    Router#(ChannelMessageBits)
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
    interface Vector#(height, Vector#(width, RecvCommit#(DataWithTarget))) recv;
    interface Vector#(height, Vector#(width, SendCommit#(ChannelMessageBits))) get;
    interface Vector#(height, Vector#(width, SendCommit#(Maybe#(ChannelMessageBits)))) get_maybe;
endinterface

module mkInterconnect#(
    Integer initial_credit,
    Bit#(4) port_id
) (InterconnectIfc#(width, height));
    Vector#(height, Vector#(width, InputUnitIfc)) input_units = newVector;
    Vector#(height, Vector#(width, OutputUnitIfc)) output_units = newVector;
    Vector#(height, Vector#(width, Router#(ChannelMessageBits))) data_routers = newVector;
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

    function RecvCommit#(DataWithTarget) do_recv(InputUnitIfc x) = x.recv;
    function SendCommit#(ChannelMessageBits) do_send(OutputUnitIfc x) = x.send;
    function SendCommit#(Maybe#(ChannelMessageBits)) do_send_maybe(OutputUnitIfc x) = x.send_maybe;

    interface recv = map(map(do_recv), input_units);
    interface get = map(map(do_send), output_units);
    interface get_maybe = map(map(do_send_maybe), output_units);

endmodule