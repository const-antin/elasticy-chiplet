"""Apply passive event logging, after the uninstrumented build has finished."""
from pathlib import Path
import sys
root = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path(__file__).resolve().parents[2]
def edit(name, replacements):
    p = root / name
    text = p.read_text()
    for old, new in replacements:
        assert text.count(old) == 1, (name, old, text.count(old))
        text = text.replace(old, new)
    p.write_text(text)
edit('elasticy/src/Interconnect/VCInterconnect.bsv', [
('`define DEBUG_IC_ORDER 0', '`define DEBUG_IC_ORDER 1'),
('ICORD ARRIVE node=', 'ICORD ARRIVE credit=%0d node='),
('$time, x_loc, y_loc, dir, sublane, flit.vc', '$time, y_first, x_loc, y_loc, dir, sublane, flit.vc'),
('ICORD DEPART node=(%0d,%0d) sel=%0d", $time, x_loc, y_loc, sel', 'ICORD DEPART credit=%0d node=(%0d,%0d) sel=%0d", $time, y_first, x_loc, y_loc, sel'),
('        if (is_credit_relevant) begin\n            if (is_new_target)', '''        ChannelMessage trace_cm = unpack(data_attached.data);
        let trace_t <- get_time();
        $display("I64 IN t=%0d x=%0d y=%0d p=%0d dx=%0d dy=%0d dp=%0d sid=%0d credit=%0d relevant=%0d reset=%0d free=%0d end=%0d corner=%0d", trace_t, current_x, current_y, port_id, data_attached.x, data_attached.y, trace_cm.id.pid, trace_cm.id.sid.id, credit_reg[1], is_credit_relevant, is_new_target, vc_data_is_credit_free(data_attached.data), trace_cm.body == tagged Tag_EndToken, is_corner);
        if (is_credit_relevant) begin
            if (is_new_target)'''),
('            if (accept_credit)\n                credit_reg[0]', '''            let trace_t <- get_time();
            $display("I64 CREDIT t=%0d x=%0d y=%0d p=%0d dx=%0d dy=%0d dp=%0d credit=%0d accepted=%0d", trace_t, current_x, current_y, port_id, credit.src_x, credit.src_y, credit.vc, credit_reg[0], accept_credit);
            if (accept_credit)
                credit_reg[0]'''),
('        data_out.deq;\n        // Symmetric', '''        ChannelMessage trace_cm = unpack(data.data);
        let trace_t <- get_time();
        $display("I64 OUT t=%0d x=%0d y=%0d p=%0d sx=%0d sy=%0d sp=%0d sid=%0d free=%0d end=%0d", trace_t, current_x, current_y, port_id, data.src_x, data.src_y, data.vc, trace_cm.id.sid.id, vc_data_is_credit_free(data.data), trace_cm.body == tagged Tag_EndToken);
        data_out.deq;
        // Symmetric'''),
('    method Action put_data(VCDataFlit data);\n        data_out.enq(data);', '''    method Action put_data(VCDataFlit data);
        ChannelMessage trace_cm = unpack(data.data);
        let trace_t <- get_time();
        $display("I64 QUEUE t=%0d x=%0d y=%0d p=%0d sx=%0d sy=%0d sp=%0d sid=%0d free=%0d end=%0d", trace_t, current_x, current_y, port_id, data.src_x, data.src_y, data.vc, trace_cm.id.sid.id, vc_data_is_credit_free(data.data), trace_cm.body == tagged Tag_EndToken);
        data_out.enq(data);'''),
])
edit('elasticy/src/Handshake/HandshakeInput.bsv', [
('                state <= Active;\n                request_type <= tagged Invalid;', '''                let trace_clock <- $time;
        $display("I64 HREADY t=%0d x=%0d y=%0d p=%0d sid=%0d sx=%0d sy=%0d sp=%0d cached=1", trace_clock/10, active_location.x, active_location.y, cfg.pid, cfg.sid.id, request_type.Valid.location.x, request_type.Valid.location.y, request_type.Valid.requester_port);
                state <= Active;
                request_type <= tagged Invalid;'''),
('                        state <= Active;\n                        input_data.deq();', '''                        let trace_clock <- $time;
        $display("I64 HREADY t=%0d x=%0d y=%0d p=%0d sid=%0d sx=%0d sy=%0d sp=%0d cached=0", trace_clock/10, active_location.x, active_location.y, data.id.pid, data.id.sid.id, rq.location.x, rq.location.y, rq.requester_port);
                        state <= Active;
                        input_data.deq();'''),
('                                state <= Idle;', '''                                let trace_clock <- $time;
        $display("I64 HEND t=%0d x=%0d y=%0d p=%0d sid=%0d", trace_clock/10, active_location.x, active_location.y, data.id.pid, data.id.sid.id);
                                state <= Idle;'''),
('        current_config <= tagged Valid incoming_global_port_id;', '''        let trace_clock <- $time;
        $display("I64 HCONFIG t=%0d x=%0d y=%0d p=%0d sid=%0d", trace_clock/10, active_location.x, active_location.y, incoming_global_port_id.pid, incoming_global_port_id.sid.id);
        current_config <= tagged Valid incoming_global_port_id;'''),
])
edit('elasticy/src/Handshake/HandshakeFabricBridge.bsv', [
('        ctrl_out.enq(DataWithTarget { x: tloc.x, y: tloc.y, data: pack(cm) });', '''        let trace_clock <- $time;
        $display("I64 HREQUEST t=%0d x=%0d y=%0d p=%0d dx=%0d dy=%0d dp=%0d sid=%0d", trace_clock/10, loc.x, loc.y, p, tloc.x, tloc.y, tgt.pid, tgt.sid.id);
        ctrl_out.enq(DataWithTarget { x: tloc.x, y: tloc.y, data: pack(cm) });'''),
('        if (cm.body matches tagged Tag_Response .rsp)\n            all_poh', '''        if (cm.body matches tagged Tag_Response .rsp) begin
            let trace_clock <- $time;
        $display("I64 HRESPONSE t=%0d x=%0d y=%0d p=%0d dx=%0d dy=%0d dp=%0d sid=%0d", trace_clock/10, loc.x, loc.y, rsp.requester_port, rsp.responder_location.x, rsp.responder_location.y, cm.id.pid, cm.id.sid.id);
            all_poh'''),
('                location: rsp.responder_location });\n        fabric_get_ctrl.ack();', '                location: rsp.responder_location });\n        end\n        fabric_get_ctrl.ack();'),
])
print('Passive issue64 trace instrumentation applied')
