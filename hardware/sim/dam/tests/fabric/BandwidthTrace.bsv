package BandwidthTrace;
import Vector::*;
import RWire::*;
import ChipletBandwidth::*;

function Bit#(4) requests(Integer which, UInt#(32) cycle);
    return case (which)
        2: cycle < 10 ? 1 : cycle < 16 ? 0 : cycle % 3 == 0 ? 15 : 5;
        4: cycle % 2 == 0 ? 5 : 10;
        5: cycle < 3 ? 0 : cycle < 7 ? 8 : cycle % 7 < 4 ? 15 : 2;
        6: 1;
        7: 3;
        default: 15;
    endcase;
endfunction
function Bit#(4) acceptances(Integer which, UInt#(32) cycle);
    return which >= 6 ? 15 : which == 2 ? (cycle >= 12 ? 15 : 0)
                      : (cycle % 11 < 4 ? 0 : (cycle % 3 == 0 ? 5 : 15));
endfunction

(* synthesize *)
module mkBandwidthTrace(Empty);
    Vector#(9, ChipletBandwidth#(4)) budgets = newVector;
    budgets[0] <- mkChipletBandwidth(1, 4, False);
    budgets[1] <- mkChipletBandwidth(2, 1, False);
    budgets[2] <- mkChipletBandwidth(1, 3, False);
    budgets[3] <- mkChipletBandwidth(0, 2, False);
    budgets[4] <- mkChipletBandwidth(0, 7, True);
    budgets[5] <- mkChipletBandwidth(2, 5, False);
    budgets[6] <- mkChipletBandwidth(16, 125, False);
    budgets[7] <- mkChipletBandwidth(16, 125, False);
    budgets[8] <- mkChipletBandwidth(16, 125, False);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    rule tick;
        cycle <= cycle + 1;
        if (cycle == 1001) $finish(0);
    endrule
    for (Integer b=0; b<9; b=b+1) begin
        Vector#(4, PulseWire) used_ports <- replicateM(mkPulseWire);
        for (Integer p=0; p<4; p=p+1) begin
            rule request_port (cycle < 1001 && requests(b, cycle)[p] == 1);
                budgets[b].ports[p].request;
            endrule
            rule consume_port (cycle < 1001 && requests(b, cycle)[p] == 1 &&
                               acceptances(b, cycle)[p] == 1 && budgets[b].ports[p].available);
                budgets[b].ports[p].take;
                used_ports[p].send;
            endrule
        end
        rule trace (cycle < 1001);
            Bit#(4) ready = 0;
            Bit#(4) used = 0;
            for (Integer p=0; p<4; p=p+1) begin
                ready[p] = pack(budgets[b].ports[p].available);
                used[p] = pack(used_ports[p]);
            end
            $display("BUDGET %0d %0d %0d %0d", cycle, b, ready, used);
        endrule
    end
endmodule
endpackage
