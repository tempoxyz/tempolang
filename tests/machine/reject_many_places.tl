// Rejects (264): a call's stored-state summary keeps each of 150 places
// (past the first 64-bit word): touch149 stores g149 Live, so after it
// g149 may be Live and need149's @state(g149, M149.Off) fails; touch148's
// store of g148 leaves g149 as tested.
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
fn touch148() -> u64 {
    if g148 == M148.Off {
        g148 = M148.Live;
    }
    return 0;
}
fn touch149() -> u64 {
    if g149 == M149.Off {
        g149 = M149.Live;
    }
    return 0;
}
@state(g149, M149.Off)
fn need149() -> u64 {
    g149 = M149.Live;
    return 0;
}
fn main() -> u64 {
    if g149 == M149.Off {
        touch148();
        need149();
    }
    if g149 == M149.Off {
        touch149();
        need149();
    }
    return 0;
}
