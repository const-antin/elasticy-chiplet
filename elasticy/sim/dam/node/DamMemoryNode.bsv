package DamMemoryNode;
import Vector::*;
import GetPut::*;
import RWire::*;
import Parameters::*;
import AddressStream::*;
import AddressStreamFile::*;
import DamValueLane::*;
import DamNodeProtocol::*;

// Exactly one instance per logical chiplet. Requests from all lower models
// retain their original chiplet-wide IO reader index and ordering.
`ifndef DAM_MEMORY_CLIENTS
`define DAM_MEMORY_CLIENTS 18
`endif
typedef `DAM_MEMORY_CLIENTS MemoryClients;
(* synthesize *)
module mkDamMemoryNode(Empty);
    RWire#(Bit#(2112)) frame <- mkRWire;
    Reg#(Bit#(64)) cycle <- mkReg(0);
    Reg#(Bool) located <- mkReg(False);
    Reg#(Bool) running <- mkReg(False);
    Reg#(Bit#(32)) chiplet <- mkReg(0);
    PulseWire config_ack <- mkPulseWire;
    PulseWire start_ack <- mkPulseWire;
    PulseWire location_ack <- mkPulseWire;
    PulseWire stats_ack <- mkPulseWire;
    RWire#(Bit#(32)) snapshot <- mkRWire;
    Vector#(MemoryClients,DamValueInput#(AddressRequest)) incoming=newVector;
    Vector#(MemoryClients,DamValueOutput#(Tile)) outgoing=newVector;
    Vector#(MemoryClients,Get#(AddressRequest)) requests=newVector;
    Vector#(MemoryClients,Put#(Tile)) responses=newVector;
    for(Integer r=0;r<valueOf(MemoryClients);r=r+1) begin
        incoming[r] <- mkDamValueInput(20+2*r,frame);
        outgoing[r] <- mkDamValueOutput(20+2*r+1,frame);
        requests[r]=incoming[r].value;responses[r]=outgoing[r].value;
    end
    Vector#(MemoryClients,AddressStreamFile) endpoints = newVector;
    for (Integer i=0; i<valueOf(MemoryClients); i=i+1)
        endpoints[i] <- mkAddressStreamFileImpl(True, requests[i], responses[i]);
    rule begin_cycle;
        let command <- damComposedBegin(1,1,0,0,2*valueOf(MemoryClients));
        frame.wset(command);
    endrule
    Bit#(8) opcode=truncate(fromMaybe(0,frame.wget));
    rule location(isValid(frame.wget) && opcode==4 && !located);
        let xy <- node_location;
        chiplet <= (xy[63:32]/fromInteger(`HYBRID_LOCAL_HEIGHT))*fromInteger(valueOf(CHIPS_X))
                   +xy[31:0]/fromInteger(`HYBRID_LOCAL_WIDTH+1);
        located<=True;location_ack.send;
    endrule
    rule configure(isValid(frame.wget) && opcode==1 && located);
        // The service owns no program operators; configuration is broadcast.
        config_ack.send;
    endrule
    rule start(isValid(frame.wget) && opcode==2 && located && !running);
        for (Integer i=0; i<valueOf(MemoryClients); i=i+1) endpoints[i].configure(tagged Invalid);
        running<=True;start_ack.send;
    endrule
    rule stats(isValid(frame.wget) && opcode==5 && running);
        running<=False;stats_ack.send;
    endrule
    rule status_snapshot;
        Bit#(32) status=0;status[0]=pack(located);
        Bool idle = True;
        for (Integer i=0; i<valueOf(MemoryClients); i=i+1) idle = idle && endpoints[i].idle;
        status[1]=pack(idle);status[2]=pack(!idle);
        snapshot.wset(status);
    endrule
    rule end_cycle(isValid(frame.wget) && isValid(snapshot.wget));
        Bit#(1024) rx=0;Bit#(1024) tx=0;
        for(Integer r=0;r<valueOf(MemoryClients);r=r+1) begin
            rx[20+2*r]=pack(incoming[r].accepted);
            tx[20+2*r+1]=pack(outgoing[r].sent);
        end
        Bit#(32) status=fromMaybe(0,snapshot.wget);
        status[3]=pack(config_ack);status[4]=pack(start_ack);
        status[5]=pack(location_ack);status[6]=pack(stats_ack);
        if(rx!=0 || tx!=0) status[2]=1;
        node_end(cycle,status,rx,tx);cycle<=cycle+1;
    endrule
endmodule
endpackage
