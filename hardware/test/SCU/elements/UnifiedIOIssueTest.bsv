import IOPrefetchIssue::*;
import AddressStream::*;
import Configs::*;
import Types::*;
import Parameters::*;
import Vector::*;
import GetPut::*;
import FIFOF::*;
import StmtFSM::*;
(* synthesize *)
module mkUnifiedIOIssueTest(Empty);
    let io <- mkIOPrefetchIssue;
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) issued <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) previous <- mkReg(0);
    Reg#(UInt#(32)) responses <- mkReg(0);
    Reg#(UInt#(4)) tokens <- mkReg(0);
    Reg#(UInt#(4)) ends <- mkReg(0);
    Reg#(UInt#(4)) contexts <- mkReg(0);
    Reg#(Bool) started <- mkReg(False);
    Reg#(UInt#(3)) mode <- mkReg(1);
    FIFOF#(Tuple2#(UInt#(64),UInt#(32))) memory <- mkSizedFIFOF(256);
    StreamID sid=StreamID{id:0,compute_type:ComputeType_IO};
    function UInt#(64) expected(UInt#(32) n);
        UInt#(32) offset=n;
        if(mode==2) offset=n%900;
        if(mode==4) offset=n+900;
        return n<3600 ? 4096+zeroExtend(offset)*8 : 100000+zeroExtend(n-3600)*8;
    endfunction
    rule tick;
        cycle<=cycle+1;
        if(cycle==10000) $fatal(1,"unified IO timeout");
    endrule
    rule grant;
        io.read_grant(True,0);io.storage_space(1024);
    endrule
    rule triggers(started && tokens<5 && io.trigger_owner==tagged Valid sid);
        ChannelMessage m=ChannelMessage{id:GlobalPortID{sid:sid,pid:0},body:tagged Tag_EndToken};
        if(tokens<4) m.body=tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(tokens)),tokens==3 ? 1 : 0,0);
        io.triggers[0].put(pack(m));
        if(mode>=4) begin
            m.id.pid=1;
            if(tokens<4) m.body=tagged Tag_Data tuple3(tagged Tag_Tile 2,tokens==3 ? 1 : 0,0);
            io.triggers[1].put(pack(m));
        end
        tokens<=tokens+1;
    endrule
    rule request;
        let req<-io.request.get;
        if(req.address!=expected(issued) || req.write) $fatal(1,"bad indexed address n=%0d got=%0d",issued,req.address);
        if(issued>0 && issued%900!=0 && issued!=3600 && cycle!=previous+1) $fatal(1,"not II=1 inside block n=%0d gap=%0d",issued,cycle-previous);
        memory.enq(tuple2(req.address,cycle+80));issued<=issued+1;previous<=cycle;
    endrule
    rule respond(tpl_2(memory.first)<=cycle);
        io.response.put(zeroExtend(pack(tpl_1(memory.first))));memory.deq;responses<=responses+1;
    endrule
    rule take_context;
        let d<-io.store_context.get;
        if(d.sid.id!=zeroExtend(contexts)) $fatal(1,"bad context");contexts<=contexts+1;
    endrule
    rule consume;
        let raw<-io.output_stream.get;ChannelMessage m=unpack(raw);
        if(m.id.sid.id!=zeroExtend(ends)) $fatal(1,"bad output sid");
        case(m.body) matches
            tagged Tag_Data {.d,.st,.lt}: begin
                if(d!=tagged Tag_Tile zeroExtend(pack(expected(received)))) $fatal(1,"bad payload");
                StopToken want=(received<3600 ? ((received%900==899) ? (received==3599 ? 2 : 1) : 0) : (received==3663 ? 1 : 0));
                TileSt wantLt=0;
                if(received<3600) begin
                    if(mode==0) want=received==3599 ? 1 : 0;
                    if(mode==3 || mode==4) want=received%900==899 ? 1 : 0;
                    if(mode==5) begin
                        want=received%450==449 ? (received%900==899 ? (received==3599 ? 3 : 2) : 1) : 0;
                        wantLt=received%900>=450 ? 1 : 0;
                    end
                end
                if(st!=want || lt!=wantLt) $fatal(1,"bad stop n=%0d st=%0d want=%0d",received,st,want);
                received<=received+1;
            end
            tagged Tag_EndToken: begin
                if(received!=(ends==0 ? 3600 : 3664)) $fatal(1,"early End");ends<=ends+1;
            end
            default: $fatal(1,"bad message");
        endcase
    endrule
    rule finish(io.done && ends==2);
        if(issued!=3664 || received!=3664 || responses!=3664 || contexts!=2) $fatal(1,"count mismatch");
        $display("PASS UNIFIED_IO mode=%0d primary=3600 successor=64 response_latency=80 II=1 cycles=%0d",mode,cycle);$finish(0);
    endrule
    Stmt init=seq
        action
            let selfMode<-$test$plusargs("self");let pulse<-$test$plusargs("pulse");
            let address<-$test$plusargs("address");let kvlast<-$test$plusargs("kv-last");let kvfull<-$test$plusargs("kv-full");
            mode<=selfMode ? 0 : (pulse ? 2 : (address ? 3 : (kvlast ? 4 : (kvfull ? 5 : 1))));
        endaction
        action
            let c=defaultAddressStreamCfg();c.base=4096;c.bits_per_beat=64;c.shape[7]=900;c.stride[7]=8;
            c.start=tagged IndexedPulse {input_idx:0,scale:7200,trigger_rank:0};
            if(mode==0) begin c.start=tagged Self;c.shape[7]=3600;end
            if(mode==2) c.start=tagged Pulse{input_idx:0,trigger_rank:0};
            if(mode==3) c.start=tagged Address{input_idx:0,scale:7200};
            if(mode>=4) begin
                if(mode==5) c.shape[7]=450;
                c.start=tagged IndexedRange{idx_in_idx:0,len_in_idx:1,row_stride:7200,position_stride:mode==4 ? 7200 : 3600,last_only:mode==4,trigger_rank:0};
            end
            io.write_config(PrefetchDescriptor{order:0,stream:c,sid:sid,phase:0,quota:1024});
        endaction
        action
            let c=defaultAddressStreamCfg();c.base=100000;c.bits_per_beat=64;c.shape[7]=64;c.stride[7]=8;
            io.write_config(PrefetchDescriptor{order:1,stream:c,sid:StreamID{id:1,compute_type:ComputeType_IO},phase:0,quota:1024});
        endaction
        action io.start;started<=True;endaction
        await(False);
    endseq;
    mkAutoFSM(init);
endmodule
