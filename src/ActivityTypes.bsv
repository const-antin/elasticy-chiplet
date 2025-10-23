typedef enum {
    Active,  // Is computing something.
    Idle,    // No inputs available. 
    Blocked  // Could compute, but cant enqueue outputs. 
} NodeState deriving (Bits, Eq, FShow);