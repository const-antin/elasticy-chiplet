package FreezeConfigValidation;
import Vector::*;
import Types::*;
import Parameters::*;
import Configs::*;
import Reconfigurable_Any::*;
import ModernHeteroSystemImports::*;

function Bool validFreezeIO(Maybe#(ReconfigurableIOUnitConfig) cfg);
    Bool valid = True;
    if (cfg matches tagged Valid .c) begin
        case (c) matches
            default: begin
                let normalized = normalizeAddressStreamCfg(c);
                valid = isValid(normalized);
                if (normalized matches tagged Valid .n) begin
                    valid = valid && n.bits_per_beat > 0 && n.bits_per_beat <= 4096 && (n.bits_per_beat & 7) == 0;
                    valid = valid && (!n.transposed || n.bits_per_beat == 4096);
                    for (Integer d=0;d<8;d=d+1) valid = valid && !n.ragged[d];
                    match {.ins,.outs} = decodeIOUnitIndices(tagged Tag_AddressStream n);
                    for (Integer i=0;i<valueOf(NUM_PORTS);i=i+1)
                        for (Integer j=i+1;j<valueOf(NUM_PORTS);j=j+1)
                            valid = valid && (!isValid(ins[i]) || ins[i] != ins[j]);
                end
            end
        endcase
    end
    return valid;
endfunction

function Bool validFreezeDestination(AnyGroupConfig cfg);
    let sid = getStreamID(cfg);
    Bool valid = sid.id < fromInteger(valueOf(MAX_STREAM_IDS_PER_TYPE));
    Bool found = False;
    if (getPlacement(cfg) matches tagged Valid .loc) begin
        case (cfg) matches
            tagged Tag_IO_3META .*: begin
                valid = valid && sid.compute_type == ComputeType_IO;
                for(Integer i=0;i<valueOf(NUM_IO);i=i+1)
                    found = found || (loc.x == io_x(fromInteger(i)) && loc.y == io_y(fromInteger(i)));
            end
            tagged Tag_COMPUTE_DIRECT .*: begin
                valid = valid && sid.compute_type == ComputeType_CU;
                for(Integer i=0;i<valueOf(NUM_CU);i=i+1)
                    found = found || (loc.x == cu_x(fromInteger(i)) && loc.y == cu_y(fromInteger(i)));
            end
            tagged Tag_MATMUL_2BUF_1BUF .*: begin
                valid = valid && sid.compute_type == ComputeType_MMU;
                for(Integer i=0;i<valueOf(NUM_MMU);i=i+1)
                    found = found || (loc.x == mmu_x(fromInteger(i)) && loc.y == mmu_y(fromInteger(i)));
            end
            tagged Tag_PMU_3META_COMPUTE .*: begin
                valid = valid && sid.compute_type == ComputeType_PMU;
                for(Integer i=0;i<valueOf(NUM_PMU);i=i+1)
                    found = found || (loc.x == pmu_gx(fromInteger(i)) && loc.y == pmu_gy(fromInteger(i)));
            end
            default: valid = False;
        endcase
    end
    return valid && found;
endfunction

function Bool validFreezeConfig(AnyGroupConfig cfg);
    case (cfg) matches
        tagged Tag_COMPUTE_DIRECT .c: return validFreezeDestination(cfg) && supportedCUConfig(c.cu1) && supportedCUConfig(c.cu2);
        tagged Tag_MATMUL_2BUF_1BUF .c: return validFreezeDestination(cfg) && supportedCUConfig(c.cu1) && supportedMMUConfig(c.mmu1);
        tagged Tag_PMU_3META_COMPUTE .c: return validFreezeDestination(cfg) && supportedCUConfig(c.cu1);
        tagged Tag_IO_3META .c: return validFreezeDestination(cfg) && validFreezeIO(c.io1);
        default: return False;
    endcase
endfunction

endpackage
