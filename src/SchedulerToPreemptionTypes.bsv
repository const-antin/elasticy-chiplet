import Parameters::*;
import Types::*;
import InterconnectTypes::*;
import HandshakeTypes::*;

typedef struct {
    GlobalPortID request_id;
    XLoc x;
    YLoc y;
} StartReading deriving (Bits, Eq, FShow);

typedef union tagged {
    StartReading Tag_StartReading; // Start reading from the target.
    RequestType Tag_Request;      // Request for a new connection (will be forwarded to unit)
    RequestType Tag_Terminate;       // Request to cancel a connection (will be forwarded to unit)
} SchedulerToPreemption deriving (Bits, Eq, FShow);

function GlobalPortID get_scheduler_to_preemption_global_port_id(SchedulerToPreemption stp);
    GlobalPortID p = ?;
    case (stp) matches 
        tagged Tag_StartReading .sr: p = sr.request_id;
        tagged Tag_Request .rq: p = rq.request_id;
        tagged Tag_Terminate .rq: p = rq.request_id;
    endcase 
    return p;
endfunction

typedef struct {
    SchedulerToPreemption stp;
    XLoc dest_x;
    YLoc dest_y;
} SchedulerToPreemptionWithDest deriving (Bits, Eq, FShow);