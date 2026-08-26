import Types::*; import Parameters::*;
import Vector::*; import List::*;
import ReconfigurableMetaUnit::*;
import ReconfigurableIOUnit::*;
import Configs::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Reconfigurable_Any::*;
import InterconnectTypes::*;
import HandshakeTypes::*;
import HandshakeInput::*;
import HandshakeOutput::*;
import ConfigReg::*;
import Connectable::*;
// State typedef moved to Reconfigurable_Any.bsv

function ChannelMessage as_channel_message(ChannelMessageBits data);
    return unpack(data);
endfunction

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_RECONFIGURABLE_IO_3META 1
`define DEBUG_RECONFIGURABLE_IO_3META_DISPLAY(args) (`DEBUG_RECONFIGURABLE_IO_3META != 0 ? $display args : noAction)

typedef 4 NUM_STAGES;
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;


// GetPortResponse and PublicOutputHandshake are defined in HandshakeTypes.

interface ReconfigurableIO_3META;
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recvs;
    interface Vector#(NUM_PORTS, SendCommit#(DataWithPTarget)) sends;
    interface Vector#(NUM_PORTS, GetPortResponse) get_port_responses;
    interface Vector#(NUM_PORTS, PublicOutputHandshake) public_output_handshakes;
    interface FIFOF#(Bool) done;
    (* always_ready *)
    method Bool offchip_read_credit_wanted();
    (* always_ready *)
    method Bool offchip_write_credit_wanted();
    (* always_ready, always_enabled *)
    method Action offchip_read_credit_grant(Bool g);
    (* always_ready, always_enabled *)
    method Action offchip_write_credit_grant(Bool g);
    (* always_ready *)
    method Bool reconfig_applied();
endinterface

(* synthesize *)
module mkReconfigurableIO_3META#(Location location)(ReconfigurableIO_3META);

    Wire#(Bool) oc_rd_grant_w <- mkDWire(False);
    Wire#(Bool) oc_wr_grant_w <- mkDWire(False);

    /****** Internal Pipeline ******/
    // Data in internal pipeline
    Vector#(TAdd#(NUM_STAGES, 1), Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits))) internal_fifos <- replicateM(replicateM(mkPipelineFIFOF));


    /****** IO Interfaces ******/
    // Data from interconnect: frominterconnect_fifof -> input_fifos -> input_adapter -> internal_fifos
    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessageBits)) frominterconnect_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessageBits);
    // This data is then put into the input_fifos
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) input_fifos <- replicateM(mkPipelineFIFOF);

    FIFOF#(ChannelMessageBits) filtered_port0_fifo <- mkPipelineFIFOF;

    // Input adaptation for opening and closing channels:
    function mkHandshakeTest(Integer i) = actionvalue
        let src = (i == 0) ? filtered_port0_fifo : frominterconnect_fifof[i].fifof;
        let x <- mkInputHandshake(src, input_fifos[i], location);
        return x;
    endactionvalue;
    Vector#(NUM_PORTS, InputHandshake_IFC) input_handshakes <- genWithM(mkHandshakeTest);

    // Data into output: output_fifo -> output_units -> output_handshakes
    let output_fifo = internal_fifos[4];
    Vector#(NUM_PORTS, OutputHandshake_IFC) output_handshakes <- replicateM(mkOutputHandshake(location));

    /****** Configuration State ******/
    // Configuration State
    Reg#(Vector#(NUM_PORTS, Maybe#(TargetLoc))) targets <- mkReg(replicate(tagged Invalid));
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Bool) configured <- mkConfigReg(False);
    FIFOF#(Bool) done_fifo <- mkFIFOF;
    Reg#(Bool) done_sent <- mkReg(True);

    // Reassembly state for multi-fragment reconfig.
    Reg#(Vector#(MaxReconfigFragments, Bit#(ReconfigFragmentBits))) reasm_vec
        <- mkReg(replicate(0));
    Reg#(UInt#(8)) frags_received <- mkReg(0);
    Reg#(UInt#(8)) frags_expected <- mkReg(0);
    PulseWire reconfig_applied_pulse <- mkPulseWire;

    /****** Internal Units ******/
    // Stages (always instantiated)
    let io1 <- mkReconfigurableIOUnit(internal_fifos[0], internal_fifos[1], id, 0);
    let mu1 <- mkReconfigurableMetaUnit(internal_fifos[1], internal_fifos[2], id, 1);
    let mu2 <- mkReconfigurableMetaUnit(internal_fifos[2], internal_fifos[3], id, 2);
    let mu3 <- mkReconfigurableMetaUnit(internal_fifos[3], internal_fifos[4], id, 3);

    rule drive_io1_credit_grants;
        io1.offchip_read_credit_grant(oc_rd_grant_w);
        io1.offchip_write_credit_grant(oc_wr_grant_w);
    endrule

    // Snapshot io1's credit-wanted signals into ConfigRegs each cycle.
    // The value methods below read ONLY these regs, making them CF with
    // reconfigure_me (which writes io1 state through set_new_config).
    // Without this, BSC sees the value methods' read-set overlapping
    // reconfigure_me's write-set and marks them conflicting — any rule
    // that calls the value method then permanently blocks reconfigure_me.
    Reg#(Bool) rg_oc_rd_want[2] <- mkCReg(2, False);
    Reg#(Bool) rg_oc_wr_want[2] <- mkCReg(2, False);

    rule snapshot_credit_wants;
        rg_oc_rd_want[1] <= io1.offchip_read_credit_wanted();
        rg_oc_wr_want[1] <= io1.offchip_write_credit_wanted();
    endrule

    Reg#(Bit#(32)) dbg_done_ctr <- mkReg(0);
    rule dbg_done_status if (configured && !done_sent);
        dbg_done_ctr <= dbg_done_ctr + 1;
`ifndef SYNTHESIS
        if (dbg_done_ctr[7:0] == 0) begin
            $display("DONE_DBG IO loc=(%0d,%0d) io1=%0d mu1=%0d mu2=%0d mu3=%0d",
                location.x, location.y,
                io1.all_outputs_end_token_dequeued(),
                mu1.all_outputs_end_token_dequeued(),
                mu2.all_outputs_end_token_dequeued(),
                mu3.all_outputs_end_token_dequeued());
            // Occupancy of every hop on the port-0 delivery chain
            // (frominterconnect -> filtered_port0 -> input_fifos -> internal_fifos[0]),
            // to locate where a trailing end token stops. notEmpty/notFull only:
            // reading .first here would put a notEmpty implicit condition on the
            // whole rule and hide the empty case we are trying to observe.
            // notEmpty only: mkPipelineFIFOF exposes notEmpty/notFull on
            // separate ports that bsc will not let one rule read in parallel.
            $display("ETTRACE IO3M_FIFOS loc=(%0d,%0d) fic0_ne=%0d filt0_ne=%0d in0_ne=%0d int00_ne=%0d",
                location.x, location.y,
                pack(frominterconnect_fifof[0].fifof.notEmpty),
                pack(filtered_port0_fifo.notEmpty),
                pack(input_fifos[0].notEmpty),
                pack(internal_fifos[0][0].notEmpty));
        end
`endif
    endrule

    rule detect_done if (configured && !done_sent
        && io1.all_outputs_end_token_dequeued()
        && mu1.all_outputs_end_token_dequeued()
        && mu2.all_outputs_end_token_dequeued()
        && mu3.all_outputs_end_token_dequeued());
        done_fifo.enq(True);
        done_sent <= True;
    endrule

    function RecvCommit#(t) get_recv(RecvCommitToFIFOF#(t) x) = x.recv;
    function SendCommit#(DataWithPTarget) get_send(OutputHandshake_IFC x) = x.snd;
    function PublicOutputHandshake get_public_output_handshake(OutputHandshake_IFC x) = interface PublicOutputHandshake;
        method Action put_response(ResponseChannel response) = x.put_response(response);
        method ActionValue#(RequestChannel) get_next_request_to_scheduler() = x.get_next_request_to_scheduler();
        method Bool has_next_request_to_scheduler() = x.has_next_request_to_scheduler();
    endinterface;

    function GetPortResponse mkGetPortResponse(Integer i);
        return interface GetPortResponse;
            method ActionValue#(ResponseChannel) get_port_response();
                let f <- input_handshakes[i].get_response();
                return f;
            endmethod 
            
            method Bool has_port_response() = input_handshakes[i].has_response();
        endinterface;
    endfunction

    // rule disp_configuration_fifo_first;
    //     $display("First in configuration fifo: ", fshow(configuration_send_fifos[0].first));
    // endrule 

    function Bool is_configuration(ChannelMessageBits raw);
        ChannelMessage cm = unpack(raw);
        case (cm.body) matches
            tagged Tag_Reconfig_Fragment ._: return True;
            default: return False;
        endcase
    endfunction

(* preempts = "intercept_config_port0, (attach_out, accept_deq)" *)
    rule intercept_config_port0 (is_configuration(frominterconnect_fifof[0].fifof.first));
        let raw = frominterconnect_fifof[0].fifof.first;
        frominterconnect_fifof[0].fifof.deq;
        ChannelMessage cm = unpack(raw);

        Vector#(MaxReconfigFragments, Bit#(ReconfigFragmentBits)) next_vec = reasm_vec;
        UInt#(8) next_received = frags_received;
        UInt#(8) next_expected = frags_expected;
        Bool do_apply = False;

        if (cm.body matches tagged Tag_Reconfig_Fragment .frag) begin
            Bool idx_ok = frag.idx < fromInteger(valueOf(MaxReconfigFragments));
            let restart = idx_ok && (frag.idx == 0);
            next_vec = restart ? replicate(0) : reasm_vec;
            if (idx_ok)
                next_vec[frag.idx] = frag.payload;
            next_received = !idx_ok ? frags_received :
                            restart ? 1 : (frags_received + 1);
            next_expected = !idx_ok ? frags_expected :
                            restart ? frag.total : frags_expected;
            Bool apply_now_frag = idx_ok && (next_received == next_expected) && (next_expected != 0);
            if (apply_now_frag) begin
                do_apply = True;
                Reconfigurable_Any_Config any_cfg = unpack(truncate(pack(next_vec)));
                if (any_cfg matches tagged Tag_IO_3META .cfg) begin
                    targets <= cfg.targets;
                    let new_id = GlobalPortID { sid: cfg.id, pid: 0 };
                    id <= tagged Valid new_id;
                    io1.set_new_config(cfg.io1, new_id.sid);
                    mu1.set_new_config(cfg.mu1, new_id.sid);
                    mu2.set_new_config(cfg.mu2, new_id.sid);
                    mu3.set_new_config(cfg.mu3, new_id.sid);
                    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
                        output_handshakes[i].reconfigure(cfg.targets[i]);
                    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
                        input_handshakes[i].reconfigure(GlobalPortID { sid: new_id.sid, pid: fromInteger(i) });
                    reconfiguring.send();
                    configured <= True;
                    done_sent <= False;
                    rg_oc_rd_want[0] <= False;
                    rg_oc_wr_want[0] <= False;
                    reconfig_applied_pulse.send();
                end
            end
        end

        reasm_vec      <= next_vec;
        frags_received <= do_apply ? 0 : next_received;
        frags_expected <= do_apply ? 0 : next_expected;
    endrule

    rule forward_port_0 (!is_configuration(frominterconnect_fifof[0].fifof.first) && !reconfiguring);
        let raw = frominterconnect_fifof[0].fifof.first;
        frominterconnect_fifof[0].fifof.deq;
        filtered_port0_fifo.enq(raw);
`ifndef SYNTHESIS
        if (as_channel_message(raw).body matches tagged Tag_EndToken)
            $display("ETTRACE IO3M_FWD_P0 loc=(%0d,%0d) EndToken -> filtered_port0",
                location.x, location.y);
`endif
    endrule

    rule forward if (!reconfiguring);
        if (configured) begin
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
                if (input_fifos[i].notEmpty &&& internal_fifos[0][i].notFull) begin
                    let raw_msg = input_fifos[i].first;
                    let cm = as_channel_message(raw_msg);
                    ChannelMessageBits enq_msg = raw_msg;
                    if (cm.body matches tagged Tag_Data .d &&& isValid(id) &&& cm.id.sid == id.Valid.sid) begin // TODO: This will at some point also have to include Tag_EndToken
                        enq_msg = pack(ChannelMessage { body: tagged Tag_Data d, id: cm.id });
                    end else if (cm.body matches tagged Tag_EndToken) begin // TODO: This will at some point also have to include Tag_EndToken
                        enq_msg = pack(ChannelMessage { body: tagged Tag_EndToken, id: cm.id });
                    end
                    
                    internal_fifos[0][i].enq(enq_msg);
                    input_fifos[i].deq;
`ifndef SYNTHESIS
                    if (cm.body matches tagged Tag_EndToken)
                        $display("ETTRACE IO3M_FWD loc=(%0d,%0d) port=%0d EndToken -> internal_fifos[0]",
                            location.x, location.y, i);
`endif
                end 
            end
        end
    endrule
    
    // Ensure block tokens have priority over regular data messages
    rule attach_out if (!reconfiguring && isValid(id)); 
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
            if (output_fifo[i].notEmpty &&& targets[i] matches tagged Valid .tgt) begin 
                ChannelMessage out_cm = unpack(output_fifo[i].first);
                if (out_cm.body matches tagged Tag_Data .data &&& out_cm.id.sid == id.Valid.sid) begin
                    let element = pack(ChannelMessage { body: tagged Tag_Data data, id: tgt.gpid });
                    output_handshakes[i].rcv.datain(element);
                end else if (out_cm.body matches tagged Tag_EndToken) begin
                    output_handshakes[i].rcv.datain(pack(ChannelMessage { body: tagged Tag_EndToken, id: tgt.gpid }));
                end
            end 
        end
    endrule 

    // Drop messages once the output unit has acknowledged them (its recv.accept
    // goes high in the same cycle that send.ack is called downstream).
    // Also drain output FIFOs for ports whose target is Invalid (no downstream consumer).
    // Also drain stale messages that attach_out cannot process (wrong SID, wrong
    // message type, wrong pipeline stage) to prevent permanent pipeline blockage.
    rule accept_deq;
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (output_handshakes[i].rcv.accept()) begin
                if (output_fifo[i].notEmpty) begin
                    output_fifo[i].deq;
                end else begin
                    `DEBUG_RECONFIGURABLE_IO_3META_DISPLAY(("FATAL: Output fifo is empty, but it should not be"));
                end
            end else if (!isValid(targets[i]) && output_fifo[i].notEmpty) begin
                output_fifo[i].deq;
            end else if (output_fifo[i].notEmpty &&& isValid(id)) begin
                ChannelMessage out_cm = unpack(output_fifo[i].first);
                case (out_cm.body) matches
                    tagged Tag_Data .data:
                        if (out_cm.id.sid != id.Valid.sid)
                            output_fifo[i].deq;
                    // attach_out always processes Tag_EndToken (no sid gate,
                    // unlike Tag_Data) -- it is never "stale/unprocessable",
                    // so don't drain it here. Draining it before the real
                    // output_handshakes[i].rcv.accept() fires would pop it
                    // out of output_fifo after only a single datain() call,
                    // and since output_handshakes[i].rcv's input_wire is a
                    // DWire that must be held/re-presented every cycle until
                    // genuinely accepted, the end token would never be
                    // re-offered and could be silently lost.
                    tagged Tag_EndToken: noAction;
                    default: output_fifo[i].deq;
                endcase
            end
        end
    endrule

    method Bool offchip_read_credit_wanted();
        return rg_oc_rd_want[1];
    endmethod
    method Bool offchip_write_credit_wanted();
        return rg_oc_wr_want[1];
    endmethod
    method Action offchip_read_credit_grant(Bool g);
        oc_rd_grant_w <= g;
    endmethod
    method Action offchip_write_credit_grant(Bool g);
        oc_wr_grant_w <= g;
    endmethod
    method Bool reconfig_applied();
        return reconfig_applied_pulse;
    endmethod

    interface recvs = map(get_recv, frominterconnect_fifof);
    interface sends = map(get_send, output_handshakes);
    interface get_port_responses = genWith(mkGetPortResponse);
    interface public_output_handshakes = map(get_public_output_handshake, output_handshakes);
    interface done = done_fifo;
endmodule
