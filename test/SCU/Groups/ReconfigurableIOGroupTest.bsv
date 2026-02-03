import Vector::*;
import GetPut::*;
import FIFOF::*;
import FIFO::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import PreemptionTable::*;
import Operation::*;
import ConfigReg::*;
import IOHelper::*;
import SelectGenHelper::*;
import MetaDataGenHelper::*;
import Configs::*;
import Transpose_tile::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import StmtFSM::*;
import TestBase::*;
import FShow::*;
import GetPut::*;
import Connectable::*;

`include "src/SCU/Groups/Reconfigurable_IO_3META.bsv"

module mkReconfigurableIOGroupTest(Test);
    let x <- mkReconfigurableIO_3META(Location { x: 0, y: 0 });
    Vector#(4, FIFOF#(ChannelMessage)) inputs <- replicateM(mkPipelineFIFOF());
    Vector#(4, FIFOF#(DataWithPTarget)) outputs <- replicateM(mkPipelineFIFOF());
    
    for (Integer i = 0; i < 4; i = i + 1) begin
        mkConnection(inputs[i], x.recvs[i]);
        mkConnection(outputs[i], x.sends[i]);
    end

    Vector#(8, UInt#(32)) tshape = replicate(0);
    tshape[0] = 64;
    tshape[1] = 1;
    tshape[2] = 1;
    ReconfigurableIO_3META_Config cfg = ReconfigurableIO_3META_Config {
        io1: tagged Valid tagged Tag_SelectGen SelectGenCfg{
            output_idx: fromInteger(0), 
            tensor_shape: tshape, 
            file_path_id: fromInteger(0),
            id: GlobalPortID{ sid: StreamID{ id:0, compute_type: ComputeType_IO }, pid: 0 }
        },
        mu1: tagged Invalid,
        mu2: tagged Invalid,
        mu3: tagged Invalid,
        id: StreamID{ id:0, compute_type: ComputeType_IO },
        targets: replicate(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type: ComputeType_IO }, pid: 0 }),
        ready: True
    };
    Reg#(UInt#(32)) idx <- mkReg(0);

    Reg#(RequestChannel) request <- mkRegU;

    let fsm <- mkAutoFSM(
        seq
            action 
                let _ <- x.reconfigure_me(cfg, 0);
            endaction 
            action 
                for (Integer i = 0; i < 4; i = i + 1) begin
                    inputs[i].enq(ChannelMessage { body: tagged Tag_Divider, id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_IO }, pid: fromInteger(i)}, ctr: 0 });
                end
            endaction 
            action 
                let rq <- x.public_output_handshakes[0].get_next_request_to_scheduler();
                request <= rq;
            endaction 
            action 
                x.public_output_handshakes[0].put_response(tagged Tag_Response Response { request: request.Tag_Request, location: Location { x: 1, y: 0 } });
            endaction 
            while (idx < 64)
                action 
                    let x <- toGet(outputs[0]).get();
                    `DEBUG_RECONFIGURABLE_IO_3META_DISPLAY(("output: %0d", fshow(x)));
                    idx <= idx + 1;
                endaction 
            test_success();
        endseq
    );
endmodule
