package Step;
import Operation::*;
import Bufferize::*;
// import Bufferize2::*;
import PMU::*;
import Types::*;
import Vector::*;
import FShow::*;
import Debug::*;
import Parameters::*;
import List::*;
import InstantiateGrid::*;
import CPMUGrid::*;
import FIFO::*;
import GetPut::*;
import RandomReaders::*;

module mkStep(Empty);
    // Vector#(NUM_PMUS, Vector#(NUM_PMUS, PMU_IFC)) pmus <- mkPMUGrid;
    Vector#(NUM_PMUS, Vector#(NUM_PMUS, PMU_IFC)) pmus <- mkCPMUGrid;
    let _r1 = c_grid_set_pmu_rank(0, 0, 1);  // mod_5 (pmus[0][0])
    let _r2 = c_grid_set_pmu_rank(0, 1, 2);  // mod_7 (pmus[0][1])  
    let _r3 = c_grid_set_pmu_rank(0, 2, 2);  // mod_11 (pmus[0][2])
    let _r4 = c_grid_set_pmu_rank(0, 3, 1);  // mod_13 (pmus[0][3])
    let _r5 = c_grid_set_pmu_rank(1, 0, 2);  // mod_15 (pmus[1][0])
    let _r6 = c_grid_set_pmu_rank(1, 1, 2);  // mod_19 (pmus[1][1])
    let _r7 = c_grid_set_pmu_rank(2, 1, 1);  // mod_25 (pmus[2][1])
    let _r8 = c_grid_set_pmu_rank(2, 3, 2);  // mod_27 (pmus[2][3])
    let _r9 = c_grid_set_pmu_rank(3, 2, 2);  // mod_31 (pmus[3][2])
    // let mod_0_inner <- mkTileReader(2048, "gen_bsv/address_reader_0.hex");
    FIFO#(ChannelMessage) fifo0 <- mkFIFO;
    FIFO#(ChannelMessage) fifo1 <- mkFIFO;
    FIFO#(ChannelMessage) fifo2 <- mkFIFO;
    FIFO#(ChannelMessage) fifo23 <- mkFIFO;
    Empty mod_0 <- mkRandomOffChipLoad(0, Cons(2048, Nil), nil, cons(toPut(fifo0), nil));
    Empty mod_1 <- mkRandomOffChipLoad(1, Cons(2048, Nil), nil, cons(toPut(fifo1), nil));
    Empty mod_2 <- mkRandomOffChipLoad(2, Cons(2048, Nil), nil, cons(toPut(fifo2), nil));
    Empty mod_23 <- mkRandomOffChipLoad(23, Cons(2048, Nil), nil, cons(toPut(fifo23), nil));
    // let mod_0 <- mkDebugOperation(mod_0_inner, "mod_0");
    // let mod_1_inner <- mkTileReader(2048, "gen_bsv/address_reader_1.hex");
    // let mod_1 <- mkDebugOperation(mod_1_inner, "mod_1");
    // let mod_2_inner <- mkTileReader(2048, "gen_bsv/address_reader_2.hex");
    // let mod_2 <- mkDebugOperation(mod_2_inner, "mod_2");
    // let mod_23_inner <- mkTileReader(2048, "gen_bsv/address_reader_12.hex");
    // let mod_23 <- mkDebugOperation(mod_23_inner, "mod_23");
    let mod_3_inner <- mkBroadcast2();
    let mod_3 <- mkDebugOperation(mod_3_inner, "mod_3");
    let mod_4_inner <- mkRepeatStatic(1);
    let mod_4 <- mkDebugOperation(mod_4_inner, "mod_4");
    // PMU_IFC mod_5_bufferize <- mkPMU(1);
    let mod_5_inner = pmus[0][0].operation;
    let mod_5 <- mkDebugOperation(mod_5_inner, "mod_5");
    let mod_6_inner <- mkRepeatStatic(1);
    let mod_6 <- mkDebugOperation(mod_6_inner, "mod_6");
    // PMU_IFC mod_7_bufferize <- mkPMU(2);
    let mod_7_inner = pmus[0][1].operation;
    let mod_7 <- mkDebugOperation(mod_7_inner, "mod_7");
    let mod_8_inner <- mkBinaryMap(4, matmul_t_tile);
    let mod_8 <- mkDebugOperation(mod_8_inner, "mod_8");
    let mod_9_inner <- mkAccum(add_tile, 1);
    let mod_9 <- mkDebugOperation(mod_9_inner, "mod_9");
    let mod_10_inner <- mkAccumBigTile(add_tile, 3);
    let mod_10 <- mkDebugOperation(mod_10_inner, "mod_10");
    // PMU_IFC mod_11_bufferize <- mkPMU(2);
    let mod_11_inner = pmus[0][2].operation;
    let mod_11 <- mkDebugOperation(mod_11_inner, "mod_11");
    let mod_12_inner <- mkRepeatStatic(1);
    let mod_12 <- mkDebugOperation(mod_12_inner, "mod_12");
    // PMU_IFC mod_13_bufferize <- mkPMU(1);
    let mod_13_inner = pmus[0][3].operation;
    let mod_13 <- mkDebugOperation(mod_13_inner, "mod_13");
    let mod_14_inner <- mkRepeatStatic(1);
    let mod_14 <- mkDebugOperation(mod_14_inner, "mod_14");
    // PMU_IFC mod_15_bufferize <- mkPMU(2);
    let mod_15_inner = pmus[1][0].operation;
    let mod_15 <- mkDebugOperation(mod_15_inner, "mod_15");
    let mod_16_inner <- mkBinaryMap(6, matmul_t_tile);
    let mod_16 <- mkDebugOperation(mod_16_inner, "mod_16");
    let mod_17_inner <- mkAccum(add_tile, 1);
    let mod_17 <- mkDebugOperation(mod_17_inner, "mod_17");
    let mod_18_inner <- mkAccumBigTile(add_tile, 3);
    let mod_18 <- mkDebugOperation(mod_18_inner, "mod_18");
    // PMU_IFC mod_19_bufferize <- mkPMU(2);
    let mod_19_inner = pmus[1][1].operation;
    let mod_19 <- mkDebugOperation(mod_19_inner, "mod_19");
    let mod_20_inner <- mkUnaryMap(silu_tile);
    let mod_20 <- mkDebugOperation(mod_20_inner, "mod_20");
    let mod_21_inner <- mkBinaryMap(9, mul_tile);
    let mod_21 <- mkDebugOperation(mod_21_inner, "mod_21");
    let mod_22_inner <- mkPromote(3);
    let mod_22 <- mkDebugOperation(mod_22_inner, "mod_22");
    let mod_24_inner <- mkRepeatStatic(1);
    let mod_24 <- mkDebugOperation(mod_24_inner, "mod_24");
    // PMU_IFC mod_25_bufferize <- mkPMU(1);
    let mod_25_inner = pmus[2][1].operation;
    let mod_25 <- mkDebugOperation(mod_25_inner, "mod_25");
    let mod_26_inner <- mkRepeatStatic(16);
    let mod_26 <- mkDebugOperation(mod_26_inner, "mod_26");
    // PMU_IFC mod_27_bufferize <- mkPMU(2);
    let mod_27_inner = pmus[2][3].operation;
    let mod_27 <- mkDebugOperation(mod_27_inner, "mod_27");
    let mod_28_inner <- mkBinaryMap(13, matmul_t_tile);
    let mod_28 <- mkDebugOperation(mod_28_inner, "mod_28");
    let mod_29_inner <- mkAccum(add_tile, 1);
    let mod_29 <- mkDebugOperation(mod_29_inner, "mod_29");
    let mod_30_inner <- mkAccumBigTile(add_tile, 3);
    let mod_30 <- mkDebugOperation(mod_30_inner, "mod_30");
    // PMU_IFC mod_31_bufferize <- mkPMU(2);
    let mod_31_inner = pmus[3][2].operation;
    let mod_31 <- mkDebugOperation(mod_31_inner, "mod_31");
    let mod_32_inner <- mkPrinter("mod_32");
    let mod_32 <- mkDebugOperation(mod_32_inner, "mod_32");
    (* descending_urgency = "rule_1, rule_2, rule_3, rule_4, rule_5, rule_6, rule_7, rule_8, rule_9, rule_10, rule_11, rule_12, rule_13, rule_14, rule_15, rule_16, rule_17, rule_18, rule_19, rule_20, rule_21, rule_22, rule_23, rule_24, rule_25, rule_26, rule_27, rule_28, rule_29, rule_30, rule_31, rule_32, rule_33, rule_34, rule_35, rule_36, rule_37, rule_38, rule_39, rule_40, rule_41, rule_42, rule_43, rule_44, rule_45" *)
    
    (* no_implicit_conditions, fire_when_enabled *)
    rule grid_epoch_tick;
        c_grid_tick();       // advance fifo_epoch once per BSV cycle
    endrule
    rule rule_1;
        let t <- mod_30.get(0);
        mod_31.put(0, t);
    endrule
    rule rule_2;
        let t <- mod_27.get(0);
        mod_26.put(0, t);
    endrule
    rule rule_3;
        let t <- mod_15.get(0);
        mod_14.put(0, t);
    endrule
    rule rule_4;
        let t <- mod_11.get(0);
        mod_11.put(1, t);
    endrule
    rule rule_5;
        let t <- mod_26.get(0);
        mod_27.put(1, t);
    endrule
    rule rule_6;
        let t = fifo1.first();
        fifo1.deq();
        mod_7.put(0, t);
    endrule
    rule rule_7;
        let t <- mod_7.get(1);
        mod_8.put(1, t);
    endrule
    rule rule_8;
        let t <- mod_9.get(0);
        mod_10.put(0, t);
    endrule
    rule rule_9;
        let t = fifo2.first();
        fifo2.deq();
        mod_15.put(0, t);
    endrule
    rule rule_10;
        let t <- mod_15.get(1);
        mod_16.put(1, t);
    endrule
    rule rule_11;
        let t <- mod_20.get(0);
        mod_21.put(0, t);
    endrule
    rule rule_12;
        let t <- mod_29.get(0);
        mod_30.put(0, t);
    endrule
    rule rule_13;
        let t <- mod_3.get(1);
        mod_13.put(0, t);
    endrule
    rule rule_14;
        let t <- mod_19.get(1);
        mod_18.put(1, t);
    endrule
    rule rule_15;
        let t <- mod_13.get(1);
        mod_16.put(0, t);
    endrule
    rule rule_16;
        let t <- mod_25.get(0);
        mod_24.put(0, t);
    endrule
    rule rule_17;
        let t <- mod_4.get(0);
        mod_5.put(1, t);
    endrule
    rule rule_18;
        let t <- mod_30.get(1);
        mod_32.put(0, t);
    endrule
    rule rule_19;
        let t <- mod_13.get(0);
        mod_12.put(0, t);
    endrule
    rule rule_20;
        let t <- mod_14.get(0);
        mod_15.put(1, t);
    endrule
    rule rule_21;
        let t <- mod_28.get(0);
        mod_29.put(0, t);
    endrule
    rule rule_22;
        let t <- mod_17.get(0);
        mod_18.put(0, t);
    endrule
    rule rule_23;
        let t = fifo0.first();
        fifo0.deq();
        mod_3.put(0, t);
    endrule
    rule rule_24;
        let t <- mod_12.get(0);
        mod_13.put(1, t);
    endrule
    rule rule_25;
        let t <- mod_18.get(1);
        mod_21.put(1, t);
    endrule
    rule rule_26;
        let t <- mod_10.get(0);
        mod_11.put(0, t);
    endrule
    rule rule_27;
        let t <- mod_31.get(0);
        mod_31.put(1, t);
    endrule
    rule rule_28;
        let t <- mod_22.get(0);
        mod_27.put(0, t);
    endrule
    rule rule_29;
        let t <- mod_25.get(1);
        mod_28.put(0, t);
    endrule
    rule rule_30;
        let t <- mod_18.get(0);
        mod_19.put(0, t);
    endrule
    rule rule_31;
        let t <- mod_31.get(1);
        mod_30.put(1, t);
    endrule
    rule rule_32;
        let t <- mod_5.get(0);
        mod_4.put(0, t);
    endrule
    rule rule_33;
        let t <- mod_6.get(0);
        mod_7.put(1, t);
    endrule
    rule rule_34;
        let t <- mod_19.get(0);
        mod_19.put(1, t);
    endrule
    rule rule_35;
        let t <- mod_8.get(0);
        mod_9.put(0, t);
    endrule
    rule rule_36;
        let t <- mod_10.get(1);
        mod_20.put(0, t);
    endrule
    rule rule_37;
        let t <- mod_16.get(0);
        mod_17.put(0, t);
    endrule
    rule rule_38;
        let t = fifo23.first();
        fifo23.deq();
        mod_25.put(0, t);
    endrule
    rule rule_39;
        let t <- mod_24.get(0);
        mod_25.put(1, t);
    endrule
    rule rule_40;
        let t <- mod_27.get(1);
        mod_28.put(1, t);
    endrule
    rule rule_41;
        let t <- mod_11.get(1);
        mod_10.put(1, t);
    endrule
    rule rule_42;
        let t <- mod_3.get(0);
        mod_5.put(0, t);
    endrule
    rule rule_43;
        let t <- mod_7.get(0);
        mod_6.put(0, t);
    endrule
    rule rule_44;
        let t <- mod_5.get(1);
        mod_8.put(0, t);
    endrule
    rule rule_45;
        let t <- mod_21.get(0);
        mod_22.put(0, t);
    endrule

endmodule
endpackage
