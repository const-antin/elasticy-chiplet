import Types::*;
import Configs::*;
import Parameters::*;
import GemmNode::*;
import StmtFSM::*;
import CommitIfc::*;
(* synthesize *)
module mkGemmWeightStarvationTest(Empty);
    function Tile prod(Tile a,Tile b);
        Bit#(64) x=truncate(a); Bit#(64) y=truncate(b);
        return zeroExtend(x*y);
    endfunction
    function Tile add(Tile a,Tile b); return a+b; endfunction
    let g <- mkGemmNode(prod,add,0);
    Reg#(UInt#(32)) cc<-mkReg(0);
    Reg#(UInt#(32)) ai<-mkReg(0);
    Reg#(UInt#(32)) bi<-mkReg(0);
    Reg#(UInt#(32)) ci<-mkReg(0);
    Reg#(UInt#(32)) yi<-mkReg(0);
    Reg#(UInt#(32)) bp<-mkReg(0);
    Reg#(UInt#(32)) ap<-mkReg(0);
    Reg#(UInt#(8)) sz<-mkReg(1);
    Reg#(UInt#(8)) nwl<-mkReg(1);
    Reg#(Bool) cascade<-mkReg(False);
    Reg#(Bool) started<-mkReg(False);
    Reg#(Bool) ae<-mkReg(False);Reg#(Bool) be<-mkReg(False);Reg#(Bool) ce<-mkReg(False);
    Reg#(Bool) ao<-mkReg(False);Reg#(Bool) bo<-mkReg(False);Reg#(Bool) co<-mkReg(False);
    function ChannelMessageBits msg(UInt#(32) index,Bool isEnd,Tile value);
        return pack(ChannelMessage{body:isEnd ? tagged Tag_EndToken : tagged Tag_Data tuple3(tagged Tag_Tile value,0,0),id:GlobalPortID{sid:StreamID{id:0,compute_type:ComputeType_MMU},pid:0}});
    endfunction
    rule tick;cc<=cc+1;if(cc>10000)$fatal(1,"starvation timeout");endrule
    rule drive_a(started && !ae);g.recv_a.datain(msg(ai,ai==96,zeroExtend(pack(ai+1))));endrule
    rule take_a(started && g.recv_a.accept);if(ai==96)ae<=True;else ai<=ai+1;endrule
    // Slow and bursty weights deliberately cross empty-queue boundaries.
    rule drive_b(started && !be && (cc%7<3 || cc%11==0));
        UInt#(32) nw=96/zeroExtend(sz)*zeroExtend(nwl);
        g.recv_b.datain(msg(bi,bi==nw,zeroExtend(pack(bi+100))));
    endrule
    rule take_b(started && g.recv_b.accept);
        UInt#(32) nw=96/zeroExtend(sz)*zeroExtend(nwl);
        if(bi==nw)be<=True;else bi<=bi+1;
    endrule
    rule drive_c(started && cascade && !ce);g.recv_c.datain(msg(ci,ci==96,7));endrule
    rule take_c(started && cascade && g.recv_c.accept);if(ci==96)ce<=True;else ci<=ci+1;endrule
    rule out_a(g.send_a.dataout matches tagged Valid .raw &&& cc%5!=0);
        ChannelMessage cm=unpack(raw);
        if(cm.body matches tagged Tag_EndToken)begin if(ao)$fatal(1,"duplicate A end");ao<=True;end
        else begin if(cm.body matches tagged Tag_Data .d &&& tpl_1(d) matches tagged Tag_Tile .v) if(v!=zeroExtend(pack(ap+1)))$fatal(1,"bad A"); ap<=ap+1;end
        g.send_a.ack;
    endrule
    rule out_b(g.send_b.dataout matches tagged Valid .raw &&& cc%5!=1);
        ChannelMessage cm=unpack(raw);
        if(cm.body matches tagged Tag_EndToken)begin if(bo)$fatal(1,"duplicate B end");bo<=True;end
        else begin
            UInt#(32) expected=(bp/(zeroExtend(nwl)-1))*zeroExtend(nwl)+bp%(zeroExtend(nwl)-1)+100;
            if(cm.body matches tagged Tag_Data .d &&& tpl_1(d) matches tagged Tag_Tile .v) if(v!=zeroExtend(pack(expected)))$fatal(1,"bad B passthrough");
            bp<=bp+1;
        end
        g.send_b.ack;
    endrule
    rule out_c(g.send_c.dataout matches tagged Valid .raw &&& cc%5!=2);
        ChannelMessage cm=unpack(raw);
        if(cm.body matches tagged Tag_EndToken)begin if(co)$fatal(1,"duplicate C end");co<=True;end
        else begin
            UInt#(64) weight=zeroExtend(yi/zeroExtend(sz))*zeroExtend(nwl)+zeroExtend(nwl)-1+100;
            UInt#(64) expected=zeroExtend(yi+1)*weight+(cascade ? 7 : 0);
            if(cm.body matches tagged Tag_Data .d &&& tpl_1(d) matches tagged Tag_Tile .v)
                if(v!=zeroExtend(pack(expected)))$fatal(1,"wrong weight reuse at output=%0d got=%0h expected=%0h",yi,v,expected);
            yi<=yi+1;
        end
        g.send_c.ack;
    endrule
    mkAutoFSM(seq
        action
            let a<-$test$plusargs("size3");sz<=a ? 3 : 1;
            let b<-$test$plusargs("nwl4");nwl<=b ? 4 : 1;
            let c<-$test$plusargs("cascade");cascade<=c;
        endaction
        g.set_new_config_raw(tagged Valid GemmNodeConfig{a_input_idx:0,b_input_idx:1,c_input_idx:2,a_output_idx:0,b_output_idx:1,c_output_idx:2,num_weight_loads:nwl,size:sz,is_left:!cascade,is_top:!cascade});
        action started<=True;endaction
        await(ao && bo && co && ae && be && (!cascade || ce));
        action
            if(yi!=96 || ai!=96 || bi!=96/zeroExtend(sz)*zeroExtend(nwl) || bp!=96/zeroExtend(sz)*(zeroExtend(nwl)-1) || ap!=(cascade ? 96 : 0))$fatal(1,"incorrect coverage");
            $display("PASS WEIGHT_STARVATION size=%0d nwl=%0d cascade=%0d outputs=%0d",sz,nwl,cascade,yi);$finish(0);
        endaction
    endseq);
endmodule
