// Counters past the 128th: capck.tl once tracked only the first 128
// @capacity counters per callee (two words of bits), and a callee storing
// any later counter havocked every later one at its call sites, so a room
// check on n150 did not survive a call that only stores n199. The bits are
// now sized to the program's counters (200 here, 4 words a function).
// Runs: exit 2
const CAP = 4;
var q: [u64; CAP];
@capacity(CAP, drop) var n0: u64; @capacity(CAP, drop) var n1: u64; @capacity(CAP, drop) var n2: u64; @capacity(CAP, drop) var n3: u64; @capacity(CAP, drop) var n4: u64; @capacity(CAP, drop) var n5: u64; @capacity(CAP, drop) var n6: u64; @capacity(CAP, drop) var n7: u64;
@capacity(CAP, drop) var n8: u64; @capacity(CAP, drop) var n9: u64; @capacity(CAP, drop) var n10: u64; @capacity(CAP, drop) var n11: u64; @capacity(CAP, drop) var n12: u64; @capacity(CAP, drop) var n13: u64; @capacity(CAP, drop) var n14: u64; @capacity(CAP, drop) var n15: u64;
@capacity(CAP, drop) var n16: u64; @capacity(CAP, drop) var n17: u64; @capacity(CAP, drop) var n18: u64; @capacity(CAP, drop) var n19: u64; @capacity(CAP, drop) var n20: u64; @capacity(CAP, drop) var n21: u64; @capacity(CAP, drop) var n22: u64; @capacity(CAP, drop) var n23: u64;
@capacity(CAP, drop) var n24: u64; @capacity(CAP, drop) var n25: u64; @capacity(CAP, drop) var n26: u64; @capacity(CAP, drop) var n27: u64; @capacity(CAP, drop) var n28: u64; @capacity(CAP, drop) var n29: u64; @capacity(CAP, drop) var n30: u64; @capacity(CAP, drop) var n31: u64;
@capacity(CAP, drop) var n32: u64; @capacity(CAP, drop) var n33: u64; @capacity(CAP, drop) var n34: u64; @capacity(CAP, drop) var n35: u64; @capacity(CAP, drop) var n36: u64; @capacity(CAP, drop) var n37: u64; @capacity(CAP, drop) var n38: u64; @capacity(CAP, drop) var n39: u64;
@capacity(CAP, drop) var n40: u64; @capacity(CAP, drop) var n41: u64; @capacity(CAP, drop) var n42: u64; @capacity(CAP, drop) var n43: u64; @capacity(CAP, drop) var n44: u64; @capacity(CAP, drop) var n45: u64; @capacity(CAP, drop) var n46: u64; @capacity(CAP, drop) var n47: u64;
@capacity(CAP, drop) var n48: u64; @capacity(CAP, drop) var n49: u64; @capacity(CAP, drop) var n50: u64; @capacity(CAP, drop) var n51: u64; @capacity(CAP, drop) var n52: u64; @capacity(CAP, drop) var n53: u64; @capacity(CAP, drop) var n54: u64; @capacity(CAP, drop) var n55: u64;
@capacity(CAP, drop) var n56: u64; @capacity(CAP, drop) var n57: u64; @capacity(CAP, drop) var n58: u64; @capacity(CAP, drop) var n59: u64; @capacity(CAP, drop) var n60: u64; @capacity(CAP, drop) var n61: u64; @capacity(CAP, drop) var n62: u64; @capacity(CAP, drop) var n63: u64;
@capacity(CAP, drop) var n64: u64; @capacity(CAP, drop) var n65: u64; @capacity(CAP, drop) var n66: u64; @capacity(CAP, drop) var n67: u64; @capacity(CAP, drop) var n68: u64; @capacity(CAP, drop) var n69: u64; @capacity(CAP, drop) var n70: u64; @capacity(CAP, drop) var n71: u64;
@capacity(CAP, drop) var n72: u64; @capacity(CAP, drop) var n73: u64; @capacity(CAP, drop) var n74: u64; @capacity(CAP, drop) var n75: u64; @capacity(CAP, drop) var n76: u64; @capacity(CAP, drop) var n77: u64; @capacity(CAP, drop) var n78: u64; @capacity(CAP, drop) var n79: u64;
@capacity(CAP, drop) var n80: u64; @capacity(CAP, drop) var n81: u64; @capacity(CAP, drop) var n82: u64; @capacity(CAP, drop) var n83: u64; @capacity(CAP, drop) var n84: u64; @capacity(CAP, drop) var n85: u64; @capacity(CAP, drop) var n86: u64; @capacity(CAP, drop) var n87: u64;
@capacity(CAP, drop) var n88: u64; @capacity(CAP, drop) var n89: u64; @capacity(CAP, drop) var n90: u64; @capacity(CAP, drop) var n91: u64; @capacity(CAP, drop) var n92: u64; @capacity(CAP, drop) var n93: u64; @capacity(CAP, drop) var n94: u64; @capacity(CAP, drop) var n95: u64;
@capacity(CAP, drop) var n96: u64; @capacity(CAP, drop) var n97: u64; @capacity(CAP, drop) var n98: u64; @capacity(CAP, drop) var n99: u64; @capacity(CAP, drop) var n100: u64; @capacity(CAP, drop) var n101: u64; @capacity(CAP, drop) var n102: u64; @capacity(CAP, drop) var n103: u64;
@capacity(CAP, drop) var n104: u64; @capacity(CAP, drop) var n105: u64; @capacity(CAP, drop) var n106: u64; @capacity(CAP, drop) var n107: u64; @capacity(CAP, drop) var n108: u64; @capacity(CAP, drop) var n109: u64; @capacity(CAP, drop) var n110: u64; @capacity(CAP, drop) var n111: u64;
@capacity(CAP, drop) var n112: u64; @capacity(CAP, drop) var n113: u64; @capacity(CAP, drop) var n114: u64; @capacity(CAP, drop) var n115: u64; @capacity(CAP, drop) var n116: u64; @capacity(CAP, drop) var n117: u64; @capacity(CAP, drop) var n118: u64; @capacity(CAP, drop) var n119: u64;
@capacity(CAP, drop) var n120: u64; @capacity(CAP, drop) var n121: u64; @capacity(CAP, drop) var n122: u64; @capacity(CAP, drop) var n123: u64; @capacity(CAP, drop) var n124: u64; @capacity(CAP, drop) var n125: u64; @capacity(CAP, drop) var n126: u64; @capacity(CAP, drop) var n127: u64;
@capacity(CAP, drop) var n128: u64; @capacity(CAP, drop) var n129: u64; @capacity(CAP, drop) var n130: u64; @capacity(CAP, drop) var n131: u64; @capacity(CAP, drop) var n132: u64; @capacity(CAP, drop) var n133: u64; @capacity(CAP, drop) var n134: u64; @capacity(CAP, drop) var n135: u64;
@capacity(CAP, drop) var n136: u64; @capacity(CAP, drop) var n137: u64; @capacity(CAP, drop) var n138: u64; @capacity(CAP, drop) var n139: u64; @capacity(CAP, drop) var n140: u64; @capacity(CAP, drop) var n141: u64; @capacity(CAP, drop) var n142: u64; @capacity(CAP, drop) var n143: u64;
@capacity(CAP, drop) var n144: u64; @capacity(CAP, drop) var n145: u64; @capacity(CAP, drop) var n146: u64; @capacity(CAP, drop) var n147: u64; @capacity(CAP, drop) var n148: u64; @capacity(CAP, drop) var n149: u64; @capacity(CAP, drop) var n150: u64; @capacity(CAP, drop) var n151: u64;
@capacity(CAP, drop) var n152: u64; @capacity(CAP, drop) var n153: u64; @capacity(CAP, drop) var n154: u64; @capacity(CAP, drop) var n155: u64; @capacity(CAP, drop) var n156: u64; @capacity(CAP, drop) var n157: u64; @capacity(CAP, drop) var n158: u64; @capacity(CAP, drop) var n159: u64;
@capacity(CAP, drop) var n160: u64; @capacity(CAP, drop) var n161: u64; @capacity(CAP, drop) var n162: u64; @capacity(CAP, drop) var n163: u64; @capacity(CAP, drop) var n164: u64; @capacity(CAP, drop) var n165: u64; @capacity(CAP, drop) var n166: u64; @capacity(CAP, drop) var n167: u64;
@capacity(CAP, drop) var n168: u64; @capacity(CAP, drop) var n169: u64; @capacity(CAP, drop) var n170: u64; @capacity(CAP, drop) var n171: u64; @capacity(CAP, drop) var n172: u64; @capacity(CAP, drop) var n173: u64; @capacity(CAP, drop) var n174: u64; @capacity(CAP, drop) var n175: u64;
@capacity(CAP, drop) var n176: u64; @capacity(CAP, drop) var n177: u64; @capacity(CAP, drop) var n178: u64; @capacity(CAP, drop) var n179: u64; @capacity(CAP, drop) var n180: u64; @capacity(CAP, drop) var n181: u64; @capacity(CAP, drop) var n182: u64; @capacity(CAP, drop) var n183: u64;
@capacity(CAP, drop) var n184: u64; @capacity(CAP, drop) var n185: u64; @capacity(CAP, drop) var n186: u64; @capacity(CAP, drop) var n187: u64; @capacity(CAP, drop) var n188: u64; @capacity(CAP, drop) var n189: u64; @capacity(CAP, drop) var n190: u64; @capacity(CAP, drop) var n191: u64;
@capacity(CAP, drop) var n192: u64; @capacity(CAP, drop) var n193: u64; @capacity(CAP, drop) var n194: u64; @capacity(CAP, drop) var n195: u64; @capacity(CAP, drop) var n196: u64; @capacity(CAP, drop) var n197: u64; @capacity(CAP, drop) var n198: u64; @capacity(CAP, drop) var n199: u64;

// A drop insert on n199, the last bit of the fourth word.
fn bump(v: u64) -> u64 {
    if n199 < CAP {
        n199 = n199 + 1;
    }
    return v;
}
// bump one call further away: its bits reach put through via.
fn via(v: u64) -> u64 {
    return bump(v);
}
fn put(v: u64) -> u64 {
    // A fact read before a call in the same condition (cy_stale).
    if n150 != CAP && via(v) == v {
        q[n150] = v;
        n150 = n150 + 1;
    }
    // A fact across a call statement (cy_after).
    if n150 < CAP {
        via(v);
        q[n150] = v;
        n150 = n150 + 1;
    }
    return n150;
}
fn main() -> u64 { return put(1); }
@legacy;
