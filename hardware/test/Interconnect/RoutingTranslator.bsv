import FIFO::*;
import FIFOF::*;
import Vector::*;
import Types::*;
import Parameters::*;
import Operation::*;
import GetPut::*;
import Routing::*;
import StmtFSM::*;
import TestBase::*;

`include "src/Interconnect/Routing.bsv"

module mkSimpleRoutingTranslatorTest (Test);
    let request <- mkPipelineFIFOF();
    let response <- mkDReg(tagged Invalid);
    let invalidate <- mkDReg(tagged Invalid);

    let in <- mkPipelineFIFOF();

    let trans <- mkRoutingTranslator(
        request, 
        response,
        invalidate
    );

    mkConnection(trans.recv, toGet(in));

    mkAutoFSM(
        seq 
            action 
                in.enq(tuple2(ChannelMessage {
                    id: GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 2}, 
                    body: unpack(0)
                }, False));
                `DEBUG_ROUTING_DISPLAY(("Enqueued"));
            endaction 
            while (!request.notEmpty) action 
                noAction;
                `DEBUG_ROUTING_DISPLAY(("Waiting"));
            endaction
            action 
                response <= tagged Valid Entry {id: GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 2}, x: 2, y: 2};
                `DEBUG_ROUTING_DISPLAY(("Set response"));
            endaction 
            action 
                let x <- trans.get.get();
                `DEBUG_ROUTING_DISPLAY(("Translator: ", fshow(x)));
            endaction 
            action 
                invalidate <= tagged Valid StreamID {id: 1, compute_type: ComputeType_MU};
            endaction 
            repeat(500) noAction;
        endseq 
    );
endmodule

/* First: Connect a input to the translator, give no response. 
 * Then connect another input, and check if the translator issues a new request.
 */
module mkPreemptedRoutingTranslatorTest (Test);
    let request <- mkPipelineFIFOF();
    let response <- mkDReg(tagged Invalid);
    let invalidate <- mkDReg(tagged Invalid);

    let trans <- mkRoutingTranslator(
        request,
        response,
        invalidate
    );

    let data_first = tuple2(ChannelMessage {
        id: GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 2}, 
        body: unpack(0)
    }, False);

    let data_second = tuple2(ChannelMessage {
        id: GlobalPortID {sid: StreamID {id: 2, compute_type: ComputeType_MU}, pid: 2}, 
        body: unpack(0)
    }, False);

    Reg#(Bool) data_first_pred <- mkReg(False);
    Reg#(Bool) data_second_pred <- mkReg(False);

    rule put_data_first if (data_first_pred);
        trans.recv.datain(data_first);
    endrule 

    rule put_data_second if (data_second_pred);
        trans.recv.datain(data_second);
    endrule 

    rule data_second_unset if (data_second_pred && trans.recv.accept);
        data_second_pred <= False;
        `DEBUG_ROUTING_DISPLAY(("Data second unset"));
    endrule 

    mkAutoFSM(
        seq 
            action 
                `DEBUG_ROUTING_DISPLAY(("Enqueued first data"));
                data_first_pred <= True;
            endaction 
            while (!request.notEmpty) action 
                noAction;
                `DEBUG_ROUTING_DISPLAY(("Waiting for first response"));
            endaction
            action 
                request.deq;
                data_first_pred <= False;
                `DEBUG_ROUTING_DISPLAY(("Dequeued first request. "));
                `DEBUG_ROUTING_DISPLAY(("Removed data from input. Attaching different data "));
            endaction 
            action
                data_second_pred <= True;
                `DEBUG_ROUTING_DISPLAY(("Attached different data to input"));
            endaction 
            while (!request.notEmpty) action 
                `DEBUG_ROUTING_DISPLAY(("Waiting for second response"));
            endaction
            action 
                request.deq;
                `DEBUG_ROUTING_DISPLAY(("Dequeued second request"));
            endaction 
            action 
                response <= tagged Valid Entry {id: GlobalPortID {sid: StreamID {id: 2, compute_type: ComputeType_MU}, pid: 2}, x: 2, y: 2};
                `DEBUG_ROUTING_DISPLAY(("Set response"));
            endaction 
            action 
                let x <- trans.get.get();
                `DEBUG_ROUTING_DISPLAY(("Translator: ", fshow(x)));
            endaction 
            action 
                invalidate <= tagged Valid StreamID {id: 1, compute_type: ComputeType_MU};
            endaction 
            repeat(500) noAction;
        endseq 
    );
endmodule 