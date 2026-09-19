package NodeProtocolHarness;
import Vector::*;
import RWire::*;
import Parameters::*;
import Types::*;
import InterconnectTypes::*;
import Reconfigurable_Any::*;
import ModernHeteroSystemImports::*;

// Focused real Bluesim/BDPI transport test, without synthesizing a whole chiplet.
// It uses production payload/geometry types and the same fixed ABI declarations.
import "BDPI" function ActionValue#(Bit#(2112)) node_begin(Bit#(32) dw, Bit#(32) cw, Bit#(32) w, Bit#(32) h);
import "BDPI" function ActionValue#(Bit#(1086)) node_input(Bit#(32) lane);
import "BDPI" function Action node_output(Bit#(32) lane, Bit#(1086) data);
import "BDPI" function ActionValue#(Bit#(8192)) node_config();
import "BDPI" function ActionValue#(Bit#(64)) node_location();
import "BDPI" function ActionValue#(Bit#(64)) node_corner();
import "BDPI" function Action node_end(Bit#(64) cycle, Bit#(32) status, Bit#(1024) rx, Bit#(1024) tx);

(* synthesize *)
module mkNodeProtocolHarness(Empty);
    Integer nlanes=4*(valueOf(HETERO_IC_WIDTH)+valueOf(HETERO_IC_HEIGHT));
    if(valueOf(SizeOf#(VCDataFlit)) > 1086 || valueOf(SizeOf#(AnyGroupConfig)) > 8192)
        error("GRID_N-dependent packed ABI mismatch");
    RWire#(Bit#(2112)) frame <- mkRWire;
    Reg#(Bit#(64)) cycle <- mkReg(0);
    Vector#(TMul#(4,TAdd#(HETERO_IC_WIDTH,HETERO_IC_HEIGHT)),PulseWire) transfers <- replicateM(mkPulseWire);
    PulseWire located <- mkPulseWire;
    PulseWire configured <- mkPulseWire;
    rule begin_cycle;
        let command <- node_begin(34,256,fromInteger(valueOf(HETERO_IC_WIDTH)),fromInteger(valueOf(HETERO_IC_HEIGHT)));
        frame.wset(command);
    endrule
    Bit#(2112) command=fromMaybe(0,frame.wget);
    rule location_frame(isValid(frame.wget) && command[31:0]==4);
        let xy <- node_location;
        let corner <- node_corner;
        if(xy != {32'd10,32'd9} || corner != {32'd4,32'd3}) begin
            $display("FAIL node origin/corner protocol mismatch"); $finish(1);
        end
        located.send;
    endrule
    rule config_frame(isValid(frame.wget) && command[31:0]==1);
        let cfg <- node_config;
        configured.send;
    endrule
    for(Integer i=0;i<nlanes;i=i+1) begin
        rule echo(isValid(frame.wget) && command[64+i]==1 && command[1088+i]==1);
            let value <- node_input(fromInteger(i));
            node_output(fromInteger(i),value);
            transfers[i].send;
        endrule
    end
    rule end_cycle(isValid(frame.wget));
        Bit#(1024) mask=0;
        for(Integer i=0;i<nlanes;i=i+1) mask[i]=pack(transfers[i]);
        Bit#(32) status=1;
        if(located)status=32;
        if(configured)status=9;
        if(command[31:0]==2)status=17;
        node_end(cycle,status,mask,mask);
        cycle <= cycle+1;
    endrule
endmodule
endpackage
