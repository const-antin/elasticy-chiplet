import Types::*;
import HandshakeTypes::*;
import HandshakeInput::*;
import HandshakeOutput::*;
import Parameters::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Connectable::*;
import CommitToFIFO::*;
import TestBase::*;

module mkHandshakeTest(Test);

    // Minimal smoke test to ensure the NewHandshake interfaces build and
    // the simulation terminates (so auto_tests doesn't time out).
    Location src_loc = Location { x: 0, y: 0 };
    OutputHandshake_IFC source <- mkOutputHandshake(src_loc);

    FIFOFToSendCommit#(Tuple2#(DataWithVTarget, Bool)) in_send <- mkFIFOFToSendCommit;
    mkConnection(in_send.send, source.rcv);

    RecvCommitToFIFOF#(DataWithPTarget) out_recv <- mkRecvCommitToFIFOF;
    mkConnection(source.snd, out_recv.recv);

    FIFOF#(ChannelMessageBits) sink_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) sink_out <- mkFIFOF;
    InputHandshake_IFC sink <- mkInputHandshake(sink_in, sink_out, Location { x: 1, y: 1 });

    GlobalPortID tid = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 };

    mkAutoFSM(
        seq
            source.reconfigure(tagged Valid tid);
            sink.reconfigure(tid);
            repeat(5) noAction();
            test_success();
        endseq
    );
endmodule 