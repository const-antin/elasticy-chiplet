package SchedulerImport;

import Types::*;
import Parameters::*;
import Vector::*;
import ModernHeteroSystemImports::*;

// ================================================================
// Coordinate vector builders (programmatic, derived from GRID_N)
// ================================================================

function Vector#(NUM_IO, Tuple2#(XLoc, YLoc)) ioCoordVec();
    Vector#(NUM_IO, Tuple2#(XLoc, YLoc)) v = ?;
    Integer n = valueOf(GRID_N);
    for (Integer i = 0; i < n; i = i + 1) begin
        v[i]       = tuple2(fromInteger(2*i+1), 0);
        v[n+i]     = tuple2(0, fromInteger(2*i+1));
        v[2*n+i]   = tuple2(fromInteger(2*i+1), fromInteger(2*n+1));
    end
    return v;
endfunction

function Vector#(NUM_CU, Tuple2#(XLoc, YLoc)) cuCoordVec();
    Vector#(NUM_CU, Tuple2#(XLoc, YLoc)) v = ?;
    Integer n = valueOf(GRID_N);
    for (Integer row = 0; row < n; row = row + 1)
        for (Integer col = 0; col < n; col = col + 1)
            v[row * n + col] = tuple2(fromInteger(2*col+2), fromInteger(2*row+2));
    return v;
endfunction

function Vector#(NUM_MU, Tuple2#(XLoc, YLoc)) muCoordVec();
    Vector#(NUM_MU, Tuple2#(XLoc, YLoc)) v = ?;
    Integer n = valueOf(GRID_N);
    for (Integer row = 0; row < n; row = row + 1)
        for (Integer col = 0; col < n; col = col + 1)
            v[row * n + col] = tuple2(fromInteger(2*col+1), fromInteger(2*row+2));
    return v;
endfunction

function Vector#(NUM_MMU, Tuple2#(XLoc, YLoc)) mmuCoordVec();
    Vector#(NUM_MMU, Tuple2#(XLoc, YLoc)) v = ?;
    Integer n = valueOf(GRID_N);
    for (Integer row = 0; row < n; row = row + 1)
        for (Integer col = 0; col < n; col = col + 1)
            v[row * n + col] = tuple2(fromInteger(2*col+1), fromInteger(2*row+1));
    return v;
endfunction

function Vector#(NUM_PMU, Tuple2#(XLoc, YLoc)) pmuCoordVec();
    Vector#(NUM_PMU, Tuple2#(XLoc, YLoc)) v = ?;
    Integer n = valueOf(GRID_N);
    for (Integer row = 0; row < n; row = row + 1)
        for (Integer col = 0; col < n; col = col + 1)
            v[row * n + col] = tuple2(fromInteger(2*col+2), fromInteger(2*row+1));
    for (Integer col = 0; col < n; col = col + 1)
        v[n * n + col] = tuple2(fromInteger(2*col+2), fromInteger(2*n+1));
    return v;
endfunction

endpackage
