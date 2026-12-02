/* ARM64 semantic signatures. PC-relative immediates are masked.
 * Frame/record offsets are ABI constraints, never kernel file offsets. */
static const Insn selector7_pat[] = {
 {0x12800008u, 0xffffffffu}, /* mov w8, #-1 */
 {0xb900bfe8u, 0xffffffffu}, /* str w8, [sp, #0xbc] */
 {0xf94012a8u, 0xffffffffu}, /* ldr x8, [x21, #0x20] */
 {0xb9400102u, 0xffffffffu}, /* ldr w2, [x8] */
 {0x9102f3e3u, 0xffffffffu}, /* add x3, sp, #0xbc */
 {0xaa1603e0u, 0xffffffffu}, /* mov x0, x22 */
 {0x528000e1u, 0xffffffffu}, /* mov w1, #7 */
 {0x94000000u, 0xfc000000u}, /* bl  */
 {0xaa0003f3u, 0xffffffffu}, /* mov x19, x0 */
 {0x35000000u, 0xff00001fu}, /* cbnz w0,  */
 {0xf9400000u, 0xfffffc1fu}, /* ldr x0, [xN] (x27 on A10X, x28 on A12) */
 {0xb940bfe2u, 0xffffffffu}, /* ldr w2, [sp, #0xbc] */
 {0x910303e4u, 0xffffffffu}, /* add x4, sp, #0xc0 */
 {0x9102c3e5u, 0xffffffffu}, /* add x5, sp, #0xb0 */
 {0xaa1403e1u, 0xffffffffu}, /* mov x1, x20 */
 {0x52800003u, 0xffffffffu}, /* mov w3, #0 */
 {0x94000000u, 0xfc000000u}, /* bl  */
 {0xaa0003f3u, 0xffffffffu}, /* mov x19, x0 */
 {0x35000000u, 0xff00001fu}, /* cbnz w0,  */
 {0xf94063e0u, 0xffffffffu}, /* ldr x0, [sp, #0xc0] */
 {0xb940b3e1u, 0xffffffffu}, /* ldr w1, [sp, #0xb0] */
 {0x910383e2u, 0xffffffffu}, /* add x2, sp, #0xe0 */
 {0x94000000u, 0xfc000000u}, /* bl  */
 {0x34000000u, 0xff00001fu}, /* cbz w0,  */
 {0x52980153u, 0xffffffffu}, /* mov w19, #0xc00a */
 {0x72bc00f3u, 0xffffffffu}, /* movk w19, #0xe007, lsl #16 */
};
static const Insn query_head_pat[] = {
 {0xd503237fu, 0xffffffffu}, /* pacibsp */
 {0xd10203ffu, 0xffffffffu}, /* sub sp, sp, #0x80 */
 {0xa90367fau, 0xffffffffu}, /* stp x26, x25, [sp, #0x30] */
 {0xa9045ff8u, 0xffffffffu}, /* stp x24, x23, [sp, #0x40] */
 {0xa90557f6u, 0xffffffffu}, /* stp x22, x21, [sp, #0x50] */
 {0xa9064ff4u, 0xffffffffu}, /* stp x20, x19, [sp, #0x60] */
 {0xa9077bfdu, 0xffffffffu}, /* stp x29, x30, [sp, #0x70] */
 {0x9101c3fdu, 0xffffffffu}, /* add x29, sp, #0x70 */
 {0x52805795u, 0xffffffffu}, /* mov w21, #0x2bc */
 {0x72bc0015u, 0xffffffffu}, /* movk w21, #0xe000, lsl #16 */
 {0xb4000004u, 0xff00001fu}, /* cbz x4,  */
 {0xaa0503f6u, 0xffffffffu}, /* mov x22, x5 */
 {0xb4000005u, 0xff00001fu}, /* cbz x5,  */
 {0xaa0403f7u, 0xffffffffu}, /* mov x23, x4 */
 {0xaa0303f3u, 0xffffffffu}, /* mov x19, x3 */
 {0xaa0203f4u, 0xffffffffu}, /* mov x20, x2 */
 {0xaa0103f9u, 0xffffffffu}, /* mov x25, x1 */
 {0xaa0003f8u, 0xffffffffu}, /* mov x24, x0 */
 {0xb941dc08u, 0xffffffffu}, /* ldr w8, [x0, #0x1dc] */
 {0x35000008u, 0xff00001fu}, /* cbnz w8,  */
 {0xaa1803e0u, 0xffffffffu}, /* mov x0, x24 */
 {0xaa1403e1u, 0xffffffffu}, /* mov x1, x20 */
 {0xaa1303e2u, 0xffffffffu}, /* mov x2, x19 */
 {0xaa1703e3u, 0xffffffffu}, /* mov x3, x23 */
 {0xaa1603e4u, 0xffffffffu}, /* mov x4, x22 */
 /* iOS 17 A12: compiler dropped the mov x5,#0 that preceded the bl here;
  * cache_helper still lives at the pattern's trailing bl. */
 {0x94000000u, 0xfc000000u}, /* bl  */
};
/* state function head, iOS 17.0 arm64e (A12):
 * identical shuffling prologue to the arm64 reference BUT the simple
 * adrp/add pair that materialized the format-string argument has been
 * replaced by an ADRP+ADD on x16 feeding a PAC-authenticated address
 * (autda x16, x17 keyed by a per-site discriminator). The register
 * finally transferred into x0 is now x16 instead of the arm64 ref's
 * direct adrp x0. The second bl (the actual state call) that the
 * bridge dispatches into has shifted from offset 0x40 to 0x50 as a
 * result of the four inserted PAC-materialisation instructions. */
static const Insn state_head_pat[] = {
 {0xd503237fu, 0xffffffffu}, /* pacibsp */
 {0xd100c3ffu, 0xffffffffu}, /* sub sp, sp, #0x30 */
 {0xa9014ff4u, 0xffffffffu}, /* stp x20, x19, [sp, #0x10] */
 {0xa9027bfdu, 0xffffffffu}, /* stp x29, x30, [sp, #0x20] */
 {0x910083fdu, 0xffffffffu}, /* add x29, sp, #0x20 */
 {0xaa0403e7u, 0xffffffffu}, /* mov x7, x4 */
 {0xaa0303e4u, 0xffffffffu}, /* mov x4, x3 */
 {0xaa0203f3u, 0xffffffffu}, /* mov x19, x2 */
 {0xaa0103e2u, 0xffffffffu}, /* mov x2, x1 */
 {0xaa0003f4u, 0xffffffffu}, /* mov x20, x0 */
 {0x910023e8u, 0xffffffffu}, /* add x8, sp, #8 */
 {0xa9007fe8u, 0xffffffffu}, /* stp x8, xzr, [sp] */
 {0x90000010u, 0x9f00001fu}, /* adrp x16, (fmt page) */
 {0x91000210u, 0xffc003ffu}, /* add x16, x16, #imm */
 {0xd2800011u, 0xffe0001fu}, /* mov x17, #disc (PAC discriminator) */
 {0xdac10230u, 0xffffffffu}, /* autda x16, x17 */
 {0xaa1003e0u, 0xffffffffu}, /* mov x0, x16 (feed authed ptr to call) */
 {0xd2800001u, 0xffffffffu}, /* mov x1, #0 */
 {0xaa1303e3u, 0xffffffffu}, /* mov x3, x19 */
 {0x94000000u, 0xfc000000u}, /* bl  (snprintf-ish prep) */
 {0x94000000u, 0xfc000000u}, /* bl  (THE state call — STATE_CALL target) */
 {0x35000000u, 0xff00001fu}, /* cbnz w0,  */
 {0xf94007e2u, 0xffffffffu}, /* ldr x2, [sp, #8] */
};
#define STATE_SECOND_BL_OFF 0x50u  /* file offset of the state bl inside this head */
static const Insn cache_head_pat[] = {
 {0xd503237fu, 0xffffffffu}, /* pacibsp */
 {0xd10203ffu, 0xffffffffu}, /* sub sp, sp, #0x80 */
 {0xa90367fau, 0xffffffffu}, /* stp x26, x25, [sp, #0x30] */
 {0xa9045ff8u, 0xffffffffu}, /* stp x24, x23, [sp, #0x40] */
 {0xa90557f6u, 0xffffffffu}, /* stp x22, x21, [sp, #0x50] */
 {0xa9064ff4u, 0xffffffffu}, /* stp x20, x19, [sp, #0x60] */
 {0xa9077bfdu, 0xffffffffu}, /* stp x29, x30, [sp, #0x70] */
 {0x9101c3fdu, 0xffffffffu}, /* add x29, sp, #0x70 */
 {0xaa0303f3u, 0xffffffffu}, /* mov x19, x3 */
 {0xaa0203f4u, 0xffffffffu}, /* mov x20, x2 */
 {0xd2800017u, 0xffffffffu}, /* mov x23, #0 */
 {0x5280002au, 0xffffffffu}, /* mov w10, #1 */
 {0x52801f88u, 0xffffffffu}, /* mov w8, #0xfc */
 {0x90000018u, 0x9f00001fu}, /* adrp x24,  */
 {0x912c3318u, 0xffffffffu}, /* add x24, x24, #0xb0c */
 {0xaa0a03e9u, 0xffffffffu}, /* mov x9, x10 */
 {0x9b0862f5u, 0xffffffffu}, /* madd x21, x23, x8, x24 */
 {0xb8404eaau, 0xffffffffu}, /* ldr w10, [x21, #4]! */
 {0x6b00015fu, 0xffffffffu}, /* cmp w10, w0 */
 {0x54000000u, 0xff00001fu}, /* b.eq  */
 {0x5280000au, 0xffffffffu}, /* mov w10, #0 */
 {0x52800037u, 0xffffffffu}, /* mov w23, #1 */
 {0x37000009u, 0xfff8001fu}, /* tbnz w9, #0,  */
 {0x12800000u, 0xffffffffu}, /* mov w0, #-1 */
 {0x14000000u, 0xfc000000u}, /* b  */
};
static const Insn gate_pat[] = {
 {0xb842a3f6u, 0xffffffffu}, /* ldur w22, [sp, #0x2a] */
 {0x31001adfu, 0xffffffffu}, /* cmn w22, #6 */
 {0x12800128u, 0xffffffffu}, /* mov w8, #-0xa */
 {0x7a4812c4u, 0xffffffffu}, /* ccmp w22, w8, #4, ne */
 {0xf94007e8u, 0xffffffffu}, /* ldr x8, [sp, #8] */
 {0xfa40d900u, 0xffffffffu}, /* ccmp x8, #0, #0, le */
 {0x54000001u, 0xff00001fu}, /* b.ne  */
};
static const Insn populate_call_pat[] = {
 {0xf94002e0u, 0xffffffffu}, /* ldr x0, [x23] */
 {0xb94002c1u, 0xffffffffu}, /* ldr w1, [x22] */
 {0x94000000u, 0xfc000000u}, /* bl  */
};
