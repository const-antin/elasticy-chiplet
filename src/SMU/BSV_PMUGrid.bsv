package BSV_PMUGrid;

import Vector::*;
import GetPut::*;
import Connectable::*;
import Parameters::*;
import PMUTypes::*;
import BSV_PMU::*;

interface BSV_PMUGrid_IFC;
    interface Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, BSV_PMU_IFC)) pmus;
endinterface

module mkBSV_PMUGrid(BSV_PMUGrid_IFC);
    // Instantiate PMU array with correct coordinates and neighbor presence
    Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, BSV_PMU_IFC)) pmu_array;
    for (Integer y = 0; y < valueOf(NUM_PMUS_Y); y = y + 1)
        for (Integer x = 0; x < valueOf(NUM_PMUS_X); x = x + 1) begin
            Vector#(NUM_DIRS, Bool) nb;
            nb[pack(DIR_N)] = (y + 1 < valueOf(NUM_PMUS_Y));
            nb[pack(DIR_S)] = (y > 0);
            nb[pack(DIR_E)] = (x + 1 < valueOf(NUM_PMUS_X));
            nb[pack(DIR_W)] = (x > 0);
            pmu_array[y][x] <- mkBSV_PMU(fromInteger(x), fromInteger(y), nb);
        end

    // Wire all 5 neighbor channels with mkConnection
    for (Integer y = 0; y < valueOf(NUM_PMUS_Y); y = y + 1)
        for (Integer x = 0; x < valueOf(NUM_PMUS_X); x = x + 1) begin
            // East neighbor (x+1, y)
            if (x + 1 < valueOf(NUM_PMUS_X)) begin
                let ei = pack(DIR_E);
                let wi = pack(DIR_W);
                mkConnection(pmu_array[y][x].out_req_space[ei],     pmu_array[y][x+1].in_req_space[wi]);
                mkConnection(pmu_array[y][x].out_rsp_space[ei],     pmu_array[y][x+1].in_rsp_space[wi]);
                mkConnection(pmu_array[y][x].out_dealloc[ei],       pmu_array[y][x+1].in_dealloc[wi]);
                mkConnection(pmu_array[y][x].out_upd[ei],           pmu_array[y][x+1].in_upd[wi]);
                mkConnection(pmu_array[y][x].out_req_data[ei],      pmu_array[y][x+1].in_req_data[wi]);
                mkConnection(pmu_array[y][x+1].out_req_space[wi],   pmu_array[y][x].in_req_space[ei]);
                mkConnection(pmu_array[y][x+1].out_rsp_space[wi],   pmu_array[y][x].in_rsp_space[ei]);
                mkConnection(pmu_array[y][x+1].out_dealloc[wi],     pmu_array[y][x].in_dealloc[ei]);
                mkConnection(pmu_array[y][x+1].out_upd[wi],         pmu_array[y][x].in_upd[ei]);
                mkConnection(pmu_array[y][x+1].out_req_data[wi],    pmu_array[y][x].in_req_data[ei]);
            end

            // North neighbor (x, y+1)
            if (y + 1 < valueOf(NUM_PMUS_Y)) begin
                let ni = pack(DIR_N);
                let si = pack(DIR_S);
                mkConnection(pmu_array[y][x].out_req_space[ni],     pmu_array[y+1][x].in_req_space[si]);
                mkConnection(pmu_array[y][x].out_rsp_space[ni],     pmu_array[y+1][x].in_rsp_space[si]);
                mkConnection(pmu_array[y][x].out_dealloc[ni],       pmu_array[y+1][x].in_dealloc[si]);
                mkConnection(pmu_array[y][x].out_upd[ni],           pmu_array[y+1][x].in_upd[si]);
                mkConnection(pmu_array[y][x].out_req_data[ni],      pmu_array[y+1][x].in_req_data[si]);
                mkConnection(pmu_array[y+1][x].out_req_space[si],   pmu_array[y][x].in_req_space[ni]);
                mkConnection(pmu_array[y+1][x].out_rsp_space[si],   pmu_array[y][x].in_rsp_space[ni]);
                mkConnection(pmu_array[y+1][x].out_dealloc[si],     pmu_array[y][x].in_dealloc[ni]);
                mkConnection(pmu_array[y+1][x].out_upd[si],         pmu_array[y][x].in_upd[ni]);
                mkConnection(pmu_array[y+1][x].out_req_data[si],    pmu_array[y][x].in_req_data[ni]);
            end
        end

    interface pmus = pmu_array;
endmodule

endpackage
