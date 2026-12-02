// Runs: exit 0. A build with 200 machine places (more than one 64-bit
// word of them): a chain of functions, each with a @state precondition on
// its own place, stores its place, tests the next one and, before calling
// the next function, calls one that stores its own place again. A call's
// stored-state summary holds each place on its own, so that call leaves
// the next place as tested (the summary once held 64 places, the 64th and
// later sharing one column, so a call storing one of them stored all:
// error 264 on every step past the 63rd).
machine M0 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g0: M0;
machine M1 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g1: M1;
machine M2 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g2: M2;
machine M3 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g3: M3;
machine M4 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g4: M4;
machine M5 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g5: M5;
machine M6 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g6: M6;
machine M7 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g7: M7;
machine M8 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g8: M8;
machine M9 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g9: M9;
machine M10 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g10: M10;
machine M11 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g11: M11;
machine M12 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g12: M12;
machine M13 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g13: M13;
machine M14 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g14: M14;
machine M15 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g15: M15;
machine M16 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g16: M16;
machine M17 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g17: M17;
machine M18 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g18: M18;
machine M19 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g19: M19;
machine M20 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g20: M20;
machine M21 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g21: M21;
machine M22 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g22: M22;
machine M23 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g23: M23;
machine M24 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g24: M24;
machine M25 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g25: M25;
machine M26 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g26: M26;
machine M27 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g27: M27;
machine M28 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g28: M28;
machine M29 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g29: M29;
machine M30 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g30: M30;
machine M31 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g31: M31;
machine M32 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g32: M32;
machine M33 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g33: M33;
machine M34 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g34: M34;
machine M35 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g35: M35;
machine M36 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g36: M36;
machine M37 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g37: M37;
machine M38 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g38: M38;
machine M39 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g39: M39;
machine M40 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g40: M40;
machine M41 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g41: M41;
machine M42 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g42: M42;
machine M43 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g43: M43;
machine M44 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g44: M44;
machine M45 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g45: M45;
machine M46 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g46: M46;
machine M47 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g47: M47;
machine M48 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g48: M48;
machine M49 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g49: M49;
machine M50 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g50: M50;
machine M51 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g51: M51;
machine M52 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g52: M52;
machine M53 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g53: M53;
machine M54 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g54: M54;
machine M55 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g55: M55;
machine M56 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g56: M56;
machine M57 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g57: M57;
machine M58 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g58: M58;
machine M59 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g59: M59;
machine M60 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g60: M60;
machine M61 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g61: M61;
machine M62 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g62: M62;
machine M63 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g63: M63;
machine M64 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g64: M64;
machine M65 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g65: M65;
machine M66 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g66: M66;
machine M67 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g67: M67;
machine M68 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g68: M68;
machine M69 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g69: M69;
machine M70 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g70: M70;
machine M71 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g71: M71;
machine M72 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g72: M72;
machine M73 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g73: M73;
machine M74 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g74: M74;
machine M75 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g75: M75;
machine M76 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g76: M76;
machine M77 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g77: M77;
machine M78 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g78: M78;
machine M79 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g79: M79;
machine M80 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g80: M80;
machine M81 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g81: M81;
machine M82 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g82: M82;
machine M83 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g83: M83;
machine M84 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g84: M84;
machine M85 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g85: M85;
machine M86 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g86: M86;
machine M87 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g87: M87;
machine M88 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g88: M88;
machine M89 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g89: M89;
machine M90 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g90: M90;
machine M91 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g91: M91;
machine M92 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g92: M92;
machine M93 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g93: M93;
machine M94 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g94: M94;
machine M95 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g95: M95;
machine M96 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g96: M96;
machine M97 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g97: M97;
machine M98 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g98: M98;
machine M99 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g99: M99;
machine M100 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g100: M100;
machine M101 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g101: M101;
machine M102 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g102: M102;
machine M103 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g103: M103;
machine M104 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g104: M104;
machine M105 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g105: M105;
machine M106 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g106: M106;
machine M107 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g107: M107;
machine M108 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g108: M108;
machine M109 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g109: M109;
machine M110 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g110: M110;
machine M111 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g111: M111;
machine M112 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g112: M112;
machine M113 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g113: M113;
machine M114 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g114: M114;
machine M115 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g115: M115;
machine M116 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g116: M116;
machine M117 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g117: M117;
machine M118 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g118: M118;
machine M119 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g119: M119;
machine M120 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g120: M120;
machine M121 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g121: M121;
machine M122 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g122: M122;
machine M123 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g123: M123;
machine M124 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g124: M124;
machine M125 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g125: M125;
machine M126 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g126: M126;
machine M127 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g127: M127;
machine M128 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g128: M128;
machine M129 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g129: M129;
machine M130 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g130: M130;
machine M131 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g131: M131;
machine M132 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g132: M132;
machine M133 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g133: M133;
machine M134 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g134: M134;
machine M135 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g135: M135;
machine M136 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g136: M136;
machine M137 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g137: M137;
machine M138 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g138: M138;
machine M139 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g139: M139;
machine M140 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g140: M140;
machine M141 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g141: M141;
machine M142 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g142: M142;
machine M143 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g143: M143;
machine M144 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g144: M144;
machine M145 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g145: M145;
machine M146 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g146: M146;
machine M147 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g147: M147;
machine M148 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g148: M148;
machine M149 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g149: M149;
machine M150 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g150: M150;
machine M151 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g151: M151;
machine M152 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g152: M152;
machine M153 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g153: M153;
machine M154 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g154: M154;
machine M155 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g155: M155;
machine M156 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g156: M156;
machine M157 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g157: M157;
machine M158 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g158: M158;
machine M159 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g159: M159;
machine M160 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g160: M160;
machine M161 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g161: M161;
machine M162 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g162: M162;
machine M163 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g163: M163;
machine M164 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g164: M164;
machine M165 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g165: M165;
machine M166 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g166: M166;
machine M167 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g167: M167;
machine M168 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g168: M168;
machine M169 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g169: M169;
machine M170 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g170: M170;
machine M171 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g171: M171;
machine M172 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g172: M172;
machine M173 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g173: M173;
machine M174 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g174: M174;
machine M175 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g175: M175;
machine M176 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g176: M176;
machine M177 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g177: M177;
machine M178 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g178: M178;
machine M179 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g179: M179;
machine M180 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g180: M180;
machine M181 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g181: M181;
machine M182 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g182: M182;
machine M183 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g183: M183;
machine M184 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g184: M184;
machine M185 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g185: M185;
machine M186 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g186: M186;
machine M187 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g187: M187;
machine M188 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g188: M188;
machine M189 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g189: M189;
machine M190 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g190: M190;
machine M191 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g191: M191;
machine M192 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g192: M192;
machine M193 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g193: M193;
machine M194 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g194: M194;
machine M195 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g195: M195;
machine M196 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g196: M196;
machine M197 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g197: M197;
machine M198 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g198: M198;
machine M199 {
    Off, Live;
    Off -> Live;
    Live -> Off | Live;
}
var g199: M199;
var steps: u64;
fn again0() -> u64 {
    if g0 == M0.Live {
        g0 = M0.Live;
    }
    return 0;
}
fn again1() -> u64 {
    if g1 == M1.Live {
        g1 = M1.Live;
    }
    return 0;
}
fn again2() -> u64 {
    if g2 == M2.Live {
        g2 = M2.Live;
    }
    return 0;
}
fn again3() -> u64 {
    if g3 == M3.Live {
        g3 = M3.Live;
    }
    return 0;
}
fn again4() -> u64 {
    if g4 == M4.Live {
        g4 = M4.Live;
    }
    return 0;
}
fn again5() -> u64 {
    if g5 == M5.Live {
        g5 = M5.Live;
    }
    return 0;
}
fn again6() -> u64 {
    if g6 == M6.Live {
        g6 = M6.Live;
    }
    return 0;
}
fn again7() -> u64 {
    if g7 == M7.Live {
        g7 = M7.Live;
    }
    return 0;
}
fn again8() -> u64 {
    if g8 == M8.Live {
        g8 = M8.Live;
    }
    return 0;
}
fn again9() -> u64 {
    if g9 == M9.Live {
        g9 = M9.Live;
    }
    return 0;
}
fn again10() -> u64 {
    if g10 == M10.Live {
        g10 = M10.Live;
    }
    return 0;
}
fn again11() -> u64 {
    if g11 == M11.Live {
        g11 = M11.Live;
    }
    return 0;
}
fn again12() -> u64 {
    if g12 == M12.Live {
        g12 = M12.Live;
    }
    return 0;
}
fn again13() -> u64 {
    if g13 == M13.Live {
        g13 = M13.Live;
    }
    return 0;
}
fn again14() -> u64 {
    if g14 == M14.Live {
        g14 = M14.Live;
    }
    return 0;
}
fn again15() -> u64 {
    if g15 == M15.Live {
        g15 = M15.Live;
    }
    return 0;
}
fn again16() -> u64 {
    if g16 == M16.Live {
        g16 = M16.Live;
    }
    return 0;
}
fn again17() -> u64 {
    if g17 == M17.Live {
        g17 = M17.Live;
    }
    return 0;
}
fn again18() -> u64 {
    if g18 == M18.Live {
        g18 = M18.Live;
    }
    return 0;
}
fn again19() -> u64 {
    if g19 == M19.Live {
        g19 = M19.Live;
    }
    return 0;
}
fn again20() -> u64 {
    if g20 == M20.Live {
        g20 = M20.Live;
    }
    return 0;
}
fn again21() -> u64 {
    if g21 == M21.Live {
        g21 = M21.Live;
    }
    return 0;
}
fn again22() -> u64 {
    if g22 == M22.Live {
        g22 = M22.Live;
    }
    return 0;
}
fn again23() -> u64 {
    if g23 == M23.Live {
        g23 = M23.Live;
    }
    return 0;
}
fn again24() -> u64 {
    if g24 == M24.Live {
        g24 = M24.Live;
    }
    return 0;
}
fn again25() -> u64 {
    if g25 == M25.Live {
        g25 = M25.Live;
    }
    return 0;
}
fn again26() -> u64 {
    if g26 == M26.Live {
        g26 = M26.Live;
    }
    return 0;
}
fn again27() -> u64 {
    if g27 == M27.Live {
        g27 = M27.Live;
    }
    return 0;
}
fn again28() -> u64 {
    if g28 == M28.Live {
        g28 = M28.Live;
    }
    return 0;
}
fn again29() -> u64 {
    if g29 == M29.Live {
        g29 = M29.Live;
    }
    return 0;
}
fn again30() -> u64 {
    if g30 == M30.Live {
        g30 = M30.Live;
    }
    return 0;
}
fn again31() -> u64 {
    if g31 == M31.Live {
        g31 = M31.Live;
    }
    return 0;
}
fn again32() -> u64 {
    if g32 == M32.Live {
        g32 = M32.Live;
    }
    return 0;
}
fn again33() -> u64 {
    if g33 == M33.Live {
        g33 = M33.Live;
    }
    return 0;
}
fn again34() -> u64 {
    if g34 == M34.Live {
        g34 = M34.Live;
    }
    return 0;
}
fn again35() -> u64 {
    if g35 == M35.Live {
        g35 = M35.Live;
    }
    return 0;
}
fn again36() -> u64 {
    if g36 == M36.Live {
        g36 = M36.Live;
    }
    return 0;
}
fn again37() -> u64 {
    if g37 == M37.Live {
        g37 = M37.Live;
    }
    return 0;
}
fn again38() -> u64 {
    if g38 == M38.Live {
        g38 = M38.Live;
    }
    return 0;
}
fn again39() -> u64 {
    if g39 == M39.Live {
        g39 = M39.Live;
    }
    return 0;
}
fn again40() -> u64 {
    if g40 == M40.Live {
        g40 = M40.Live;
    }
    return 0;
}
fn again41() -> u64 {
    if g41 == M41.Live {
        g41 = M41.Live;
    }
    return 0;
}
fn again42() -> u64 {
    if g42 == M42.Live {
        g42 = M42.Live;
    }
    return 0;
}
fn again43() -> u64 {
    if g43 == M43.Live {
        g43 = M43.Live;
    }
    return 0;
}
fn again44() -> u64 {
    if g44 == M44.Live {
        g44 = M44.Live;
    }
    return 0;
}
fn again45() -> u64 {
    if g45 == M45.Live {
        g45 = M45.Live;
    }
    return 0;
}
fn again46() -> u64 {
    if g46 == M46.Live {
        g46 = M46.Live;
    }
    return 0;
}
fn again47() -> u64 {
    if g47 == M47.Live {
        g47 = M47.Live;
    }
    return 0;
}
fn again48() -> u64 {
    if g48 == M48.Live {
        g48 = M48.Live;
    }
    return 0;
}
fn again49() -> u64 {
    if g49 == M49.Live {
        g49 = M49.Live;
    }
    return 0;
}
fn again50() -> u64 {
    if g50 == M50.Live {
        g50 = M50.Live;
    }
    return 0;
}
fn again51() -> u64 {
    if g51 == M51.Live {
        g51 = M51.Live;
    }
    return 0;
}
fn again52() -> u64 {
    if g52 == M52.Live {
        g52 = M52.Live;
    }
    return 0;
}
fn again53() -> u64 {
    if g53 == M53.Live {
        g53 = M53.Live;
    }
    return 0;
}
fn again54() -> u64 {
    if g54 == M54.Live {
        g54 = M54.Live;
    }
    return 0;
}
fn again55() -> u64 {
    if g55 == M55.Live {
        g55 = M55.Live;
    }
    return 0;
}
fn again56() -> u64 {
    if g56 == M56.Live {
        g56 = M56.Live;
    }
    return 0;
}
fn again57() -> u64 {
    if g57 == M57.Live {
        g57 = M57.Live;
    }
    return 0;
}
fn again58() -> u64 {
    if g58 == M58.Live {
        g58 = M58.Live;
    }
    return 0;
}
fn again59() -> u64 {
    if g59 == M59.Live {
        g59 = M59.Live;
    }
    return 0;
}
fn again60() -> u64 {
    if g60 == M60.Live {
        g60 = M60.Live;
    }
    return 0;
}
fn again61() -> u64 {
    if g61 == M61.Live {
        g61 = M61.Live;
    }
    return 0;
}
fn again62() -> u64 {
    if g62 == M62.Live {
        g62 = M62.Live;
    }
    return 0;
}
fn again63() -> u64 {
    if g63 == M63.Live {
        g63 = M63.Live;
    }
    return 0;
}
fn again64() -> u64 {
    if g64 == M64.Live {
        g64 = M64.Live;
    }
    return 0;
}
fn again65() -> u64 {
    if g65 == M65.Live {
        g65 = M65.Live;
    }
    return 0;
}
fn again66() -> u64 {
    if g66 == M66.Live {
        g66 = M66.Live;
    }
    return 0;
}
fn again67() -> u64 {
    if g67 == M67.Live {
        g67 = M67.Live;
    }
    return 0;
}
fn again68() -> u64 {
    if g68 == M68.Live {
        g68 = M68.Live;
    }
    return 0;
}
fn again69() -> u64 {
    if g69 == M69.Live {
        g69 = M69.Live;
    }
    return 0;
}
fn again70() -> u64 {
    if g70 == M70.Live {
        g70 = M70.Live;
    }
    return 0;
}
fn again71() -> u64 {
    if g71 == M71.Live {
        g71 = M71.Live;
    }
    return 0;
}
fn again72() -> u64 {
    if g72 == M72.Live {
        g72 = M72.Live;
    }
    return 0;
}
fn again73() -> u64 {
    if g73 == M73.Live {
        g73 = M73.Live;
    }
    return 0;
}
fn again74() -> u64 {
    if g74 == M74.Live {
        g74 = M74.Live;
    }
    return 0;
}
fn again75() -> u64 {
    if g75 == M75.Live {
        g75 = M75.Live;
    }
    return 0;
}
fn again76() -> u64 {
    if g76 == M76.Live {
        g76 = M76.Live;
    }
    return 0;
}
fn again77() -> u64 {
    if g77 == M77.Live {
        g77 = M77.Live;
    }
    return 0;
}
fn again78() -> u64 {
    if g78 == M78.Live {
        g78 = M78.Live;
    }
    return 0;
}
fn again79() -> u64 {
    if g79 == M79.Live {
        g79 = M79.Live;
    }
    return 0;
}
fn again80() -> u64 {
    if g80 == M80.Live {
        g80 = M80.Live;
    }
    return 0;
}
fn again81() -> u64 {
    if g81 == M81.Live {
        g81 = M81.Live;
    }
    return 0;
}
fn again82() -> u64 {
    if g82 == M82.Live {
        g82 = M82.Live;
    }
    return 0;
}
fn again83() -> u64 {
    if g83 == M83.Live {
        g83 = M83.Live;
    }
    return 0;
}
fn again84() -> u64 {
    if g84 == M84.Live {
        g84 = M84.Live;
    }
    return 0;
}
fn again85() -> u64 {
    if g85 == M85.Live {
        g85 = M85.Live;
    }
    return 0;
}
fn again86() -> u64 {
    if g86 == M86.Live {
        g86 = M86.Live;
    }
    return 0;
}
fn again87() -> u64 {
    if g87 == M87.Live {
        g87 = M87.Live;
    }
    return 0;
}
fn again88() -> u64 {
    if g88 == M88.Live {
        g88 = M88.Live;
    }
    return 0;
}
fn again89() -> u64 {
    if g89 == M89.Live {
        g89 = M89.Live;
    }
    return 0;
}
fn again90() -> u64 {
    if g90 == M90.Live {
        g90 = M90.Live;
    }
    return 0;
}
fn again91() -> u64 {
    if g91 == M91.Live {
        g91 = M91.Live;
    }
    return 0;
}
fn again92() -> u64 {
    if g92 == M92.Live {
        g92 = M92.Live;
    }
    return 0;
}
fn again93() -> u64 {
    if g93 == M93.Live {
        g93 = M93.Live;
    }
    return 0;
}
fn again94() -> u64 {
    if g94 == M94.Live {
        g94 = M94.Live;
    }
    return 0;
}
fn again95() -> u64 {
    if g95 == M95.Live {
        g95 = M95.Live;
    }
    return 0;
}
fn again96() -> u64 {
    if g96 == M96.Live {
        g96 = M96.Live;
    }
    return 0;
}
fn again97() -> u64 {
    if g97 == M97.Live {
        g97 = M97.Live;
    }
    return 0;
}
fn again98() -> u64 {
    if g98 == M98.Live {
        g98 = M98.Live;
    }
    return 0;
}
fn again99() -> u64 {
    if g99 == M99.Live {
        g99 = M99.Live;
    }
    return 0;
}
fn again100() -> u64 {
    if g100 == M100.Live {
        g100 = M100.Live;
    }
    return 0;
}
fn again101() -> u64 {
    if g101 == M101.Live {
        g101 = M101.Live;
    }
    return 0;
}
fn again102() -> u64 {
    if g102 == M102.Live {
        g102 = M102.Live;
    }
    return 0;
}
fn again103() -> u64 {
    if g103 == M103.Live {
        g103 = M103.Live;
    }
    return 0;
}
fn again104() -> u64 {
    if g104 == M104.Live {
        g104 = M104.Live;
    }
    return 0;
}
fn again105() -> u64 {
    if g105 == M105.Live {
        g105 = M105.Live;
    }
    return 0;
}
fn again106() -> u64 {
    if g106 == M106.Live {
        g106 = M106.Live;
    }
    return 0;
}
fn again107() -> u64 {
    if g107 == M107.Live {
        g107 = M107.Live;
    }
    return 0;
}
fn again108() -> u64 {
    if g108 == M108.Live {
        g108 = M108.Live;
    }
    return 0;
}
fn again109() -> u64 {
    if g109 == M109.Live {
        g109 = M109.Live;
    }
    return 0;
}
fn again110() -> u64 {
    if g110 == M110.Live {
        g110 = M110.Live;
    }
    return 0;
}
fn again111() -> u64 {
    if g111 == M111.Live {
        g111 = M111.Live;
    }
    return 0;
}
fn again112() -> u64 {
    if g112 == M112.Live {
        g112 = M112.Live;
    }
    return 0;
}
fn again113() -> u64 {
    if g113 == M113.Live {
        g113 = M113.Live;
    }
    return 0;
}
fn again114() -> u64 {
    if g114 == M114.Live {
        g114 = M114.Live;
    }
    return 0;
}
fn again115() -> u64 {
    if g115 == M115.Live {
        g115 = M115.Live;
    }
    return 0;
}
fn again116() -> u64 {
    if g116 == M116.Live {
        g116 = M116.Live;
    }
    return 0;
}
fn again117() -> u64 {
    if g117 == M117.Live {
        g117 = M117.Live;
    }
    return 0;
}
fn again118() -> u64 {
    if g118 == M118.Live {
        g118 = M118.Live;
    }
    return 0;
}
fn again119() -> u64 {
    if g119 == M119.Live {
        g119 = M119.Live;
    }
    return 0;
}
fn again120() -> u64 {
    if g120 == M120.Live {
        g120 = M120.Live;
    }
    return 0;
}
fn again121() -> u64 {
    if g121 == M121.Live {
        g121 = M121.Live;
    }
    return 0;
}
fn again122() -> u64 {
    if g122 == M122.Live {
        g122 = M122.Live;
    }
    return 0;
}
fn again123() -> u64 {
    if g123 == M123.Live {
        g123 = M123.Live;
    }
    return 0;
}
fn again124() -> u64 {
    if g124 == M124.Live {
        g124 = M124.Live;
    }
    return 0;
}
fn again125() -> u64 {
    if g125 == M125.Live {
        g125 = M125.Live;
    }
    return 0;
}
fn again126() -> u64 {
    if g126 == M126.Live {
        g126 = M126.Live;
    }
    return 0;
}
fn again127() -> u64 {
    if g127 == M127.Live {
        g127 = M127.Live;
    }
    return 0;
}
fn again128() -> u64 {
    if g128 == M128.Live {
        g128 = M128.Live;
    }
    return 0;
}
fn again129() -> u64 {
    if g129 == M129.Live {
        g129 = M129.Live;
    }
    return 0;
}
fn again130() -> u64 {
    if g130 == M130.Live {
        g130 = M130.Live;
    }
    return 0;
}
fn again131() -> u64 {
    if g131 == M131.Live {
        g131 = M131.Live;
    }
    return 0;
}
fn again132() -> u64 {
    if g132 == M132.Live {
        g132 = M132.Live;
    }
    return 0;
}
fn again133() -> u64 {
    if g133 == M133.Live {
        g133 = M133.Live;
    }
    return 0;
}
fn again134() -> u64 {
    if g134 == M134.Live {
        g134 = M134.Live;
    }
    return 0;
}
fn again135() -> u64 {
    if g135 == M135.Live {
        g135 = M135.Live;
    }
    return 0;
}
fn again136() -> u64 {
    if g136 == M136.Live {
        g136 = M136.Live;
    }
    return 0;
}
fn again137() -> u64 {
    if g137 == M137.Live {
        g137 = M137.Live;
    }
    return 0;
}
fn again138() -> u64 {
    if g138 == M138.Live {
        g138 = M138.Live;
    }
    return 0;
}
fn again139() -> u64 {
    if g139 == M139.Live {
        g139 = M139.Live;
    }
    return 0;
}
fn again140() -> u64 {
    if g140 == M140.Live {
        g140 = M140.Live;
    }
    return 0;
}
fn again141() -> u64 {
    if g141 == M141.Live {
        g141 = M141.Live;
    }
    return 0;
}
fn again142() -> u64 {
    if g142 == M142.Live {
        g142 = M142.Live;
    }
    return 0;
}
fn again143() -> u64 {
    if g143 == M143.Live {
        g143 = M143.Live;
    }
    return 0;
}
fn again144() -> u64 {
    if g144 == M144.Live {
        g144 = M144.Live;
    }
    return 0;
}
fn again145() -> u64 {
    if g145 == M145.Live {
        g145 = M145.Live;
    }
    return 0;
}
fn again146() -> u64 {
    if g146 == M146.Live {
        g146 = M146.Live;
    }
    return 0;
}
fn again147() -> u64 {
    if g147 == M147.Live {
        g147 = M147.Live;
    }
    return 0;
}
fn again148() -> u64 {
    if g148 == M148.Live {
        g148 = M148.Live;
    }
    return 0;
}
fn again149() -> u64 {
    if g149 == M149.Live {
        g149 = M149.Live;
    }
    return 0;
}
fn again150() -> u64 {
    if g150 == M150.Live {
        g150 = M150.Live;
    }
    return 0;
}
fn again151() -> u64 {
    if g151 == M151.Live {
        g151 = M151.Live;
    }
    return 0;
}
fn again152() -> u64 {
    if g152 == M152.Live {
        g152 = M152.Live;
    }
    return 0;
}
fn again153() -> u64 {
    if g153 == M153.Live {
        g153 = M153.Live;
    }
    return 0;
}
fn again154() -> u64 {
    if g154 == M154.Live {
        g154 = M154.Live;
    }
    return 0;
}
fn again155() -> u64 {
    if g155 == M155.Live {
        g155 = M155.Live;
    }
    return 0;
}
fn again156() -> u64 {
    if g156 == M156.Live {
        g156 = M156.Live;
    }
    return 0;
}
fn again157() -> u64 {
    if g157 == M157.Live {
        g157 = M157.Live;
    }
    return 0;
}
fn again158() -> u64 {
    if g158 == M158.Live {
        g158 = M158.Live;
    }
    return 0;
}
fn again159() -> u64 {
    if g159 == M159.Live {
        g159 = M159.Live;
    }
    return 0;
}
fn again160() -> u64 {
    if g160 == M160.Live {
        g160 = M160.Live;
    }
    return 0;
}
fn again161() -> u64 {
    if g161 == M161.Live {
        g161 = M161.Live;
    }
    return 0;
}
fn again162() -> u64 {
    if g162 == M162.Live {
        g162 = M162.Live;
    }
    return 0;
}
fn again163() -> u64 {
    if g163 == M163.Live {
        g163 = M163.Live;
    }
    return 0;
}
fn again164() -> u64 {
    if g164 == M164.Live {
        g164 = M164.Live;
    }
    return 0;
}
fn again165() -> u64 {
    if g165 == M165.Live {
        g165 = M165.Live;
    }
    return 0;
}
fn again166() -> u64 {
    if g166 == M166.Live {
        g166 = M166.Live;
    }
    return 0;
}
fn again167() -> u64 {
    if g167 == M167.Live {
        g167 = M167.Live;
    }
    return 0;
}
fn again168() -> u64 {
    if g168 == M168.Live {
        g168 = M168.Live;
    }
    return 0;
}
fn again169() -> u64 {
    if g169 == M169.Live {
        g169 = M169.Live;
    }
    return 0;
}
fn again170() -> u64 {
    if g170 == M170.Live {
        g170 = M170.Live;
    }
    return 0;
}
fn again171() -> u64 {
    if g171 == M171.Live {
        g171 = M171.Live;
    }
    return 0;
}
fn again172() -> u64 {
    if g172 == M172.Live {
        g172 = M172.Live;
    }
    return 0;
}
fn again173() -> u64 {
    if g173 == M173.Live {
        g173 = M173.Live;
    }
    return 0;
}
fn again174() -> u64 {
    if g174 == M174.Live {
        g174 = M174.Live;
    }
    return 0;
}
fn again175() -> u64 {
    if g175 == M175.Live {
        g175 = M175.Live;
    }
    return 0;
}
fn again176() -> u64 {
    if g176 == M176.Live {
        g176 = M176.Live;
    }
    return 0;
}
fn again177() -> u64 {
    if g177 == M177.Live {
        g177 = M177.Live;
    }
    return 0;
}
fn again178() -> u64 {
    if g178 == M178.Live {
        g178 = M178.Live;
    }
    return 0;
}
fn again179() -> u64 {
    if g179 == M179.Live {
        g179 = M179.Live;
    }
    return 0;
}
fn again180() -> u64 {
    if g180 == M180.Live {
        g180 = M180.Live;
    }
    return 0;
}
fn again181() -> u64 {
    if g181 == M181.Live {
        g181 = M181.Live;
    }
    return 0;
}
fn again182() -> u64 {
    if g182 == M182.Live {
        g182 = M182.Live;
    }
    return 0;
}
fn again183() -> u64 {
    if g183 == M183.Live {
        g183 = M183.Live;
    }
    return 0;
}
fn again184() -> u64 {
    if g184 == M184.Live {
        g184 = M184.Live;
    }
    return 0;
}
fn again185() -> u64 {
    if g185 == M185.Live {
        g185 = M185.Live;
    }
    return 0;
}
fn again186() -> u64 {
    if g186 == M186.Live {
        g186 = M186.Live;
    }
    return 0;
}
fn again187() -> u64 {
    if g187 == M187.Live {
        g187 = M187.Live;
    }
    return 0;
}
fn again188() -> u64 {
    if g188 == M188.Live {
        g188 = M188.Live;
    }
    return 0;
}
fn again189() -> u64 {
    if g189 == M189.Live {
        g189 = M189.Live;
    }
    return 0;
}
fn again190() -> u64 {
    if g190 == M190.Live {
        g190 = M190.Live;
    }
    return 0;
}
fn again191() -> u64 {
    if g191 == M191.Live {
        g191 = M191.Live;
    }
    return 0;
}
fn again192() -> u64 {
    if g192 == M192.Live {
        g192 = M192.Live;
    }
    return 0;
}
fn again193() -> u64 {
    if g193 == M193.Live {
        g193 = M193.Live;
    }
    return 0;
}
fn again194() -> u64 {
    if g194 == M194.Live {
        g194 = M194.Live;
    }
    return 0;
}
fn again195() -> u64 {
    if g195 == M195.Live {
        g195 = M195.Live;
    }
    return 0;
}
fn again196() -> u64 {
    if g196 == M196.Live {
        g196 = M196.Live;
    }
    return 0;
}
fn again197() -> u64 {
    if g197 == M197.Live {
        g197 = M197.Live;
    }
    return 0;
}
fn again198() -> u64 {
    if g198 == M198.Live {
        g198 = M198.Live;
    }
    return 0;
}
fn again199() -> u64 {
    if g199 == M199.Live {
        g199 = M199.Live;
    }
    return 0;
}
@state(g0, M0.Off)
fn step0() -> u64 {
    g0 = M0.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g1 == M1.Off {
        again0();
        return step1();
    }
    return 0;
}
@state(g1, M1.Off)
fn step1() -> u64 {
    g1 = M1.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g2 == M2.Off {
        again1();
        return step2();
    }
    return 0;
}
@state(g2, M2.Off)
fn step2() -> u64 {
    g2 = M2.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g3 == M3.Off {
        again2();
        return step3();
    }
    return 0;
}
@state(g3, M3.Off)
fn step3() -> u64 {
    g3 = M3.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g4 == M4.Off {
        again3();
        return step4();
    }
    return 0;
}
@state(g4, M4.Off)
fn step4() -> u64 {
    g4 = M4.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g5 == M5.Off {
        again4();
        return step5();
    }
    return 0;
}
@state(g5, M5.Off)
fn step5() -> u64 {
    g5 = M5.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g6 == M6.Off {
        again5();
        return step6();
    }
    return 0;
}
@state(g6, M6.Off)
fn step6() -> u64 {
    g6 = M6.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g7 == M7.Off {
        again6();
        return step7();
    }
    return 0;
}
@state(g7, M7.Off)
fn step7() -> u64 {
    g7 = M7.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g8 == M8.Off {
        again7();
        return step8();
    }
    return 0;
}
@state(g8, M8.Off)
fn step8() -> u64 {
    g8 = M8.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g9 == M9.Off {
        again8();
        return step9();
    }
    return 0;
}
@state(g9, M9.Off)
fn step9() -> u64 {
    g9 = M9.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g10 == M10.Off {
        again9();
        return step10();
    }
    return 0;
}
@state(g10, M10.Off)
fn step10() -> u64 {
    g10 = M10.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g11 == M11.Off {
        again10();
        return step11();
    }
    return 0;
}
@state(g11, M11.Off)
fn step11() -> u64 {
    g11 = M11.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g12 == M12.Off {
        again11();
        return step12();
    }
    return 0;
}
@state(g12, M12.Off)
fn step12() -> u64 {
    g12 = M12.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g13 == M13.Off {
        again12();
        return step13();
    }
    return 0;
}
@state(g13, M13.Off)
fn step13() -> u64 {
    g13 = M13.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g14 == M14.Off {
        again13();
        return step14();
    }
    return 0;
}
@state(g14, M14.Off)
fn step14() -> u64 {
    g14 = M14.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g15 == M15.Off {
        again14();
        return step15();
    }
    return 0;
}
@state(g15, M15.Off)
fn step15() -> u64 {
    g15 = M15.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g16 == M16.Off {
        again15();
        return step16();
    }
    return 0;
}
@state(g16, M16.Off)
fn step16() -> u64 {
    g16 = M16.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g17 == M17.Off {
        again16();
        return step17();
    }
    return 0;
}
@state(g17, M17.Off)
fn step17() -> u64 {
    g17 = M17.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g18 == M18.Off {
        again17();
        return step18();
    }
    return 0;
}
@state(g18, M18.Off)
fn step18() -> u64 {
    g18 = M18.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g19 == M19.Off {
        again18();
        return step19();
    }
    return 0;
}
@state(g19, M19.Off)
fn step19() -> u64 {
    g19 = M19.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g20 == M20.Off {
        again19();
        return step20();
    }
    return 0;
}
@state(g20, M20.Off)
fn step20() -> u64 {
    g20 = M20.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g21 == M21.Off {
        again20();
        return step21();
    }
    return 0;
}
@state(g21, M21.Off)
fn step21() -> u64 {
    g21 = M21.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g22 == M22.Off {
        again21();
        return step22();
    }
    return 0;
}
@state(g22, M22.Off)
fn step22() -> u64 {
    g22 = M22.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g23 == M23.Off {
        again22();
        return step23();
    }
    return 0;
}
@state(g23, M23.Off)
fn step23() -> u64 {
    g23 = M23.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g24 == M24.Off {
        again23();
        return step24();
    }
    return 0;
}
@state(g24, M24.Off)
fn step24() -> u64 {
    g24 = M24.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g25 == M25.Off {
        again24();
        return step25();
    }
    return 0;
}
@state(g25, M25.Off)
fn step25() -> u64 {
    g25 = M25.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g26 == M26.Off {
        again25();
        return step26();
    }
    return 0;
}
@state(g26, M26.Off)
fn step26() -> u64 {
    g26 = M26.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g27 == M27.Off {
        again26();
        return step27();
    }
    return 0;
}
@state(g27, M27.Off)
fn step27() -> u64 {
    g27 = M27.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g28 == M28.Off {
        again27();
        return step28();
    }
    return 0;
}
@state(g28, M28.Off)
fn step28() -> u64 {
    g28 = M28.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g29 == M29.Off {
        again28();
        return step29();
    }
    return 0;
}
@state(g29, M29.Off)
fn step29() -> u64 {
    g29 = M29.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g30 == M30.Off {
        again29();
        return step30();
    }
    return 0;
}
@state(g30, M30.Off)
fn step30() -> u64 {
    g30 = M30.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g31 == M31.Off {
        again30();
        return step31();
    }
    return 0;
}
@state(g31, M31.Off)
fn step31() -> u64 {
    g31 = M31.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g32 == M32.Off {
        again31();
        return step32();
    }
    return 0;
}
@state(g32, M32.Off)
fn step32() -> u64 {
    g32 = M32.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g33 == M33.Off {
        again32();
        return step33();
    }
    return 0;
}
@state(g33, M33.Off)
fn step33() -> u64 {
    g33 = M33.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g34 == M34.Off {
        again33();
        return step34();
    }
    return 0;
}
@state(g34, M34.Off)
fn step34() -> u64 {
    g34 = M34.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g35 == M35.Off {
        again34();
        return step35();
    }
    return 0;
}
@state(g35, M35.Off)
fn step35() -> u64 {
    g35 = M35.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g36 == M36.Off {
        again35();
        return step36();
    }
    return 0;
}
@state(g36, M36.Off)
fn step36() -> u64 {
    g36 = M36.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g37 == M37.Off {
        again36();
        return step37();
    }
    return 0;
}
@state(g37, M37.Off)
fn step37() -> u64 {
    g37 = M37.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g38 == M38.Off {
        again37();
        return step38();
    }
    return 0;
}
@state(g38, M38.Off)
fn step38() -> u64 {
    g38 = M38.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g39 == M39.Off {
        again38();
        return step39();
    }
    return 0;
}
@state(g39, M39.Off)
fn step39() -> u64 {
    g39 = M39.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g40 == M40.Off {
        again39();
        return step40();
    }
    return 0;
}
@state(g40, M40.Off)
fn step40() -> u64 {
    g40 = M40.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g41 == M41.Off {
        again40();
        return step41();
    }
    return 0;
}
@state(g41, M41.Off)
fn step41() -> u64 {
    g41 = M41.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g42 == M42.Off {
        again41();
        return step42();
    }
    return 0;
}
@state(g42, M42.Off)
fn step42() -> u64 {
    g42 = M42.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g43 == M43.Off {
        again42();
        return step43();
    }
    return 0;
}
@state(g43, M43.Off)
fn step43() -> u64 {
    g43 = M43.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g44 == M44.Off {
        again43();
        return step44();
    }
    return 0;
}
@state(g44, M44.Off)
fn step44() -> u64 {
    g44 = M44.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g45 == M45.Off {
        again44();
        return step45();
    }
    return 0;
}
@state(g45, M45.Off)
fn step45() -> u64 {
    g45 = M45.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g46 == M46.Off {
        again45();
        return step46();
    }
    return 0;
}
@state(g46, M46.Off)
fn step46() -> u64 {
    g46 = M46.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g47 == M47.Off {
        again46();
        return step47();
    }
    return 0;
}
@state(g47, M47.Off)
fn step47() -> u64 {
    g47 = M47.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g48 == M48.Off {
        again47();
        return step48();
    }
    return 0;
}
@state(g48, M48.Off)
fn step48() -> u64 {
    g48 = M48.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g49 == M49.Off {
        again48();
        return step49();
    }
    return 0;
}
@state(g49, M49.Off)
fn step49() -> u64 {
    g49 = M49.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g50 == M50.Off {
        again49();
        return step50();
    }
    return 0;
}
@state(g50, M50.Off)
fn step50() -> u64 {
    g50 = M50.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g51 == M51.Off {
        again50();
        return step51();
    }
    return 0;
}
@state(g51, M51.Off)
fn step51() -> u64 {
    g51 = M51.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g52 == M52.Off {
        again51();
        return step52();
    }
    return 0;
}
@state(g52, M52.Off)
fn step52() -> u64 {
    g52 = M52.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g53 == M53.Off {
        again52();
        return step53();
    }
    return 0;
}
@state(g53, M53.Off)
fn step53() -> u64 {
    g53 = M53.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g54 == M54.Off {
        again53();
        return step54();
    }
    return 0;
}
@state(g54, M54.Off)
fn step54() -> u64 {
    g54 = M54.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g55 == M55.Off {
        again54();
        return step55();
    }
    return 0;
}
@state(g55, M55.Off)
fn step55() -> u64 {
    g55 = M55.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g56 == M56.Off {
        again55();
        return step56();
    }
    return 0;
}
@state(g56, M56.Off)
fn step56() -> u64 {
    g56 = M56.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g57 == M57.Off {
        again56();
        return step57();
    }
    return 0;
}
@state(g57, M57.Off)
fn step57() -> u64 {
    g57 = M57.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g58 == M58.Off {
        again57();
        return step58();
    }
    return 0;
}
@state(g58, M58.Off)
fn step58() -> u64 {
    g58 = M58.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g59 == M59.Off {
        again58();
        return step59();
    }
    return 0;
}
@state(g59, M59.Off)
fn step59() -> u64 {
    g59 = M59.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g60 == M60.Off {
        again59();
        return step60();
    }
    return 0;
}
@state(g60, M60.Off)
fn step60() -> u64 {
    g60 = M60.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g61 == M61.Off {
        again60();
        return step61();
    }
    return 0;
}
@state(g61, M61.Off)
fn step61() -> u64 {
    g61 = M61.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g62 == M62.Off {
        again61();
        return step62();
    }
    return 0;
}
@state(g62, M62.Off)
fn step62() -> u64 {
    g62 = M62.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g63 == M63.Off {
        again62();
        return step63();
    }
    return 0;
}
@state(g63, M63.Off)
fn step63() -> u64 {
    g63 = M63.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g64 == M64.Off {
        again63();
        return step64();
    }
    return 0;
}
@state(g64, M64.Off)
fn step64() -> u64 {
    g64 = M64.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g65 == M65.Off {
        again64();
        return step65();
    }
    return 0;
}
@state(g65, M65.Off)
fn step65() -> u64 {
    g65 = M65.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g66 == M66.Off {
        again65();
        return step66();
    }
    return 0;
}
@state(g66, M66.Off)
fn step66() -> u64 {
    g66 = M66.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g67 == M67.Off {
        again66();
        return step67();
    }
    return 0;
}
@state(g67, M67.Off)
fn step67() -> u64 {
    g67 = M67.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g68 == M68.Off {
        again67();
        return step68();
    }
    return 0;
}
@state(g68, M68.Off)
fn step68() -> u64 {
    g68 = M68.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g69 == M69.Off {
        again68();
        return step69();
    }
    return 0;
}
@state(g69, M69.Off)
fn step69() -> u64 {
    g69 = M69.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g70 == M70.Off {
        again69();
        return step70();
    }
    return 0;
}
@state(g70, M70.Off)
fn step70() -> u64 {
    g70 = M70.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g71 == M71.Off {
        again70();
        return step71();
    }
    return 0;
}
@state(g71, M71.Off)
fn step71() -> u64 {
    g71 = M71.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g72 == M72.Off {
        again71();
        return step72();
    }
    return 0;
}
@state(g72, M72.Off)
fn step72() -> u64 {
    g72 = M72.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g73 == M73.Off {
        again72();
        return step73();
    }
    return 0;
}
@state(g73, M73.Off)
fn step73() -> u64 {
    g73 = M73.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g74 == M74.Off {
        again73();
        return step74();
    }
    return 0;
}
@state(g74, M74.Off)
fn step74() -> u64 {
    g74 = M74.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g75 == M75.Off {
        again74();
        return step75();
    }
    return 0;
}
@state(g75, M75.Off)
fn step75() -> u64 {
    g75 = M75.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g76 == M76.Off {
        again75();
        return step76();
    }
    return 0;
}
@state(g76, M76.Off)
fn step76() -> u64 {
    g76 = M76.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g77 == M77.Off {
        again76();
        return step77();
    }
    return 0;
}
@state(g77, M77.Off)
fn step77() -> u64 {
    g77 = M77.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g78 == M78.Off {
        again77();
        return step78();
    }
    return 0;
}
@state(g78, M78.Off)
fn step78() -> u64 {
    g78 = M78.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g79 == M79.Off {
        again78();
        return step79();
    }
    return 0;
}
@state(g79, M79.Off)
fn step79() -> u64 {
    g79 = M79.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g80 == M80.Off {
        again79();
        return step80();
    }
    return 0;
}
@state(g80, M80.Off)
fn step80() -> u64 {
    g80 = M80.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g81 == M81.Off {
        again80();
        return step81();
    }
    return 0;
}
@state(g81, M81.Off)
fn step81() -> u64 {
    g81 = M81.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g82 == M82.Off {
        again81();
        return step82();
    }
    return 0;
}
@state(g82, M82.Off)
fn step82() -> u64 {
    g82 = M82.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g83 == M83.Off {
        again82();
        return step83();
    }
    return 0;
}
@state(g83, M83.Off)
fn step83() -> u64 {
    g83 = M83.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g84 == M84.Off {
        again83();
        return step84();
    }
    return 0;
}
@state(g84, M84.Off)
fn step84() -> u64 {
    g84 = M84.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g85 == M85.Off {
        again84();
        return step85();
    }
    return 0;
}
@state(g85, M85.Off)
fn step85() -> u64 {
    g85 = M85.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g86 == M86.Off {
        again85();
        return step86();
    }
    return 0;
}
@state(g86, M86.Off)
fn step86() -> u64 {
    g86 = M86.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g87 == M87.Off {
        again86();
        return step87();
    }
    return 0;
}
@state(g87, M87.Off)
fn step87() -> u64 {
    g87 = M87.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g88 == M88.Off {
        again87();
        return step88();
    }
    return 0;
}
@state(g88, M88.Off)
fn step88() -> u64 {
    g88 = M88.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g89 == M89.Off {
        again88();
        return step89();
    }
    return 0;
}
@state(g89, M89.Off)
fn step89() -> u64 {
    g89 = M89.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g90 == M90.Off {
        again89();
        return step90();
    }
    return 0;
}
@state(g90, M90.Off)
fn step90() -> u64 {
    g90 = M90.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g91 == M91.Off {
        again90();
        return step91();
    }
    return 0;
}
@state(g91, M91.Off)
fn step91() -> u64 {
    g91 = M91.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g92 == M92.Off {
        again91();
        return step92();
    }
    return 0;
}
@state(g92, M92.Off)
fn step92() -> u64 {
    g92 = M92.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g93 == M93.Off {
        again92();
        return step93();
    }
    return 0;
}
@state(g93, M93.Off)
fn step93() -> u64 {
    g93 = M93.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g94 == M94.Off {
        again93();
        return step94();
    }
    return 0;
}
@state(g94, M94.Off)
fn step94() -> u64 {
    g94 = M94.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g95 == M95.Off {
        again94();
        return step95();
    }
    return 0;
}
@state(g95, M95.Off)
fn step95() -> u64 {
    g95 = M95.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g96 == M96.Off {
        again95();
        return step96();
    }
    return 0;
}
@state(g96, M96.Off)
fn step96() -> u64 {
    g96 = M96.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g97 == M97.Off {
        again96();
        return step97();
    }
    return 0;
}
@state(g97, M97.Off)
fn step97() -> u64 {
    g97 = M97.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g98 == M98.Off {
        again97();
        return step98();
    }
    return 0;
}
@state(g98, M98.Off)
fn step98() -> u64 {
    g98 = M98.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g99 == M99.Off {
        again98();
        return step99();
    }
    return 0;
}
@state(g99, M99.Off)
fn step99() -> u64 {
    g99 = M99.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g100 == M100.Off {
        again99();
        return step100();
    }
    return 0;
}
@state(g100, M100.Off)
fn step100() -> u64 {
    g100 = M100.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g101 == M101.Off {
        again100();
        return step101();
    }
    return 0;
}
@state(g101, M101.Off)
fn step101() -> u64 {
    g101 = M101.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g102 == M102.Off {
        again101();
        return step102();
    }
    return 0;
}
@state(g102, M102.Off)
fn step102() -> u64 {
    g102 = M102.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g103 == M103.Off {
        again102();
        return step103();
    }
    return 0;
}
@state(g103, M103.Off)
fn step103() -> u64 {
    g103 = M103.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g104 == M104.Off {
        again103();
        return step104();
    }
    return 0;
}
@state(g104, M104.Off)
fn step104() -> u64 {
    g104 = M104.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g105 == M105.Off {
        again104();
        return step105();
    }
    return 0;
}
@state(g105, M105.Off)
fn step105() -> u64 {
    g105 = M105.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g106 == M106.Off {
        again105();
        return step106();
    }
    return 0;
}
@state(g106, M106.Off)
fn step106() -> u64 {
    g106 = M106.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g107 == M107.Off {
        again106();
        return step107();
    }
    return 0;
}
@state(g107, M107.Off)
fn step107() -> u64 {
    g107 = M107.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g108 == M108.Off {
        again107();
        return step108();
    }
    return 0;
}
@state(g108, M108.Off)
fn step108() -> u64 {
    g108 = M108.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g109 == M109.Off {
        again108();
        return step109();
    }
    return 0;
}
@state(g109, M109.Off)
fn step109() -> u64 {
    g109 = M109.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g110 == M110.Off {
        again109();
        return step110();
    }
    return 0;
}
@state(g110, M110.Off)
fn step110() -> u64 {
    g110 = M110.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g111 == M111.Off {
        again110();
        return step111();
    }
    return 0;
}
@state(g111, M111.Off)
fn step111() -> u64 {
    g111 = M111.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g112 == M112.Off {
        again111();
        return step112();
    }
    return 0;
}
@state(g112, M112.Off)
fn step112() -> u64 {
    g112 = M112.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g113 == M113.Off {
        again112();
        return step113();
    }
    return 0;
}
@state(g113, M113.Off)
fn step113() -> u64 {
    g113 = M113.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g114 == M114.Off {
        again113();
        return step114();
    }
    return 0;
}
@state(g114, M114.Off)
fn step114() -> u64 {
    g114 = M114.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g115 == M115.Off {
        again114();
        return step115();
    }
    return 0;
}
@state(g115, M115.Off)
fn step115() -> u64 {
    g115 = M115.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g116 == M116.Off {
        again115();
        return step116();
    }
    return 0;
}
@state(g116, M116.Off)
fn step116() -> u64 {
    g116 = M116.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g117 == M117.Off {
        again116();
        return step117();
    }
    return 0;
}
@state(g117, M117.Off)
fn step117() -> u64 {
    g117 = M117.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g118 == M118.Off {
        again117();
        return step118();
    }
    return 0;
}
@state(g118, M118.Off)
fn step118() -> u64 {
    g118 = M118.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g119 == M119.Off {
        again118();
        return step119();
    }
    return 0;
}
@state(g119, M119.Off)
fn step119() -> u64 {
    g119 = M119.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g120 == M120.Off {
        again119();
        return step120();
    }
    return 0;
}
@state(g120, M120.Off)
fn step120() -> u64 {
    g120 = M120.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g121 == M121.Off {
        again120();
        return step121();
    }
    return 0;
}
@state(g121, M121.Off)
fn step121() -> u64 {
    g121 = M121.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g122 == M122.Off {
        again121();
        return step122();
    }
    return 0;
}
@state(g122, M122.Off)
fn step122() -> u64 {
    g122 = M122.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g123 == M123.Off {
        again122();
        return step123();
    }
    return 0;
}
@state(g123, M123.Off)
fn step123() -> u64 {
    g123 = M123.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g124 == M124.Off {
        again123();
        return step124();
    }
    return 0;
}
@state(g124, M124.Off)
fn step124() -> u64 {
    g124 = M124.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g125 == M125.Off {
        again124();
        return step125();
    }
    return 0;
}
@state(g125, M125.Off)
fn step125() -> u64 {
    g125 = M125.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g126 == M126.Off {
        again125();
        return step126();
    }
    return 0;
}
@state(g126, M126.Off)
fn step126() -> u64 {
    g126 = M126.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g127 == M127.Off {
        again126();
        return step127();
    }
    return 0;
}
@state(g127, M127.Off)
fn step127() -> u64 {
    g127 = M127.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g128 == M128.Off {
        again127();
        return step128();
    }
    return 0;
}
@state(g128, M128.Off)
fn step128() -> u64 {
    g128 = M128.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g129 == M129.Off {
        again128();
        return step129();
    }
    return 0;
}
@state(g129, M129.Off)
fn step129() -> u64 {
    g129 = M129.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g130 == M130.Off {
        again129();
        return step130();
    }
    return 0;
}
@state(g130, M130.Off)
fn step130() -> u64 {
    g130 = M130.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g131 == M131.Off {
        again130();
        return step131();
    }
    return 0;
}
@state(g131, M131.Off)
fn step131() -> u64 {
    g131 = M131.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g132 == M132.Off {
        again131();
        return step132();
    }
    return 0;
}
@state(g132, M132.Off)
fn step132() -> u64 {
    g132 = M132.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g133 == M133.Off {
        again132();
        return step133();
    }
    return 0;
}
@state(g133, M133.Off)
fn step133() -> u64 {
    g133 = M133.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g134 == M134.Off {
        again133();
        return step134();
    }
    return 0;
}
@state(g134, M134.Off)
fn step134() -> u64 {
    g134 = M134.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g135 == M135.Off {
        again134();
        return step135();
    }
    return 0;
}
@state(g135, M135.Off)
fn step135() -> u64 {
    g135 = M135.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g136 == M136.Off {
        again135();
        return step136();
    }
    return 0;
}
@state(g136, M136.Off)
fn step136() -> u64 {
    g136 = M136.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g137 == M137.Off {
        again136();
        return step137();
    }
    return 0;
}
@state(g137, M137.Off)
fn step137() -> u64 {
    g137 = M137.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g138 == M138.Off {
        again137();
        return step138();
    }
    return 0;
}
@state(g138, M138.Off)
fn step138() -> u64 {
    g138 = M138.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g139 == M139.Off {
        again138();
        return step139();
    }
    return 0;
}
@state(g139, M139.Off)
fn step139() -> u64 {
    g139 = M139.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g140 == M140.Off {
        again139();
        return step140();
    }
    return 0;
}
@state(g140, M140.Off)
fn step140() -> u64 {
    g140 = M140.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g141 == M141.Off {
        again140();
        return step141();
    }
    return 0;
}
@state(g141, M141.Off)
fn step141() -> u64 {
    g141 = M141.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g142 == M142.Off {
        again141();
        return step142();
    }
    return 0;
}
@state(g142, M142.Off)
fn step142() -> u64 {
    g142 = M142.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g143 == M143.Off {
        again142();
        return step143();
    }
    return 0;
}
@state(g143, M143.Off)
fn step143() -> u64 {
    g143 = M143.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g144 == M144.Off {
        again143();
        return step144();
    }
    return 0;
}
@state(g144, M144.Off)
fn step144() -> u64 {
    g144 = M144.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g145 == M145.Off {
        again144();
        return step145();
    }
    return 0;
}
@state(g145, M145.Off)
fn step145() -> u64 {
    g145 = M145.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g146 == M146.Off {
        again145();
        return step146();
    }
    return 0;
}
@state(g146, M146.Off)
fn step146() -> u64 {
    g146 = M146.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g147 == M147.Off {
        again146();
        return step147();
    }
    return 0;
}
@state(g147, M147.Off)
fn step147() -> u64 {
    g147 = M147.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g148 == M148.Off {
        again147();
        return step148();
    }
    return 0;
}
@state(g148, M148.Off)
fn step148() -> u64 {
    g148 = M148.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g149 == M149.Off {
        again148();
        return step149();
    }
    return 0;
}
@state(g149, M149.Off)
fn step149() -> u64 {
    g149 = M149.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g150 == M150.Off {
        again149();
        return step150();
    }
    return 0;
}
@state(g150, M150.Off)
fn step150() -> u64 {
    g150 = M150.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g151 == M151.Off {
        again150();
        return step151();
    }
    return 0;
}
@state(g151, M151.Off)
fn step151() -> u64 {
    g151 = M151.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g152 == M152.Off {
        again151();
        return step152();
    }
    return 0;
}
@state(g152, M152.Off)
fn step152() -> u64 {
    g152 = M152.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g153 == M153.Off {
        again152();
        return step153();
    }
    return 0;
}
@state(g153, M153.Off)
fn step153() -> u64 {
    g153 = M153.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g154 == M154.Off {
        again153();
        return step154();
    }
    return 0;
}
@state(g154, M154.Off)
fn step154() -> u64 {
    g154 = M154.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g155 == M155.Off {
        again154();
        return step155();
    }
    return 0;
}
@state(g155, M155.Off)
fn step155() -> u64 {
    g155 = M155.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g156 == M156.Off {
        again155();
        return step156();
    }
    return 0;
}
@state(g156, M156.Off)
fn step156() -> u64 {
    g156 = M156.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g157 == M157.Off {
        again156();
        return step157();
    }
    return 0;
}
@state(g157, M157.Off)
fn step157() -> u64 {
    g157 = M157.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g158 == M158.Off {
        again157();
        return step158();
    }
    return 0;
}
@state(g158, M158.Off)
fn step158() -> u64 {
    g158 = M158.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g159 == M159.Off {
        again158();
        return step159();
    }
    return 0;
}
@state(g159, M159.Off)
fn step159() -> u64 {
    g159 = M159.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g160 == M160.Off {
        again159();
        return step160();
    }
    return 0;
}
@state(g160, M160.Off)
fn step160() -> u64 {
    g160 = M160.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g161 == M161.Off {
        again160();
        return step161();
    }
    return 0;
}
@state(g161, M161.Off)
fn step161() -> u64 {
    g161 = M161.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g162 == M162.Off {
        again161();
        return step162();
    }
    return 0;
}
@state(g162, M162.Off)
fn step162() -> u64 {
    g162 = M162.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g163 == M163.Off {
        again162();
        return step163();
    }
    return 0;
}
@state(g163, M163.Off)
fn step163() -> u64 {
    g163 = M163.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g164 == M164.Off {
        again163();
        return step164();
    }
    return 0;
}
@state(g164, M164.Off)
fn step164() -> u64 {
    g164 = M164.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g165 == M165.Off {
        again164();
        return step165();
    }
    return 0;
}
@state(g165, M165.Off)
fn step165() -> u64 {
    g165 = M165.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g166 == M166.Off {
        again165();
        return step166();
    }
    return 0;
}
@state(g166, M166.Off)
fn step166() -> u64 {
    g166 = M166.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g167 == M167.Off {
        again166();
        return step167();
    }
    return 0;
}
@state(g167, M167.Off)
fn step167() -> u64 {
    g167 = M167.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g168 == M168.Off {
        again167();
        return step168();
    }
    return 0;
}
@state(g168, M168.Off)
fn step168() -> u64 {
    g168 = M168.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g169 == M169.Off {
        again168();
        return step169();
    }
    return 0;
}
@state(g169, M169.Off)
fn step169() -> u64 {
    g169 = M169.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g170 == M170.Off {
        again169();
        return step170();
    }
    return 0;
}
@state(g170, M170.Off)
fn step170() -> u64 {
    g170 = M170.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g171 == M171.Off {
        again170();
        return step171();
    }
    return 0;
}
@state(g171, M171.Off)
fn step171() -> u64 {
    g171 = M171.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g172 == M172.Off {
        again171();
        return step172();
    }
    return 0;
}
@state(g172, M172.Off)
fn step172() -> u64 {
    g172 = M172.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g173 == M173.Off {
        again172();
        return step173();
    }
    return 0;
}
@state(g173, M173.Off)
fn step173() -> u64 {
    g173 = M173.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g174 == M174.Off {
        again173();
        return step174();
    }
    return 0;
}
@state(g174, M174.Off)
fn step174() -> u64 {
    g174 = M174.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g175 == M175.Off {
        again174();
        return step175();
    }
    return 0;
}
@state(g175, M175.Off)
fn step175() -> u64 {
    g175 = M175.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g176 == M176.Off {
        again175();
        return step176();
    }
    return 0;
}
@state(g176, M176.Off)
fn step176() -> u64 {
    g176 = M176.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g177 == M177.Off {
        again176();
        return step177();
    }
    return 0;
}
@state(g177, M177.Off)
fn step177() -> u64 {
    g177 = M177.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g178 == M178.Off {
        again177();
        return step178();
    }
    return 0;
}
@state(g178, M178.Off)
fn step178() -> u64 {
    g178 = M178.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g179 == M179.Off {
        again178();
        return step179();
    }
    return 0;
}
@state(g179, M179.Off)
fn step179() -> u64 {
    g179 = M179.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g180 == M180.Off {
        again179();
        return step180();
    }
    return 0;
}
@state(g180, M180.Off)
fn step180() -> u64 {
    g180 = M180.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g181 == M181.Off {
        again180();
        return step181();
    }
    return 0;
}
@state(g181, M181.Off)
fn step181() -> u64 {
    g181 = M181.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g182 == M182.Off {
        again181();
        return step182();
    }
    return 0;
}
@state(g182, M182.Off)
fn step182() -> u64 {
    g182 = M182.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g183 == M183.Off {
        again182();
        return step183();
    }
    return 0;
}
@state(g183, M183.Off)
fn step183() -> u64 {
    g183 = M183.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g184 == M184.Off {
        again183();
        return step184();
    }
    return 0;
}
@state(g184, M184.Off)
fn step184() -> u64 {
    g184 = M184.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g185 == M185.Off {
        again184();
        return step185();
    }
    return 0;
}
@state(g185, M185.Off)
fn step185() -> u64 {
    g185 = M185.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g186 == M186.Off {
        again185();
        return step186();
    }
    return 0;
}
@state(g186, M186.Off)
fn step186() -> u64 {
    g186 = M186.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g187 == M187.Off {
        again186();
        return step187();
    }
    return 0;
}
@state(g187, M187.Off)
fn step187() -> u64 {
    g187 = M187.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g188 == M188.Off {
        again187();
        return step188();
    }
    return 0;
}
@state(g188, M188.Off)
fn step188() -> u64 {
    g188 = M188.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g189 == M189.Off {
        again188();
        return step189();
    }
    return 0;
}
@state(g189, M189.Off)
fn step189() -> u64 {
    g189 = M189.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g190 == M190.Off {
        again189();
        return step190();
    }
    return 0;
}
@state(g190, M190.Off)
fn step190() -> u64 {
    g190 = M190.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g191 == M191.Off {
        again190();
        return step191();
    }
    return 0;
}
@state(g191, M191.Off)
fn step191() -> u64 {
    g191 = M191.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g192 == M192.Off {
        again191();
        return step192();
    }
    return 0;
}
@state(g192, M192.Off)
fn step192() -> u64 {
    g192 = M192.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g193 == M193.Off {
        again192();
        return step193();
    }
    return 0;
}
@state(g193, M193.Off)
fn step193() -> u64 {
    g193 = M193.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g194 == M194.Off {
        again193();
        return step194();
    }
    return 0;
}
@state(g194, M194.Off)
fn step194() -> u64 {
    g194 = M194.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g195 == M195.Off {
        again194();
        return step195();
    }
    return 0;
}
@state(g195, M195.Off)
fn step195() -> u64 {
    g195 = M195.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g196 == M196.Off {
        again195();
        return step196();
    }
    return 0;
}
@state(g196, M196.Off)
fn step196() -> u64 {
    g196 = M196.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g197 == M197.Off {
        again196();
        return step197();
    }
    return 0;
}
@state(g197, M197.Off)
fn step197() -> u64 {
    g197 = M197.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g198 == M198.Off {
        again197();
        return step198();
    }
    return 0;
}
@state(g198, M198.Off)
fn step198() -> u64 {
    g198 = M198.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    if g199 == M199.Off {
        again198();
        return step199();
    }
    return 0;
}
@state(g199, M199.Off)
fn step199() -> u64 {
    g199 = M199.Live;
    if steps < 1000 {
        steps = steps + 1;
    }
    return 0;
}
fn main() -> u64 {
    if g0 == M0.Off {
        step0();
    }
    if steps != 200 || g199 != M199.Live || g100 != M100.Live {
        return 1;
    }
    return 0;
}
