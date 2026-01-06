import Parameters::*;
import Types::*;
import InterconnectTypes::*;

typedef struct {
    GlobalPortID request_id;
    XLoc x;
    YLoc y;
} StartReading deriving (Bits, Eq, FShow);

typedef union tagged {
    StartReading Tag_StartReading; // Start reading from the target.
    GlobalPortID Tag_Request;      // Request for a new connection (will be forwarded to unit)
    GlobalPortID Tag_Cancel;       // Request to cancel a connection (will be forwarded to unit)
} SchedulerToPreemption deriving (Bits, Eq, FShow);

function GlobalPortID get_scheduler_to_preemption_global_port_id(SchedulerToPreemption stp);
    GlobalPortID p = ?;
    case (stp) matches 
        tagged Tag_StartReading .sr: p = sr.request_id;
        tagged Tag_Request .rq: p = rq;
        tagged Tag_Cancel .rq: p = rq;
    endcase 
    return p;
endfunction 