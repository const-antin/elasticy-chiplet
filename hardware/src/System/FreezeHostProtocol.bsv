package FreezeHostProtocol;
import Reconfigurable_Any::*;
typedef union tagged {
    AnyGroupConfig Configure;
    void Start;
    Bit#(16) Reject;
} FreezeHostCommand deriving(Bits,Eq,FShow);
endpackage
