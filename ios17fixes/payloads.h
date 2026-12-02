/* Generated from payloads.S; external branches are relocation slots.
 * Extended for iOS 17: adds remap_code shim.
 * TEST BUILD: chains negative->0 (boot-path preservation) with an extra
 * 0->-3 remap that reconstructs the iOS 16 "Handle 0 used by pid=... -
 * redirect to -3" compat behaviour that iOS 17's AKS removed in favour
 * of the new "handle 0 requested outside of user session" reject gate.
 * -3 is the legacy system-keybag slot id that iOS 16's AKS internally
 * redirected handle 0 to; iOS 17 no longer performs that remap, so the
 * pre-session daemons (keybagd, restored_external, 16.x MKB) now hit
 * the reject gate on every save-system-bag / shared-query path. Doing
 * the remap in userspace (at the caller-side shared-query entry) means
 * the native AKS never sees a bare 0 from a pre-session caller. */
static const uint32_t query_code[] = {
  0xd10143ffu,   0xa90007e0u,   0xa9010fe2u,   0xa90217e4u,
  0xa9037bfdu,   0x00000000u,   0x52805e09u,   0x72bc0009u,
  0x6b09001fu,   0x54000221u,   0xb94013e8u,   0x3100191fu,
  0x540001c1u,   0xf94013e9u,   0xb4000189u,   0xf9400129u,
  0xb5000149u,   0xf94017e9u,   0xb4000109u,   0xb9400129u,
  0x350000c9u,   0xa94007e0u,   0xa9410fe2u,   0xa94217e4u,
  0x52800002u,   0x00000000u,   0xa9437bfdu,   0x910143ffu,
  0xd65f03c0u,
};
#define QUERY_CALL1 20u
#define QUERY_CALL2 100u
static const uint32_t cache_code[] = {
  0xd10103ffu,   0xa90007e0u,   0xa9010fe2u,   0xa90217e4u,
  0xa9037bfdu,   0x00000000u,   0x3100041fu,   0x54000121u,
  0xb94003e8u,   0x3100191fu,   0x540000c1u,   0xa94007e0u,
  0xa9410fe2u,   0xa94217e4u,   0x52800000u,   0x00000000u,
  0xa9437bfdu,   0x910103ffu,   0xd65f03c0u,
};
#define CACHE_CALL1 20u
#define CACHE_CALL2 60u
static const uint32_t gate_code[] = {
  0x35000076u,   0x710002dfu,   0x00000000u,   0x31001adfu,
  0x00000000u,
};
#define GATE_LEGACY 8u
#define GATE_NATIVE 16u
/* Selector-7 state fallback (arm64e / A12 build). Unchanged from the
 * main ios17-haxx build — the state_code behaviour is independent of
 * the handle-0 remap. See the main patcher's comment block. */
static const uint32_t state_code[] = {
  0x34000280u,   0x52805e09u,   0x72bc0009u,   0x6b09001fu,
  0x54000221u,   0xb940bfe2u,   0x34000082u,   0x3100185fu,
  0x540001a1u,   0x52800002u,   0xf9400380u,   0xaa1403e1u,
  0x12800003u,   0x910383e4u,   0xd2800005u,   0x52800006u,
  0x00000000u,   0xaa0003f3u,   0x35000060u,   0x00000000u,
  0x00000000u,   0x00000000u,
};
#define STATE_CALL 64u
#define STATE_ERROR 84u
#define STATE_SCALAR 76u
#define STATE_SUCCESS 80u

/* iOS 17 bag-info handle remap — TEST build (negative->0 + 0->-3):
 *
 *   if (w2 < 0)           w2 = 0;   (preserved: boot-path remap of the
 *                                    -UID / -501 / -6 sentinels that
 *                                    iOS 16 keybagd never creates)
 *   if (w2 == 0)          w2 = -3;  (NEW: reconstruct iOS 16's
 *                                    "Handle 0 ... redirect to -3"
 *                                    compat behaviour, now that iOS 17
 *                                    rejects handle 0 outside a user
 *                                    session instead of remapping it)
 *   then unconditionally branch into the (optionally bridged) query.
 *
 * Chain semantics:
 *   w2 < 0  ->  0  ->  -3    (any negative sentinel ends up at -3)
 *   w2 == 0 ->  -3           (direct 0 gets the system-bag slot)
 *   w2 > 0  ->  (unchanged)  (real per-user slot ids pass through)
 *
 * Instruction layout (each slot indexed by file offset / 4):
 *   0: cmp  w2, #0
 *   1: b.lt neg_label           ; negative -> handled by neg path
 *   2: b.eq zero_fix            ; zero -> handled by zero_fix path
 *   3: b    tail                ; positive -> straight to tail
 *   4: mov  x2, #0              ; neg_label: collapse negative to 0,
 *                               ;            then FALL THROUGH into
 *                               ;            zero_fix so the resulting
 *                               ;            0 becomes -3 as well.
 *   5: movn w2, #2              ; zero_fix: w2 = ~2 = 0xfffffffd = -3
 *                               ;           then fall through to tail
 *   6: b    query_tr            ; tail: relocation slot filled by fix()
 *                               ;       with branch to (bridged) query
 */
static const uint32_t remap_code[] = {
  0x7100005fu,   /* cmp  w2, #0                                     */
  0x5400006bu,   /* b.lt  neg_label (+0xc)                          */
  0x54000060u,   /* b.eq  zero_fix  (+0xc)                          */
  0x14000003u,   /* b     tail      (+0xc)                          */
  0xaa1f03e2u,   /* mov  x2, #0     (neg_label, falls into zero_fix)*/
  0x12800042u,   /* movn w2, #2     (zero_fix: w2=-3, falls into tail)*/
  0x00000000u,   /* b    query_tr   (tail; relocation slot)         */
};
#define REMAP_TAIL 24u
