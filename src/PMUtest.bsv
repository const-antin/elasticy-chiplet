import Vector::*;
import PMU::*;
import Parameters::*;
import CPMUGrid::*;

module mkEmpty (Empty);
    Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, PMU_IFC)) pmus <- mkCPMUGrid;
endmodule 