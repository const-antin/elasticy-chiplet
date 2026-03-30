import Parameters::*;

typedef enum {RUNNING, FINISHED} ActivityType deriving (Bits, Eq, FShow);
typedef ActivityType NodeState;