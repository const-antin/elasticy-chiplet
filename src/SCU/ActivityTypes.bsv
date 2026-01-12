import Parameters::*;

typedef union tagged {
    void Tag_Active;  // Is computing something.
    void Tag_Idle;    // No inputs available. 
    Bit#(NUM_PORTS) Tag_Blocked;  // Could compute, but cant enqueue outputs. 
} NodeState deriving (Bits, Eq, FShow);