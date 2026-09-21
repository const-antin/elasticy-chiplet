import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;
import PMUTypes::*;
import GetPut::*;
import ConfigReg::*;

// Isolated repro: feeds the real ReconfigurableMemoryUnit/BSV_PMU -- PMU0's
// EXACT production config from `debug/PackedConfigs.bsv` (its first
// Tag_Bufferize block: rank=3, storage_limit=55, token_output_idx=1,
// token_input_idx=1, data_output_idx=3, evict_priority=Valid 5,
// repeat_cfg={count:2, rank:3, promotes:True}, parallel=L2B
// n=2/m=2/rows_per_mgroup=2/cols_per_chunk=1) -- the exact 512-tile input
// sequence PMU0 receives in the real packed_configs run (captured verbatim
// from the interconnect trace log; identical input to elasticy-rust-sim's
// `elasticy/examples/pmu0_retile_repro.rs`, which replays it against the
// Rust port of this module in isolation).
//
// Unlike PMUParallelRepeatPromoteTest.bsv (one hand-rolled 4x4 matrix), this
// replays the actual multi-epoch production stream so the self-loop
// repeat/promote logic runs across many sequential store/retile epochs, not
// just one -- this is the "from-scratch, isolated bsc/Bluesim build" of the
// full captured trace that elasticy/src/smu.rs's doc comments flag as not
// yet having been done (only a single 4x4 matrix had been tried directly
// against BSV_PMU.bsv before now).
//
// No external token round-trip is wired up here: with repeat_cfg.count=2 (>1),
// ReconfigurableMemoryUnit's set_new_config keeps the self-loop entirely
// internal (see its rg_self_loop_* registers), matching how the real group
// (Reconfigurable_PMU_3META_COMPUTE.bsv) instantiates mkMemoryUnit with no
// extra external wiring for this port pair.
//
// Run with (from the elasticy-asic repo root, with bsc on PATH):
//   LC_ALL=C LANG=C make test_pmu0_retile_repro

typedef 512 NUM_INPUT_TILES;

function Tuple4#(UInt#(32), StopToken, EndToken, TileSt) pmu0_input(UInt#(9) idx);
    Tuple4#(UInt#(32), StopToken, EndToken, TileSt) r = tuple4(0, 0, 0, 0);
    case (idx)
        0: r = tuple4(0, 0, 0, 0);
        1: r = tuple4(2, 1, 0, 0);
        2: r = tuple4(16, 0, 0, 0);
        3: r = tuple4(18, 1, 0, 0);
        4: r = tuple4(32, 0, 0, 0);
        5: r = tuple4(34, 1, 0, 0);
        6: r = tuple4(48, 0, 0, 0);
        7: r = tuple4(50, 2, 0, 0);
        8: r = tuple4(16, 0, 0, 0);
        9: r = tuple4(18, 1, 0, 0);
        10: r = tuple4(32, 0, 0, 0);
        11: r = tuple4(34, 1, 0, 0);
        12: r = tuple4(48, 0, 0, 0);
        13: r = tuple4(50, 1, 0, 0);
        14: r = tuple4(64, 0, 0, 0);
        15: r = tuple4(66, 2, 0, 0);
        16: r = tuple4(32, 0, 0, 0);
        17: r = tuple4(34, 1, 0, 0);
        18: r = tuple4(48, 0, 0, 0);
        19: r = tuple4(50, 1, 0, 0);
        20: r = tuple4(64, 0, 0, 0);
        21: r = tuple4(66, 1, 0, 0);
        22: r = tuple4(80, 0, 0, 0);
        23: r = tuple4(82, 2, 0, 0);
        24: r = tuple4(48, 0, 0, 1);
        25: r = tuple4(50, 1, 0, 1);
        26: r = tuple4(64, 0, 0, 1);
        27: r = tuple4(66, 1, 0, 1);
        28: r = tuple4(80, 0, 0, 1);
        29: r = tuple4(82, 1, 0, 1);
        30: r = tuple4(96, 0, 0, 1);
        31: r = tuple4(98, 3, 0, 1);
        32: r = tuple4(0, 0, 0, 0);
        33: r = tuple4(2, 1, 0, 0);
        34: r = tuple4(16, 0, 0, 0);
        35: r = tuple4(18, 1, 0, 0);
        36: r = tuple4(32, 0, 0, 0);
        37: r = tuple4(34, 1, 0, 0);
        38: r = tuple4(48, 0, 0, 0);
        39: r = tuple4(50, 2, 0, 0);
        40: r = tuple4(16, 0, 0, 0);
        41: r = tuple4(18, 1, 0, 0);
        42: r = tuple4(32, 0, 0, 0);
        43: r = tuple4(34, 1, 0, 0);
        44: r = tuple4(48, 0, 0, 0);
        45: r = tuple4(50, 1, 0, 0);
        46: r = tuple4(64, 0, 0, 0);
        47: r = tuple4(66, 2, 0, 0);
        48: r = tuple4(32, 0, 0, 0);
        49: r = tuple4(34, 1, 0, 0);
        50: r = tuple4(48, 0, 0, 0);
        51: r = tuple4(50, 1, 0, 0);
        52: r = tuple4(64, 0, 0, 0);
        53: r = tuple4(66, 1, 0, 0);
        54: r = tuple4(80, 0, 0, 0);
        55: r = tuple4(82, 2, 0, 0);
        56: r = tuple4(48, 0, 0, 1);
        57: r = tuple4(50, 1, 0, 1);
        58: r = tuple4(64, 0, 0, 1);
        59: r = tuple4(66, 1, 0, 1);
        60: r = tuple4(80, 0, 0, 1);
        61: r = tuple4(82, 1, 0, 1);
        62: r = tuple4(96, 0, 0, 1);
        63: r = tuple4(98, 3, 0, 1);
        64: r = tuple4(0, 0, 0, 0);
        65: r = tuple4(2, 1, 0, 0);
        66: r = tuple4(16, 0, 0, 0);
        67: r = tuple4(18, 1, 0, 0);
        68: r = tuple4(32, 0, 0, 0);
        69: r = tuple4(34, 1, 0, 0);
        70: r = tuple4(48, 0, 0, 0);
        71: r = tuple4(50, 2, 0, 0);
        72: r = tuple4(16, 0, 0, 0);
        73: r = tuple4(18, 1, 0, 0);
        74: r = tuple4(32, 0, 0, 0);
        75: r = tuple4(34, 1, 0, 0);
        76: r = tuple4(48, 0, 0, 0);
        77: r = tuple4(50, 1, 0, 0);
        78: r = tuple4(64, 0, 0, 0);
        79: r = tuple4(66, 2, 0, 0);
        80: r = tuple4(32, 0, 0, 0);
        81: r = tuple4(34, 1, 0, 0);
        82: r = tuple4(48, 0, 0, 0);
        83: r = tuple4(50, 1, 0, 0);
        84: r = tuple4(64, 0, 0, 0);
        85: r = tuple4(66, 1, 0, 0);
        86: r = tuple4(80, 0, 0, 0);
        87: r = tuple4(82, 2, 0, 0);
        88: r = tuple4(48, 0, 0, 1);
        89: r = tuple4(50, 1, 0, 1);
        90: r = tuple4(64, 0, 0, 1);
        91: r = tuple4(66, 1, 0, 1);
        92: r = tuple4(80, 0, 0, 1);
        93: r = tuple4(82, 1, 0, 1);
        94: r = tuple4(96, 0, 0, 1);
        95: r = tuple4(98, 3, 0, 1);
        96: r = tuple4(0, 0, 0, 0);
        97: r = tuple4(2, 1, 0, 0);
        98: r = tuple4(16, 0, 0, 0);
        99: r = tuple4(18, 1, 0, 0);
        100: r = tuple4(32, 0, 0, 0);
        101: r = tuple4(34, 1, 0, 0);
        102: r = tuple4(48, 0, 0, 0);
        103: r = tuple4(50, 2, 0, 0);
        104: r = tuple4(16, 0, 0, 0);
        105: r = tuple4(18, 1, 0, 0);
        106: r = tuple4(32, 0, 0, 0);
        107: r = tuple4(34, 1, 0, 0);
        108: r = tuple4(48, 0, 0, 0);
        109: r = tuple4(50, 1, 0, 0);
        110: r = tuple4(64, 0, 0, 0);
        111: r = tuple4(66, 2, 0, 0);
        112: r = tuple4(32, 0, 0, 0);
        113: r = tuple4(34, 1, 0, 0);
        114: r = tuple4(48, 0, 0, 0);
        115: r = tuple4(50, 1, 0, 0);
        116: r = tuple4(64, 0, 0, 0);
        117: r = tuple4(66, 1, 0, 0);
        118: r = tuple4(80, 0, 0, 0);
        119: r = tuple4(82, 2, 0, 0);
        120: r = tuple4(48, 0, 0, 2);
        121: r = tuple4(50, 1, 0, 2);
        122: r = tuple4(64, 0, 0, 2);
        123: r = tuple4(66, 1, 0, 2);
        124: r = tuple4(80, 0, 0, 2);
        125: r = tuple4(82, 1, 0, 2);
        126: r = tuple4(96, 0, 0, 2);
        127: r = tuple4(98, 4, 0, 2);
        128: r = tuple4(64, 0, 0, 0);
        129: r = tuple4(66, 1, 0, 0);
        130: r = tuple4(80, 0, 0, 0);
        131: r = tuple4(82, 1, 0, 0);
        132: r = tuple4(96, 0, 0, 0);
        133: r = tuple4(98, 1, 0, 0);
        134: r = tuple4(112, 0, 0, 0);
        135: r = tuple4(114, 2, 0, 0);
        136: r = tuple4(80, 0, 0, 0);
        137: r = tuple4(82, 1, 0, 0);
        138: r = tuple4(96, 0, 0, 0);
        139: r = tuple4(98, 1, 0, 0);
        140: r = tuple4(112, 0, 0, 0);
        141: r = tuple4(114, 1, 0, 0);
        142: r = tuple4(128, 0, 0, 0);
        143: r = tuple4(130, 2, 0, 0);
        144: r = tuple4(96, 0, 0, 0);
        145: r = tuple4(98, 1, 0, 0);
        146: r = tuple4(112, 0, 0, 0);
        147: r = tuple4(114, 1, 0, 0);
        148: r = tuple4(128, 0, 0, 0);
        149: r = tuple4(130, 1, 0, 0);
        150: r = tuple4(144, 0, 0, 0);
        151: r = tuple4(146, 2, 0, 0);
        152: r = tuple4(112, 0, 0, 1);
        153: r = tuple4(114, 1, 0, 1);
        154: r = tuple4(128, 0, 0, 1);
        155: r = tuple4(130, 1, 0, 1);
        156: r = tuple4(144, 0, 0, 1);
        157: r = tuple4(146, 1, 0, 1);
        158: r = tuple4(160, 0, 0, 1);
        159: r = tuple4(162, 3, 0, 1);
        160: r = tuple4(64, 0, 0, 0);
        161: r = tuple4(66, 1, 0, 0);
        162: r = tuple4(80, 0, 0, 0);
        163: r = tuple4(82, 1, 0, 0);
        164: r = tuple4(96, 0, 0, 0);
        165: r = tuple4(98, 1, 0, 0);
        166: r = tuple4(112, 0, 0, 0);
        167: r = tuple4(114, 2, 0, 0);
        168: r = tuple4(80, 0, 0, 0);
        169: r = tuple4(82, 1, 0, 0);
        170: r = tuple4(96, 0, 0, 0);
        171: r = tuple4(98, 1, 0, 0);
        172: r = tuple4(112, 0, 0, 0);
        173: r = tuple4(114, 1, 0, 0);
        174: r = tuple4(128, 0, 0, 0);
        175: r = tuple4(130, 2, 0, 0);
        176: r = tuple4(96, 0, 0, 0);
        177: r = tuple4(98, 1, 0, 0);
        178: r = tuple4(112, 0, 0, 0);
        179: r = tuple4(114, 1, 0, 0);
        180: r = tuple4(128, 0, 0, 0);
        181: r = tuple4(130, 1, 0, 0);
        182: r = tuple4(144, 0, 0, 0);
        183: r = tuple4(146, 2, 0, 0);
        184: r = tuple4(112, 0, 0, 1);
        185: r = tuple4(114, 1, 0, 1);
        186: r = tuple4(128, 0, 0, 1);
        187: r = tuple4(130, 1, 0, 1);
        188: r = tuple4(144, 0, 0, 1);
        189: r = tuple4(146, 1, 0, 1);
        190: r = tuple4(160, 0, 0, 1);
        191: r = tuple4(162, 3, 0, 1);
        192: r = tuple4(64, 0, 0, 0);
        193: r = tuple4(66, 1, 0, 0);
        194: r = tuple4(80, 0, 0, 0);
        195: r = tuple4(82, 1, 0, 0);
        196: r = tuple4(96, 0, 0, 0);
        197: r = tuple4(98, 1, 0, 0);
        198: r = tuple4(112, 0, 0, 0);
        199: r = tuple4(114, 2, 0, 0);
        200: r = tuple4(80, 0, 0, 0);
        201: r = tuple4(82, 1, 0, 0);
        202: r = tuple4(96, 0, 0, 0);
        203: r = tuple4(98, 1, 0, 0);
        204: r = tuple4(112, 0, 0, 0);
        205: r = tuple4(114, 1, 0, 0);
        206: r = tuple4(128, 0, 0, 0);
        207: r = tuple4(130, 2, 0, 0);
        208: r = tuple4(96, 0, 0, 0);
        209: r = tuple4(98, 1, 0, 0);
        210: r = tuple4(112, 0, 0, 0);
        211: r = tuple4(114, 1, 0, 0);
        212: r = tuple4(128, 0, 0, 0);
        213: r = tuple4(130, 1, 0, 0);
        214: r = tuple4(144, 0, 0, 0);
        215: r = tuple4(146, 2, 0, 0);
        216: r = tuple4(112, 0, 0, 1);
        217: r = tuple4(114, 1, 0, 1);
        218: r = tuple4(128, 0, 0, 1);
        219: r = tuple4(130, 1, 0, 1);
        220: r = tuple4(144, 0, 0, 1);
        221: r = tuple4(146, 1, 0, 1);
        222: r = tuple4(160, 0, 0, 1);
        223: r = tuple4(162, 3, 0, 1);
        224: r = tuple4(64, 0, 0, 0);
        225: r = tuple4(66, 1, 0, 0);
        226: r = tuple4(80, 0, 0, 0);
        227: r = tuple4(82, 1, 0, 0);
        228: r = tuple4(96, 0, 0, 0);
        229: r = tuple4(98, 1, 0, 0);
        230: r = tuple4(112, 0, 0, 0);
        231: r = tuple4(114, 2, 0, 0);
        232: r = tuple4(80, 0, 0, 0);
        233: r = tuple4(82, 1, 0, 0);
        234: r = tuple4(96, 0, 0, 0);
        235: r = tuple4(98, 1, 0, 0);
        236: r = tuple4(112, 0, 0, 0);
        237: r = tuple4(114, 1, 0, 0);
        238: r = tuple4(128, 0, 0, 0);
        239: r = tuple4(130, 2, 0, 0);
        240: r = tuple4(96, 0, 0, 0);
        241: r = tuple4(98, 1, 0, 0);
        242: r = tuple4(112, 0, 0, 0);
        243: r = tuple4(114, 1, 0, 0);
        244: r = tuple4(128, 0, 0, 0);
        245: r = tuple4(130, 1, 0, 0);
        246: r = tuple4(144, 0, 0, 0);
        247: r = tuple4(146, 2, 0, 0);
        248: r = tuple4(112, 0, 0, 2);
        249: r = tuple4(114, 1, 0, 2);
        250: r = tuple4(128, 0, 0, 2);
        251: r = tuple4(130, 1, 0, 2);
        252: r = tuple4(144, 0, 0, 2);
        253: r = tuple4(146, 1, 0, 2);
        254: r = tuple4(160, 0, 0, 2);
        255: r = tuple4(162, 4, 0, 2);
        256: r = tuple4(128, 0, 0, 0);
        257: r = tuple4(130, 1, 0, 0);
        258: r = tuple4(144, 0, 0, 0);
        259: r = tuple4(146, 1, 0, 0);
        260: r = tuple4(160, 0, 0, 0);
        261: r = tuple4(162, 1, 0, 0);
        262: r = tuple4(176, 0, 0, 0);
        263: r = tuple4(178, 2, 0, 0);
        264: r = tuple4(144, 0, 0, 0);
        265: r = tuple4(146, 1, 0, 0);
        266: r = tuple4(160, 0, 0, 0);
        267: r = tuple4(162, 1, 0, 0);
        268: r = tuple4(176, 0, 0, 0);
        269: r = tuple4(178, 1, 0, 0);
        270: r = tuple4(192, 0, 0, 0);
        271: r = tuple4(194, 2, 0, 0);
        272: r = tuple4(160, 0, 0, 0);
        273: r = tuple4(162, 1, 0, 0);
        274: r = tuple4(176, 0, 0, 0);
        275: r = tuple4(178, 1, 0, 0);
        276: r = tuple4(192, 0, 0, 0);
        277: r = tuple4(194, 1, 0, 0);
        278: r = tuple4(208, 0, 0, 0);
        279: r = tuple4(210, 2, 0, 0);
        280: r = tuple4(176, 0, 0, 1);
        281: r = tuple4(178, 1, 0, 1);
        282: r = tuple4(192, 0, 0, 1);
        283: r = tuple4(194, 1, 0, 1);
        284: r = tuple4(208, 0, 0, 1);
        285: r = tuple4(210, 1, 0, 1);
        286: r = tuple4(224, 0, 0, 1);
        287: r = tuple4(226, 3, 0, 1);
        288: r = tuple4(128, 0, 0, 0);
        289: r = tuple4(130, 1, 0, 0);
        290: r = tuple4(144, 0, 0, 0);
        291: r = tuple4(146, 1, 0, 0);
        292: r = tuple4(160, 0, 0, 0);
        293: r = tuple4(162, 1, 0, 0);
        294: r = tuple4(176, 0, 0, 0);
        295: r = tuple4(178, 2, 0, 0);
        296: r = tuple4(144, 0, 0, 0);
        297: r = tuple4(146, 1, 0, 0);
        298: r = tuple4(160, 0, 0, 0);
        299: r = tuple4(162, 1, 0, 0);
        300: r = tuple4(176, 0, 0, 0);
        301: r = tuple4(178, 1, 0, 0);
        302: r = tuple4(192, 0, 0, 0);
        303: r = tuple4(194, 2, 0, 0);
        304: r = tuple4(160, 0, 0, 0);
        305: r = tuple4(162, 1, 0, 0);
        306: r = tuple4(176, 0, 0, 0);
        307: r = tuple4(178, 1, 0, 0);
        308: r = tuple4(192, 0, 0, 0);
        309: r = tuple4(194, 1, 0, 0);
        310: r = tuple4(208, 0, 0, 0);
        311: r = tuple4(210, 2, 0, 0);
        312: r = tuple4(176, 0, 0, 1);
        313: r = tuple4(178, 1, 0, 1);
        314: r = tuple4(192, 0, 0, 1);
        315: r = tuple4(194, 1, 0, 1);
        316: r = tuple4(208, 0, 0, 1);
        317: r = tuple4(210, 1, 0, 1);
        318: r = tuple4(224, 0, 0, 1);
        319: r = tuple4(226, 3, 0, 1);
        320: r = tuple4(128, 0, 0, 0);
        321: r = tuple4(130, 1, 0, 0);
        322: r = tuple4(144, 0, 0, 0);
        323: r = tuple4(146, 1, 0, 0);
        324: r = tuple4(160, 0, 0, 0);
        325: r = tuple4(162, 1, 0, 0);
        326: r = tuple4(176, 0, 0, 0);
        327: r = tuple4(178, 2, 0, 0);
        328: r = tuple4(144, 0, 0, 0);
        329: r = tuple4(146, 1, 0, 0);
        330: r = tuple4(160, 0, 0, 0);
        331: r = tuple4(162, 1, 0, 0);
        332: r = tuple4(176, 0, 0, 0);
        333: r = tuple4(178, 1, 0, 0);
        334: r = tuple4(192, 0, 0, 0);
        335: r = tuple4(194, 2, 0, 0);
        336: r = tuple4(160, 0, 0, 0);
        337: r = tuple4(162, 1, 0, 0);
        338: r = tuple4(176, 0, 0, 0);
        339: r = tuple4(178, 1, 0, 0);
        340: r = tuple4(192, 0, 0, 0);
        341: r = tuple4(194, 1, 0, 0);
        342: r = tuple4(208, 0, 0, 0);
        343: r = tuple4(210, 2, 0, 0);
        344: r = tuple4(176, 0, 0, 1);
        345: r = tuple4(178, 1, 0, 1);
        346: r = tuple4(192, 0, 0, 1);
        347: r = tuple4(194, 1, 0, 1);
        348: r = tuple4(208, 0, 0, 1);
        349: r = tuple4(210, 1, 0, 1);
        350: r = tuple4(224, 0, 0, 1);
        351: r = tuple4(226, 3, 0, 1);
        352: r = tuple4(128, 0, 0, 0);
        353: r = tuple4(130, 1, 0, 0);
        354: r = tuple4(144, 0, 0, 0);
        355: r = tuple4(146, 1, 0, 0);
        356: r = tuple4(160, 0, 0, 0);
        357: r = tuple4(162, 1, 0, 0);
        358: r = tuple4(176, 0, 0, 0);
        359: r = tuple4(178, 2, 0, 0);
        360: r = tuple4(144, 0, 0, 0);
        361: r = tuple4(146, 1, 0, 0);
        362: r = tuple4(160, 0, 0, 0);
        363: r = tuple4(162, 1, 0, 0);
        364: r = tuple4(176, 0, 0, 0);
        365: r = tuple4(178, 1, 0, 0);
        366: r = tuple4(192, 0, 0, 0);
        367: r = tuple4(194, 2, 0, 0);
        368: r = tuple4(160, 0, 0, 0);
        369: r = tuple4(162, 1, 0, 0);
        370: r = tuple4(176, 0, 0, 0);
        371: r = tuple4(178, 1, 0, 0);
        372: r = tuple4(192, 0, 0, 0);
        373: r = tuple4(194, 1, 0, 0);
        374: r = tuple4(208, 0, 0, 0);
        375: r = tuple4(210, 2, 0, 0);
        376: r = tuple4(176, 0, 0, 2);
        377: r = tuple4(178, 1, 0, 2);
        378: r = tuple4(192, 0, 0, 2);
        379: r = tuple4(194, 1, 0, 2);
        380: r = tuple4(208, 0, 0, 2);
        381: r = tuple4(210, 1, 0, 2);
        382: r = tuple4(224, 0, 0, 2);
        383: r = tuple4(226, 4, 0, 2);
        384: r = tuple4(192, 0, 0, 0);
        385: r = tuple4(194, 1, 0, 0);
        386: r = tuple4(208, 0, 0, 0);
        387: r = tuple4(210, 1, 0, 0);
        388: r = tuple4(224, 0, 0, 0);
        389: r = tuple4(226, 1, 0, 0);
        390: r = tuple4(240, 0, 0, 0);
        391: r = tuple4(242, 2, 0, 0);
        392: r = tuple4(208, 0, 0, 0);
        393: r = tuple4(210, 1, 0, 0);
        394: r = tuple4(224, 0, 0, 0);
        395: r = tuple4(226, 1, 0, 0);
        396: r = tuple4(240, 0, 0, 0);
        397: r = tuple4(242, 1, 0, 0);
        398: r = tuple4(256, 0, 0, 0);
        399: r = tuple4(258, 2, 0, 0);
        400: r = tuple4(224, 0, 0, 0);
        401: r = tuple4(226, 1, 0, 0);
        402: r = tuple4(240, 0, 0, 0);
        403: r = tuple4(242, 1, 0, 0);
        404: r = tuple4(256, 0, 0, 0);
        405: r = tuple4(258, 1, 0, 0);
        406: r = tuple4(272, 0, 0, 0);
        407: r = tuple4(274, 2, 0, 0);
        408: r = tuple4(240, 0, 0, 1);
        409: r = tuple4(242, 1, 0, 1);
        410: r = tuple4(256, 0, 0, 1);
        411: r = tuple4(258, 1, 0, 1);
        412: r = tuple4(272, 0, 0, 1);
        413: r = tuple4(274, 1, 0, 1);
        414: r = tuple4(288, 0, 0, 1);
        415: r = tuple4(290, 3, 0, 1);
        416: r = tuple4(192, 0, 0, 0);
        417: r = tuple4(194, 1, 0, 0);
        418: r = tuple4(208, 0, 0, 0);
        419: r = tuple4(210, 1, 0, 0);
        420: r = tuple4(224, 0, 0, 0);
        421: r = tuple4(226, 1, 0, 0);
        422: r = tuple4(240, 0, 0, 0);
        423: r = tuple4(242, 2, 0, 0);
        424: r = tuple4(208, 0, 0, 0);
        425: r = tuple4(210, 1, 0, 0);
        426: r = tuple4(224, 0, 0, 0);
        427: r = tuple4(226, 1, 0, 0);
        428: r = tuple4(240, 0, 0, 0);
        429: r = tuple4(242, 1, 0, 0);
        430: r = tuple4(256, 0, 0, 0);
        431: r = tuple4(258, 2, 0, 0);
        432: r = tuple4(224, 0, 0, 0);
        433: r = tuple4(226, 1, 0, 0);
        434: r = tuple4(240, 0, 0, 0);
        435: r = tuple4(242, 1, 0, 0);
        436: r = tuple4(256, 0, 0, 0);
        437: r = tuple4(258, 1, 0, 0);
        438: r = tuple4(272, 0, 0, 0);
        439: r = tuple4(274, 2, 0, 0);
        440: r = tuple4(240, 0, 0, 1);
        441: r = tuple4(242, 1, 0, 1);
        442: r = tuple4(256, 0, 0, 1);
        443: r = tuple4(258, 1, 0, 1);
        444: r = tuple4(272, 0, 0, 1);
        445: r = tuple4(274, 1, 0, 1);
        446: r = tuple4(288, 0, 0, 1);
        447: r = tuple4(290, 3, 0, 1);
        448: r = tuple4(192, 0, 0, 0);
        449: r = tuple4(194, 1, 0, 0);
        450: r = tuple4(208, 0, 0, 0);
        451: r = tuple4(210, 1, 0, 0);
        452: r = tuple4(224, 0, 0, 0);
        453: r = tuple4(226, 1, 0, 0);
        454: r = tuple4(240, 0, 0, 0);
        455: r = tuple4(242, 2, 0, 0);
        456: r = tuple4(208, 0, 0, 0);
        457: r = tuple4(210, 1, 0, 0);
        458: r = tuple4(224, 0, 0, 0);
        459: r = tuple4(226, 1, 0, 0);
        460: r = tuple4(240, 0, 0, 0);
        461: r = tuple4(242, 1, 0, 0);
        462: r = tuple4(256, 0, 0, 0);
        463: r = tuple4(258, 2, 0, 0);
        464: r = tuple4(224, 0, 0, 0);
        465: r = tuple4(226, 1, 0, 0);
        466: r = tuple4(240, 0, 0, 0);
        467: r = tuple4(242, 1, 0, 0);
        468: r = tuple4(256, 0, 0, 0);
        469: r = tuple4(258, 1, 0, 0);
        470: r = tuple4(272, 0, 0, 0);
        471: r = tuple4(274, 2, 0, 0);
        472: r = tuple4(240, 0, 0, 1);
        473: r = tuple4(242, 1, 0, 1);
        474: r = tuple4(256, 0, 0, 1);
        475: r = tuple4(258, 1, 0, 1);
        476: r = tuple4(272, 0, 0, 1);
        477: r = tuple4(274, 1, 0, 1);
        478: r = tuple4(288, 0, 0, 1);
        479: r = tuple4(290, 3, 0, 1);
        480: r = tuple4(192, 0, 0, 0);
        481: r = tuple4(194, 1, 0, 0);
        482: r = tuple4(208, 0, 0, 0);
        483: r = tuple4(210, 1, 0, 0);
        484: r = tuple4(224, 0, 0, 0);
        485: r = tuple4(226, 1, 0, 0);
        486: r = tuple4(240, 0, 0, 0);
        487: r = tuple4(242, 2, 0, 0);
        488: r = tuple4(208, 0, 0, 0);
        489: r = tuple4(210, 1, 0, 0);
        490: r = tuple4(224, 0, 0, 0);
        491: r = tuple4(226, 1, 0, 0);
        492: r = tuple4(240, 0, 0, 0);
        493: r = tuple4(242, 1, 0, 0);
        494: r = tuple4(256, 0, 0, 0);
        495: r = tuple4(258, 2, 0, 0);
        496: r = tuple4(224, 0, 0, 0);
        497: r = tuple4(226, 1, 0, 0);
        498: r = tuple4(240, 0, 0, 0);
        499: r = tuple4(242, 1, 0, 0);
        500: r = tuple4(256, 0, 0, 0);
        501: r = tuple4(258, 1, 0, 0);
        502: r = tuple4(272, 0, 0, 0);
        503: r = tuple4(274, 2, 0, 0);
        504: r = tuple4(240, 0, 0, 4);
        505: r = tuple4(242, 1, 0, 4);
        506: r = tuple4(256, 0, 0, 4);
        507: r = tuple4(258, 1, 0, 4);
        508: r = tuple4(272, 0, 0, 4);
        509: r = tuple4(274, 1, 0, 4);
        510: r = tuple4(288, 0, 0, 4);
        511: r = tuple4(290, 6, 1, 4);
        default: r = tuple4(0, 0, 0, 0);
    endcase
    return r;
endfunction

module mkPMU0RetileReproTest(Empty);

    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits)) in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles;
        cycle_ctr <= cycle_ctr + 1;
    endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    // Exact production PMU0 config, transcribed from debug/PackedConfigs.bsv.
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 3,
        data_input_idx: 0,
        token_output_idx: 1,
        token_input_idx: 1,
        data_output_idx: 3,
        storage_limit: 55,
        evict_priority: tagged Valid 5,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 2, rank: 3, promotes: True },
        parallel: tagged Valid ParallelConfig {
            n: 2, m: 2, rows_per_mgroup: 2, cols_per_chunk: 1, mode: Linear_To_Blocked
        },
        accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile(UInt#(32) v, StopToken st, EndToken et, TileSt t_st);
        Tile data = extend(pack(v));
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile data, st, et, t_st),
            id: gid
        };
    endfunction

    Reg#(Bool) started <- mkReg(False);
    rule do_configure (!started);
        started <= True;
        my_id <= tagged Valid gid;
        rmu.set_new_config(tagged Valid buf_cfg);
        $display("[cc %0d] Configured PMU0 (production config from debug/PackedConfigs.bsv)", cycle_ctr);
    endrule

    Reg#(UInt#(9)) gen_idx <- mkReg(0);
    Reg#(Bool) all_sent <- mkReg(False);

    // Feed input tiles into data_input_idx (port 0) as fast as the fifo
    // accepts them, one per cycle, in the exact captured order.
    // NOTE: deliberately NOT wrapped in `if (in_fifos[0].notFull)` -- enq()
    // already carries that as an implicit condition, and adding an explicit
    // guard here causes bsc to schedule this rule as unconditionally-enabled,
    // which starves the RMU's own internal consuming rule (verified via
    // bisection: identical config + input stalls after 2 tiles with the
    // explicit guard, and completes normally without it).
    rule feed_input (started && !all_sent);
        let idx = gen_idx;
        match {.v, .st, .et, .t_st} = pmu0_input(idx);
        in_fifos[0].enq(pack(make_tile(v, st, et, t_st)));
        if (idx == fromInteger(valueOf(NUM_INPUT_TILES) - 1)) begin
            all_sent <= True;
            $display("[cc %0d] All %0d input tiles enqueued", cycle_ctr, valueOf(NUM_INPUT_TILES));
        end else begin
            gen_idx <= idx + 1;
        end
    endrule

    Vector#(16, Reg#(UInt#(32))) hist <- replicateM(mkReg(0));
    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) end_count <- mkReg(0);

    // Drain data_output_idx (port 3): report every emitted tuple.
    rule drain_data (out_fifos[3].notEmpty);
        out_fifos[3].deq;
        ChannelMessage cm = unpack(out_fifos[3].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .t_st}
            &&& d matches tagged Tag_Tile .tile_data) begin
            UInt#(32) v = unpack(truncate(pack(tile_data)));
            $display("OUT[%0d] cc=%0d value=%0d stop=%0d end=%0d t_st=%0d", tile_count, cycle_ctr, v, st, et, t_st);
            tile_count <= tile_count + 1;
            hist[st] <= hist[st] + 1;
            if (et == 1) end_count <= end_count + 1;
        end
    endrule

    // token_output_idx==token_input_idx==1: with repeat_cfg.count=2 this
    // should stay entirely internal to the RMU wrapper. Report loudly if
    // that assumption is wrong.
    rule drain_token_out (out_fifos[1].notEmpty);
        out_fifos[1].deq;
        $display("[cc %0d] UNEXPECTED TOKEN_OUT on port 1 (expected fully internal self-loop)", cycle_ctr);
    endrule

    // Safety-net drains for the unused ports (0 is data-in only; nothing
    // should ever land in out_fifos[0]/[2] for this config, but drain them
    // just in case so nothing upstream can ever block on them).
    for (Integer p = 0; p < 4; p = p + 1) begin
        if (p != 1 && p != 3) begin
            rule drain_unused_port (out_fifos[p].notEmpty);
                out_fifos[p].deq;
            endrule
        end
    end

    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[d].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[d].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[d].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[d].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    function Action print_summary();
        action
            $display("\n===== RESULTS =====");
            $display("input tiles:  %0d", valueOf(NUM_INPUT_TILES));
            $display("output tiles: %0d", tile_count);
            $display("end tokens seen on data_out: %0d", end_count);
            $display("stop-token histogram (value:count):");
            for (Integer s = 0; s < 16; s = s + 1)
                if (hist[s] > 0)
                    $display("  %0d: %0d", s, hist[s]);
        endaction
    endfunction

    rule check_done (all_sent && rmu.all_outputs_end_token_dequeued());
        print_summary();
        $display("STATUS: COMPLETED (all_outputs_end_token_dequeued)");
        $finish(0);
    endrule

    rule timeout (cycle_ctr > 400000);
        print_summary();
        UInt#(32) tiles_sent = all_sent ? fromInteger(valueOf(NUM_INPUT_TILES)) : extend(gen_idx);
        $display("input tiles sent so far: %0d / %0d", tiles_sent, valueOf(NUM_INPUT_TILES));
        $display("STATUS: HARD TIMEOUT at cycle %0d -- possible deadlock", cycle_ctr);
        $finish(1);
    endrule

endmodule
