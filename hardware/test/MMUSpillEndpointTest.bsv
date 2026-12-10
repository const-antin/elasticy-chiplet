package MMUSpillEndpointTest;
import Vector::*;
import Types::*;
import Parameters::*;
import Reconfigurable_Any::*;
import PMUTypes::*;
import Configs::*;
import PMUSpillPort::*;
import GetPut::*;
import StmtFSM::*;
import Reconfigurable_MATMUL_2BUF_1BUF::*;

// Focused endpoint protocol test. Each embedded buffer lends a physical page
// through its exported BFS ports and receives the corresponding deallocation.
// Large-stream replay and shared-credit fallback require the system workload.
(* synthesize *)
module mkMMUSpillEndpointTest(Empty);
    Vector#(3, Location) locations = newVector;
    locations[0] = Location { x: 1, y: 1 };
    locations[1] = Location { x: 2, y: 1 };
    locations[2] = Location { x: 3, y: 1 };
    let mmu <- mkReconfigurableMATMUL_2BUF_1BUF_WithNeighbors(
        Location { x: 0, y: 0 }, locations, replicate(0));
    Reg#(Bool) configuration_seen <- mkReg(False);
    rule capture_configuration(mmu.reconfig_applied());
        configuration_seen <= True;
        $display("ENDPOINT_CONFIG_APPLIED");
    endrule
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Vector#(3, Reg#(VPReference)) loans <- replicateM(mkRegU);
    rule tick;
        if (cycles == 0) $display("ENDPOINT_FIRST_CYCLE");
        cycles <= cycles + 1;
    endrule
    rule watchdog(cycles > 20000); $fatal(1, "FAIL embedded spill endpoint timeout"); endrule
    rule credits;
        for (Integer i = 0; i < 3; i = i + 1) begin
            mmu.spill_ports[i].offchip_read_credit_grant(True);
            mmu.spill_ports[i].offchip_write_credit_grant(True);
        end
    endrule
    function Stmt lend_and_return(Integer i);
        return seq
            mmu.spill_ports[i].bfs_in_req_space[0].put(pack(msgReqSpace(0, 0)));
            action
                let bits <- mmu.spill_ports[i].bfs_out_rsp_space[0].get;
                PMURspSpaceMsg response = unpack(bits);
                if (response.body matches tagged Valid .space) begin
                    if (space.loc.x != fromInteger(i + 1)
                        || space.loc.y != 1)
                        $fatal(1, "FAIL embedded endpoint %0d loan coordinates", i);
                    loans[i] <= space.loc;
                end else $fatal(1, "FAIL embedded endpoint %0d denied idle loan", i);
            endaction
            mmu.spill_ports[i].bfs_in_dealloc[0].put(pack(msgDealloc(0, 0, loans[i], loans[i].x, loans[i].y)));
        endseq;
    endfunction
    mkAutoFSM(seq
        action
            ReconfigurableMATMUL_2BUF_1BUF_Config cfg = unpack(0);
            cfg.id = StreamID { id: 7, compute_type: ComputeType_MMU };
            cfg.ready = True;
            cfg.placement = tagged Valid Location { x: 0, y: 0 };
            mmu.write_config(cfg, True);
        endaction
        mmu.start();
        await(configuration_seen);
        delay(1000);
        lend_and_return(0);
        lend_and_return(1);
        lend_and_return(2);
        delay(100);
        action
            for (Integer i = 0; i < 3; i = i + 1) mmu.spill_ports[i].print_pmu_stats();
            $display("PASS embedded MMU three endpoint loan/return forwarding");
            $finish(0);
        endaction
    endseq);
endmodule
endpackage
