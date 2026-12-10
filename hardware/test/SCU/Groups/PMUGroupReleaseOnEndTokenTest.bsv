package PMUGroupReleaseOnEndTokenTest;

import TestBase::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import Reconfigurable_Any::*;
import Types::*;
import Parameters::*;
import Configs::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Vector::*;
import List::*;
import Connectable::*;
import CommitToFIFO::*;
import HandshakeTypes::*;

function Vector#(n, t) vecFromListPad(List#(t) xs, t pad)
    provisos (Bits#(t, _));

    function Vector#(n, t) fill(Integer idx, List#(t) rest, Vector#(n, t) acc);
        Vector#(n, t) out;
        if (idx >= valueOf(n)) begin
            out = acc;
        end else begin
            case (rest) matches
                tagged Nil: out = acc;
                default: begin
                    Vector#(n, t) next = acc;
                    next[idx] = List::head(rest);
                    out = fill(idx + 1, List::tail(rest), next);
                end
            endcase
        end
        return out;
    endfunction

    return fill(0, xs, replicate(pad));
endfunction

// Regression for s72: a blocking PMU releases a Ref on port 1 after the
// trailing data end token, and that Ref must survive the configured meta
// stages far enough to create the port-1 output-handshake request.
module mkPMUGroupReleaseOnEndTokenTest(Test);
    Location loc = Location { x: 4, y: 5 };
    StreamID sid = StreamID { id: 72, compute_type: ComputeType_PMU };
    GlobalPortID data_id = GlobalPortID { sid: sid, pid: 1 };

    ReconfigurablePMU_3META_COMPUTE grp <-
        mkReconfigurablePMU_3META_COMPUTE(loc, Location { x: 1, y: 4 }, 4'b1111);

    Vector#(NUM_PORTS, FIFOFToSendCommit#(ChannelMessageBits)) sources <-
        replicateM(mkFIFOFToSendCommit);
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
        mkConnection(sources[i].send, grp.recvs[i]);

    rule grant_credits;
        grp.offchip_read_credit_grant(True);
        grp.offchip_write_credit_grant(True);
    endrule

    Reg#(UInt#(16)) cycles <- mkReg(0);
    rule watchdog;
        cycles <= cycles + 1;
        if (cycles > 5000)
            test_failure_with_code(72);
    endrule

    ReconfigurablePMU_3META_COMPUTE_Config cfg = ReconfigurablePMU_3META_COMPUTE_Config {
        pmu1: tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
            data_input_idx: 1, rank: maxBound, storage_limit: 5,
            token_output_idx: 1, token_input_idx: 0, data_output_idx: 0,
            evict_priority: tagged Valid 15, accum_rank: tagged Invalid,
            repeat_cfg: RepeatConfig { count: 0, rank: maxBound, promotes: False },
            parallel: tagged Invalid, accum_reduces_t_st_level: False,
            token_promotes_t_st_level: False, passthrough: False
        },
        mu1: tagged Valid tagged Tag_Flatten FlattenConfig {
            input_idx: 0, output_idx: 0, rank: 3
        },
        mu2: tagged Valid tagged Tag_Broadcast BroadcastConfig {
            input_idx: 0,
            output_idx: vecFromListPad(
                Cons(tagged Valid 0, Cons(tagged Valid 2,
                    Cons(tagged Valid 3, Cons(tagged Invalid, Nil)))),
                tagged Invalid)
        },
        mu3: tagged Invalid,
        cu1: tagged Invalid,
        id: sid,
        ready: False,
        targets: vecFromListPad(Cons(
            tagged Valid TargetLoc { gpid: GlobalPortID { sid: StreamID { id: 4, compute_type: ComputeType_PMU }, pid: 1 }, location: Location { x: 6, y: 5 } }, Cons(
            tagged Valid TargetLoc { gpid: GlobalPortID { sid: sid, pid: 0 }, location: loc }, Cons(
            tagged Valid TargetLoc { gpid: GlobalPortID { sid: StreamID { id: 5, compute_type: ComputeType_PMU }, pid: 1 }, location: Location { x: 4, y: 3 } }, Cons(
            tagged Valid TargetLoc { gpid: GlobalPortID { sid: StreamID { id: 6, compute_type: ComputeType_PMU }, pid: 1 }, location: Location { x: 2, y: 3 } }, Nil)))), tagged Invalid),
        placement: tagged Valid loc,
        order_index: 0
    };

    RequestType request = RequestType {
        request_id: data_id,
        location: Location { x: 3, y: 6 },
        ctr: 0,
        requester_port: 0,
        target_location: loc
    };

    Reg#(UInt#(8)) i <- mkReg(0);

    mkAutoFSM(seq
        grp.write_config(cfg, False);
        grp.start();
        sources[1].fifof.enq(pack(ChannelMessage {
            body: tagged Tag_Request ChannelMessageRequestType {
                location: request.location, ctr: request.ctr,
                requester_port: request.requester_port,
                target_location: request.target_location
            },
            id: request.request_id
        }));
        await(grp.reconfig_applied());
        await(grp.get_port_responses[1].has_port_response());
        action
            let response <- grp.get_port_responses[1].get_port_response();
        endaction
        i <= 0;
        while (i < 16) seq
            action
                StopToken st = (i == 15) ? 4 : ((i == 7) ? 1 : 0);
                sources[1].fifof.enq(pack(ChannelMessage {
                    body: tagged Tag_Data tuple3(tagged Tag_Tile extend(pack(i)), st, 2),
                    id: data_id
                }));
                i <= i + 1;
            endaction
        endseq
        sources[1].fifof.enq(pack(ChannelMessage { body: tagged Tag_EndToken, id: data_id }));
        await(grp.public_output_handshakes[1].has_next_request_to_scheduler());
        action
            let out_request <- grp.public_output_handshakes[1].get_next_request_to_scheduler();
            Bool is_expected_request = False;
            if (out_request matches tagged Tag_Request .r)
                is_expected_request = r.request_id == GlobalPortID { sid: sid, pid: 0 };
            if (!is_expected_request)
                test_failure_with_code(73);
        endaction
        test_success();
    endseq);
endmodule

endpackage
