package TopKRoutingTest;
import Parameters::*;
import Vector::*;
import MetaInstructions::*;
import MetaControlTypes::*;
import MetaComplexControl::*;
module mkTopKRoutingTest(Empty);
    rule test;
        if(metaComplexFirstBit(256'b1<<255)!=255 || metaComplexFirstBit((256'b1<<255)|(256'b1<<128))!=128) $fatal(1,"Wide priority encoder");
        GlobalPortID id=GlobalPortID {sid:StreamID {id:7,compute_type:ComputeType_MU},pid:0};
        MetaHeader absent=MetaHeader {valid:False,data_token:False,end_token:False,tile_payload:False,st:0,tst:0,low:0,selector:0,id:id};
        MetaHeader dataHeader=absent;
        dataHeader.valid=True;dataHeader.data_token=True;dataHeader.tile_payload=True;dataHeader.st=1;
        Vector#(NUM_PORTS,MetaHeader) h=replicate(absent);
        h[0]=dataHeader;h[0].selector=(256'b1<<128)|(256'b1<<255);h[0].st=2;
        h[1]=dataHeader;h[2]=dataHeader;
        MetaInstruction c=defaultMetaInstruction;
        c.flow=MetaGather;c.rank=1;c.parameters[0]=128;c.parameters[1]=255;c.parameters[2]=2;c.parameters[3]=192;
        MetaDecision a=metaComplexControl(c,initialMetaState(id),h);
        if(!a.valid || a.results[0].input_port!=1 || a.results[0].st!=1 || a.next_state.mask!=(256'b1<<255)) $fatal(1,"Wide gather first expert");
        h[0]=absent;
        MetaDecision b=metaComplexControl(c,a.next_state,h);
        if(!b.valid || b.results[0].input_port!=2 || b.results[0].st!=3 || b.next_state.mask!=0) $fatal(1,"Wide gather final expert");
        $display("TOPK_ROUTING_PASS indices 128 and 255, gather boundaries");$finish(0);
    endrule
endmodule
endpackage
