typedef enum {
    Active,  // Is computing something.
    Idle,    // No inputs available. 
    Blocked  // Could compute, but can't enqueue outputs. 
} NodeState deriving (Bits, Eq, FShow);