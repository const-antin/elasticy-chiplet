package Reconfigurable_META_CHAIN_3_Top;

import Reconfigurable_META_CHAIN_3::*;
import ActivityTypes::*;

// Top-level wrapper around mkReconfigurableMETA_CHAIN_3.
// Use mkReconfigurableMETA_CHAIN_3_Top as the synthesis root.

(* synthesize *)
module mkReconfigurableMETA_CHAIN_3_Top(ReconfigurableMETA_CHAIN_3);
    let chain <- mkReconfigurableMETA_CHAIN_3;

    // Forward all methods explicitly
    method Action reconfigure(ReconfigurableMETA_CHAIN_3_Config cfg);
        chain.reconfigure(cfg);
    endmethod

    interface recvs = chain.recvs;
    interface sends = chain.sends;
    method NodeState get_activity();
        return chain.get_activity();
    endmethod

    interface topreempt = chain.topreempt;
    interface preempt_request = chain.preempt_request;
    interface frompreempt = chain.frompreempt;
    interface unblock_token_out = chain.unblock_token_out;

    method Bool force_live_out();
        return chain.force_live_out();
    endmethod
endmodule

endpackage
