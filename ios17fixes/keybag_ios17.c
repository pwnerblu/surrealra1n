/* iOS 17 AKS legacy bridge — arm64e / A12 (17.0 MH_FILESET) TEST build.
 *
 * Differs from the main ios17-haxx patcher ONLY in the handle remap:
 * this test build chains the existing negative->0 remap with a new
 * 0->-3 remap, reconstructing the iOS 16 "Handle 0 used by pid=... -
 * redirect to -3" compat behaviour that iOS 17's AKS removed (replaced
 * by the "handle 0 requested outside of user session" reject gate that
 * was identified by string-diffing kernel-16.6.1 vs kernel-17.0 inside
 * AppleSEPKeyStore). The state fallback and all discovery / cave /
 * marker machinery are otherwise identical to the main build.
 *
 * Ports the ios17keybagarm64 A10X MH_EXECUTE bridge to arm64e kernels:
 *
 *   1. Chained handle remap at the shared AKS query entry:
 *        if (w2 < 0)  w2 = 0;   (preserved — the -UID / -501 / -6
 *                                sentinels that iOS 16 keybagd never
 *                                creates collapse to the system slot)
 *        if (w2 == 0) w2 = -3;  (NEW — redirect the system-slot id to
 *                                -3 as iOS 16's AKS did internally;
 *                                this is what lets 16.x MKB's save of
 *                                the system bag with EFFACEABLE ROLL
 *                                reach the pre-session system slot
 *                                instead of hitting iOS 17's new
 *                                "outside of user session" reject.)
 *      Net effect: any non-positive incoming handle ends up as -3;
 *      positive handles pass through untouched. The shim preserves
 *      PACIBSP + SUB SP from the native query so the eventual retab
 *      authenticates.
 *
 *   2. Selector-7 state fallback (the RM fix). Selector 7's shared
 *      query returns e00002f0 for handle 0 on iOS 17 because the
 *      primary-user keybag record the shared query looks for does
 *      not exist. Instead of faking success (which would leave the
 *      caller's OUT buffers unpopulated), the `cbnz w0` after the
 *      shared-query call is redirected into a trampoline that
 *      re-invokes the native `state` operation with handle 0. The
 *      native state function populates the scalar OUT buffer and
 *      returns its real status, which the trampoline uses to route
 *      the caller through the SCALAR-success / SUCCESS / ERROR
 *      exits already present in selector 7. Every downstream value
 *      the caller observes is written by native code.
 *
 *   3. Not ported in this build: cache_code / gate_code. iOS 17
 *      arm64e collapsed the cache_helper -> table-scan getter pair
 *      into a single PAC-signed virtual dispatch, so the A10X
 *      table-scan bridge does not fit. Record-admission can be
 *      re-anchored once that redesign is done.
 *
 * arm64e specifics for the state function head: the A10X simple
 * ADRP/ADD pair that materialised the format string was replaced
 * by an ADRP/ADD on x16 feeding AUTDA x16, x17, and a MOV x0, x16.
 * This shifts the "second bl" (the actual state call) from head+0x40
 * to head+0x50 (16 extra bytes), but STATE_CALL semantics are
 * unchanged. state_code is otherwise reused verbatim modulo a
 * single ldr x0, [x27] -> ldr x0, [x28] byte swap (A12 holds the
 * AKS context pointer in x28, as patterns.h selector7_pat[10]
 * confirms).
 *
 * Target: arm64e kernelcaches (MH_EXECUTE and MH_FILESET both
 * accepted). Pattern-based discovery only; no kernel file offsets,
 * VAs, build IDs or UUIDs. See patterns.h for ABI shapes.
 */
#define _POSIX_C_SOURCE 200809L
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <stdbool.h>
#include <string.h>
#include <stdarg.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <inttypes.h>

typedef struct { uint32_t value, mask; } Insn;
#include "patterns.h"
#include "payloads.h"
#define COUNT(a) (sizeof(a)/sizeof((a)[0]))
#define MARKER "AKS_LEGACY_BRIDGE_V2_ZERO_TO_NEG3_TEST"
#define MARKER_MAIN "AKS_LEGACY_BRIDGE_V1_HW_UNVALIDATED"
typedef struct { uint64_t va, size; size_t off; bool exec; char name[17]; } Region;
typedef struct { size_t off, len; uint8_t bytes[2048]; char name[80]; } Edit;
static uint8_t *buf;
static size_t length, slice, slice_size;
static Region seg[64], sec[256];
static size_t nseg, nsec;
static Edit edits[16];
static size_t nedits;
_Noreturn static void die(const char *fmt, ...) {
 va_list ap; va_start(ap,fmt); fputs("error: ",stderr); vfprintf(stderr,fmt,ap);
 va_end(ap); fputc('\n',stderr); exit(1);
}
static void check(bool ok,const char *what) { if(!ok) die("%s",what); }
static bool fits(size_t o,size_t n) { return o<=length && n<=length-o; }
static uint32_t rd(size_t o) {
 check(fits(o,4),"read outside file"); return (uint32_t)buf[o]|(uint32_t)buf[o+1]<<8|(uint32_t)buf[o+2]<<16|(uint32_t)buf[o+3]<<24;
}
static uint64_t rq(size_t o) { return rd(o)|(uint64_t)rd(o+4)<<32; }
static uint32_t be(size_t o) { uint32_t x=rd(o); return (x>>24)|((x>>8)&0xff00)|((x<<8)&0xff0000)|(x<<24); }
static void wr(uint8_t *p,uint32_t w) { for(unsigned i=0;i<4;i++) p[i]=(uint8_t)(w>>(8*i)); }
static bool contains(const void *needle,size_t n) {
 if(n>length) return false;
 for(size_t i=0;i<=length-n;i++) if(!memcmp(buf+i,needle,n)) return true;
 return false;
}
static bool in_region(const Region *r,uint64_t a,size_t n) {
 return a>=r->va && a-r->va<=r->size && n<=r->size-(a-r->va);
}
static size_t offva(uint64_t a,size_t n) {
 for(size_t i=0;i<nseg;i++) if(in_region(&seg[i],a,n)) {
  uint64_t d=a-seg[i].va; check(d<=SIZE_MAX-seg[i].off,"VA offset overflow");
  size_t o=seg[i].off+(size_t)d; check(fits(o,n),"VA not file-backed"); return o;
 }
 die("unmapped VA 0x%016" PRIx64,a); return 0;
}
static bool executable(uint64_t a,size_t n) {
 for(size_t i=0;i<nsec;i++) if(sec[i].exec && in_region(&sec[i],a,n)) return true;
 return false;
}
static void parse(void) {
 slice=0; slice_size=length;
 if(length>=8 && be(0)==0xcafebabe) {
  uint32_t n=be(4); check(n>0 && n<=64 && fits(8,(size_t)n*20),"bad FAT header"); unsigned found=0;
  for(uint32_t i=0;i<n;i++) { size_t p=8+(size_t)i*20;
   if(be(p)==0x0100000c) { slice=be(p+8); slice_size=be(p+12); found++; }
  }
  check(found==1,"expected exactly one ARM64 FAT slice");
 }
 check(fits(slice,slice_size) && slice_size>=32,"bad slice bounds");
 check(rd(slice)==0xfeedfacf && rd(slice+4)==0x0100000c,"expected little-endian ARM64 Mach-O");
 { uint32_t ft=rd(slice+12); check(ft==2 || ft==12,"expected MH_EXECUTE or MH_FILESET kernel"); }
 uint32_t nc=rd(slice+16),cmdbytes=rd(slice+20);
 check(nc<=4096 && cmdbytes<=slice_size-32,"invalid load-command range");
 size_t p=slice+32,end=p+cmdbytes;
 for(uint32_t i=0;i<nc;i++) {
  check(p<=end && end-p>=8,"truncated load command"); uint32_t cmd=rd(p),z=rd(p+4);
  check(z>=8 && z<=end-p,"invalid load-command size");
  if(cmd==0x19) {
   check(z>=72 && nseg<COUNT(seg),"invalid segment");
   uint64_t va=rq(p+24),vsize=rq(p+32),fo=rq(p+40),fs=rq(p+48);
   uint32_t prot=rd(p+60),ns=rd(p+64);
   check(ns<=COUNT(sec)-nsec && ns<=(z-72)/80,"invalid section count");
   check(fs<=vsize && fo<=slice_size && fs<=slice_size-fo,"invalid segment bounds");
   check(va<=UINT64_MAX-vsize,"segment VA overflow");
   Region *r=&seg[nseg++];r->va=va;r->size=fs;r->off=slice+(size_t)fo;r->exec=(prot&4)!=0;memcpy(r->name,buf+p+8,16);
   /* MH_FILESET outer __TEXT_EXEC is left WITHOUT a synthetic section
    * on purpose: real per-kext __TEXT_EXEC segments are registered
    * below from LC_FILESET_ENTRY sub-Mach-Os, so cave() never lands
    * in inter-kext padding (which iOS NX-remaps post-boot). */
   for(uint32_t j=0;j<ns;j++) {
    size_t q=p+72+(size_t)j*80;uint64_t sa=rq(q+32),ss=rq(q+40);uint32_t so=rd(q+48),flags=rd(q+64);
    unsigned type=flags&0xff; if(type==1 || type==0xc || type==0x12 || !ss) continue;
    check(so<=slice_size && ss<=slice_size-so && in_region(r,sa,(size_t)ss),"invalid file-backed section");
    check((uint64_t)so==fo+(sa-va),"inconsistent section address mapping");
    Region *s=&sec[nsec++];s->va=sa;s->size=ss;s->off=slice+so;memcpy(s->name,buf+q,16);s->exec=r->exec && ((flags&0x80000400u)!=0 || !strcmp(s->name,"__text"));
   }
  } else if(cmd==0x80000035u) {
   /* LC_FILESET_ENTRY: descend into the sub-Mach-O and register each
    * of its real __TEXT_EXEC segments as its own executable section. */
   check(z>=32,"invalid fileset entry");
   uint64_t sub_fo=rq(p+16);
   check(sub_fo<=slice_size-32,"fileset sub-Mach-O out of range");
   size_t so=slice+(size_t)sub_fo;
   if(rd(so)!=0xfeedfacf) { p+=z; continue; }
   uint32_t snc=rd(so+16),scb=rd(so+20);
   check(snc<=4096 && scb<=slice_size-32,"invalid sub-Mach-O header");
   size_t sp2=so+32,sene=sp2+scb;
   for(uint32_t k=0;k<snc;k++) {
    check(sp2<=sene && sene-sp2>=8,"truncated sub-Mach-O load command");
    uint32_t scmd=rd(sp2),sz2=rd(sp2+4);
    check(sz2>=8 && sz2<=sene-sp2,"invalid sub-Mach-O load size");
    if(scmd==0x19) {
     check(sz2>=72,"invalid sub segment");
     uint64_t sva=rq(sp2+24),svsz=rq(sp2+32),sfo=rq(sp2+40),sfs=rq(sp2+48);
     uint32_t sprot=rd(sp2+60);
     if((sprot&4) && sfs>0 && !memcmp(buf+sp2+8,"__TEXT_EXEC",12)) {
      check(nsec<COUNT(sec),"section table overflow (fileset)");
      check(sfs<=svsz && sfo<=slice_size && sfs<=slice_size-sfo,"invalid sub segment bounds");
      Region *s=&sec[nsec++];s->va=sva;s->size=sfs;s->off=slice+(size_t)sfo;s->exec=true;
      memcpy(s->name,"__TEXT_EXEC",12);
     }
    }
    sp2+=sz2;
   }
  }
  p+=z;
 }
 check(p==end && nsec>0,"inconsistent Mach-O commands");
}
static bool match(size_t o,const Insn *pat,size_t n) {
 if(n>SIZE_MAX/4 || !fits(o,n*4)) return false;
 for(size_t i=0;i<n;i++) if((rd(o+i*4)&pat[i].mask)!=pat[i].value) return false;
 return true;
}
static uint64_t unique(const char *name,const Insn *pat,size_t n,uint64_t lo,uint64_t hi) {
 unsigned hits=0;uint64_t result=0;
 for(size_t i=0;i<nsec;i++) {
  Region *s=&sec[i];if(!s->exec || s->size<n*4) continue;
  for(size_t d=0;d<=s->size-n*4;d+=4) {
   uint64_t a=s->va+d;if(lo && (a<lo || a>hi || n*4>hi-a)) continue;
   if(match(s->off+d,pat,n)) { result=a;hits++; }
  }
 }
 if(hits!=1) die("%s: expected one semantic match, found %u",name,hits);
 printf("%-27s VA 0x%016" PRIx64 " file +0x%zx\n",name,result,offva(result,n*4));return result;
}
static int64_t signext(uint64_t x,unsigned bits) { return (int64_t)(x^(UINT64_C(1)<<(bits-1)))-(int64_t)(UINT64_C(1)<<(bits-1)); }
static uint64_t target(uint64_t a) {
 uint32_t w=rd(offva(a,4));int64_t d;
 if((w&0x7c000000)==0x14000000) d=signext(w&0x03ffffff,26)*4;
 else if((w&0x7e000000)==0x34000000 || (w&0xff000010)==0x54000000) d=signext((w>>5)&0x7ffff,19)*4;
 else die("unsupported branch for target decoding");
 uint64_t t=a+(uint64_t)d;check(executable(t,4),"branch target is not executable");return t;
}
/* `pair` (ADRP/ADD resolver) was used only for the cache-table
 * cross-check in the full bridge; removed in minimum-viable 17.0. */
static uint32_t branch(uint64_t from,uint64_t to,bool link) {
 int64_t delta=(int64_t)(to-from);check((delta&3)==0 && delta>=-INT64_C(134217728) && delta<INT64_C(134217728),"branch exceeds ARM64 range");
 return (link?0x94000000u:0x14000000u)|((uint32_t)(delta/4)&0x03ffffffu);
}
static void add_edit(const char *name,uint64_t va,const uint8_t *bytes,size_t n) {
 check(n>0 && n<=sizeof(edits[0].bytes) && nedits<COUNT(edits),"edit limit exceeded");
 size_t o=offva(va,n);
 for(size_t i=0;i<nedits;i++) check(o>=edits[i].off+edits[i].len || edits[i].off>=o+n,"overlapping edits");
 Edit *e=&edits[nedits++];e->off=o;e->len=n;memcpy(e->bytes,bytes,n);snprintf(e->name,sizeof e->name,"%s",name);
}
static void edit_word(const char *name,uint64_t a,uint32_t w) { uint8_t p[4];wr(p,w);add_edit(name,a,p,4); }
static uint64_t cave(size_t need,uint64_t anchor) {
 /* Scan every executable __TEXT_EXEC region tracked in sec[] (on an
  * MH_FILESET kernel these are per-kext sub-Mach-O __TEXT_EXECs; on
  * MH_EXECUTE they are per-section). Pick the longest 16-aligned
  * zero run that is within ARM64 direct-branch range of `anchor`.
  * Anchoring this way guarantees:
  *  - the cave lies inside a real kext's __TEXT_EXEC (never in the
  *    inter-entry padding the outer fileset segment pools together
  *    and that iOS 17 NX-remaps after boot), and
  *  - the branch from the query entry reaches it with a direct b. */
 uint64_t best_va=0;size_t best_len=0;unsigned best_hits=0;
 for(size_t i=0;i<nsec;i++) {
  Region *s=&sec[i];if(!s->exec || s->size<need) continue;
  size_t o=s->off,fs=(size_t)s->size,p=0;
  while(p<fs) {
   size_t ss=(p+15)&~(size_t)15;while(ss<fs && buf[o+ss]!=0) ss+=16;if(ss>=fs) break;
   size_t e=ss;while(e<fs && buf[o+e]==0) e++;
   size_t run=e-ss;
   if(run>=need) {
    uint64_t va=s->va+ss;int64_t delta=(int64_t)(va-anchor);
    if(delta>=-INT64_C(134217728) && delta<INT64_C(134217728)) {
     if(run>best_len) { best_len=run;best_va=va;best_hits=1; }
     else if(run==best_len) best_hits++;
    }
   }
   p=e+1;
  }
 }
 check(best_len>=need,"no in-range zero-filled kext __TEXT_EXEC padding large enough for trampolines");
 check(best_hits==1,"multiple equal-length cave candidates; cannot disambiguate");
 printf("%-27s VA 0x%016" PRIx64 " file +0x%zx (%zu of %zu bytes used)\n","payload padding",best_va,offva(best_va,need),need,best_len);return best_va;
}
static uint64_t hash64(const uint8_t *p,size_t n) { uint64_t h=UINT64_C(14695981039346656037);for(size_t i=0;i<n;i++) {h^=p[i];h*=UINT64_C(1099511628211);}return h; }
static size_t emit(uint8_t *p,size_t n,const uint32_t *words,size_t count) { for(size_t i=0;i<count;i++) wr(p+n+4*i,words[i]);return n+count*4; }
static void fix(uint8_t *p,size_t at,uint64_t base,uint64_t to,bool link) { check(!p[at]&&!p[at+1]&&!p[at+2]&&!p[at+3],"nonempty relocation slot");wr(p+at,branch(base+at,to,link)); }
static void load(const char *path) {
 FILE *f=fopen(path,"rb");if(!f) die("open input: %s",strerror(errno));struct stat st;
 check(fstat(fileno(f),&st)==0 && S_ISREG(st.st_mode) && st.st_size>=32 && (uint64_t)st.st_size<=SIZE_MAX,"invalid input file");
 length=(size_t)st.st_size;buf=malloc(length);check(buf!=NULL,"allocation failed");
 check(fread(buf,1,length,f)==length,"input read failed");check(fclose(f)==0,"input close failed");
}
int main(int argc,char **argv) {
 bool dry=argc==3 && !strcmp(argv[1],"--dry-run");
 if((!dry && argc!=3) || (argc>1 && !strcmp(argv[1],"--help"))) {
  fprintf(stderr,"usage: %s --dry-run INPUT\n       %s INPUT NEW_OUTPUT\nExperimental; hardware validation REQUIRED. No emulation.\n",argv[0],argv[0]);return 2;
 }
 const char *input=argv[dry?2:1];load(input);
 check(!contains(MARKER,strlen(MARKER)),"test bridge marker present: refusing to patch twice");
 check(!contains(MARKER_MAIN,strlen(MARKER_MAIN)),"main (V1) bridge marker present: refusing to patch a kernel already patched by ios17-haxx");
 parse();
 check(contains("AppleKeyStoreUserClient",22),"AppleKeyStoreUserClient anchor absent");
 printf("AKS iOS17 bridge TEST (neg->0 + 0->-3 chained remap + state fallback) — HARDWARE UNVALIDATED\n");
 printf("Input: %s (%zu bytes), FNV1a64=%016" PRIx64 "\n",input,length,hash64(buf,length));
 /* --- Discover call graph via selector 7 --- */
 uint64_t s7=unique("selector 7",selector7_pat,COUNT(selector7_pat),0,0);
 uint64_t query_call=0,scalar=0;
 for(size_t i=0;i<COUNT(selector7_pat);i++) {
  uint64_t a=s7+i*4;uint32_t w=rd(offva(a,4));
  if(w==0x528000e1u) check(rd(offva(a+4,4))>>26==0x25,"selector resolver call absent");
  if(w==0x52800003u) query_call=a+4;
  if(w==0xb940b3e1u) {
   check((rd(offva(a+12,4))&0xff00001fu)==0x34000000u,"scalar success branch absent");
   scalar=target(a+12);
  }
 }
 check(query_call && scalar,"selector-7 call graph incomplete");
 uint64_t query=target(query_call);
 check(match(offva(query,sizeof(query_head_pat)/sizeof(Insn)*4),query_head_pat,COUNT(query_head_pat)),"shared query ABI mismatch");
 check(rd(offva(query,4))==0xd503237fu && rd(offva(query+4,4))==0xd10203ffu,"query entry not pacibsp+sub-sp");
 /* err_branch: the cbnz w0 immediately after selector 7's shared-query call. */
 uint64_t err_branch=query_call+8;
 check((rd(offva(err_branch,4))&0xff00001fu)==0x35000000u,"query failure branch ABI mismatch");
 uint64_t err=target(err_branch);
 /* Scalar continuation shape — identical in A10X and 17.0 A12 selector 7. */
 static const uint32_t scalar_shape[]={0x52800013u,0xb940e3e8u,0xf94026a9u,0xf9000128u};
 for(size_t i=0;i<COUNT(scalar_shape);i++) check(rd(offva(scalar+4*i,4))==scalar_shape[i],"scalar-output continuation ABI mismatch");
 /* State function: match the re-anchored PAC prologue; the native state
  * call we re-dispatch into is at state + 0x50 (shifted by four inserted
  * PAC-materialisation instructions vs the A10X +0x40). */
 uint64_t state=unique("separate state operation",state_head_pat,COUNT(state_head_pat),0,0);
 check(rd(offva(state,4))==0xd503237fu && rd(offva(state+4,4))==0xd100c3ffu,"state entry not pacibsp+sub-sp");
 check((rd(offva(state+STATE_SECOND_BL_OFF,4))&0xfc000000u)==0x94000000u,"state second bl not at expected offset");
 printf("%-27s VA 0x%016" PRIx64 "\n","shared query",query);
 printf("%-27s VA 0x%016" PRIx64 "\n","state operation",state);
 printf("%-27s VA 0x%016" PRIx64 "  (cbnz after selector7 shared query)\n","err_branch",err_branch);
 printf("%-27s VA 0x%016" PRIx64 "  (shared query error exit)\n","err exit",err);
 printf("%-27s VA 0x%016" PRIx64 "  (selector7 scalar success)\n","scalar continuation",scalar);
 /* --- Emit payload: remap shim, state fallback, pacibsp entry stub, marker --- */
 uint8_t payload[1024]={0};size_t pos=0;
 size_t ro=pos;pos=emit(payload,pos,remap_code,COUNT(remap_code));
 size_t so=pos;pos=emit(payload,pos,state_code,COUNT(state_code));
 size_t qorig=pos;
 wr(payload+pos,rd(offva(query,4)));     pos+=4;   /* pacibsp */
 wr(payload+pos,rd(offva(query+4,4)));   pos+=4;   /* sub sp, sp, #imm */
 pos+=4;                                           /* reloc slot: b query+8 */
 memcpy(payload+pos,MARKER,sizeof(MARKER));pos+=sizeof(MARKER);pos=(pos+15)&~(size_t)15;
 uint64_t cv=cave(pos,query);
 /* Wire the remap tail to re-enter the (unbridged, native) query at qorig. */
 fix(payload,ro+REMAP_TAIL,cv,cv+qorig,false);
 /* Wire the state fallback's own relocations. */
 fix(payload,so+STATE_CALL,   cv,state,             true);    /* bl native state */
 fix(payload,so+STATE_SCALAR, cv,scalar,            false);   /* b scalar success */
 fix(payload,so+STATE_SUCCESS,cv,err_branch+4,      false);   /* b common success */
 fix(payload,so+STATE_ERROR,  cv,err,               false);   /* b original err exit */
 /* Wire the pacibsp entry stub's tail back to query+8. */
 fix(payload,qorig+8,cv,query+8,false);
 add_edit("executable bridge payload",cv,payload,pos);
 /* Two entry edits: query entry -> widened remap shim;
  *                  selector7 err_branch -> state fallback trampoline. */
 edit_word("remap negative handle + entry",query,     branch(query,     cv+ro,false));
 edit_word("selector7 state fallback",     err_branch,branch(err_branch,cv+so,false));
 for(size_t i=0;i<nedits;i++) {
  Edit *e=&edits[i];printf("EDIT %-43s file +0x%zx length %zu",e->name,e->off,e->len);
  if(e->len==4) printf(" %08" PRIx32 " -> %08" PRIx32,rd(e->off),(uint32_t)e->bytes[0]|(uint32_t)e->bytes[1]<<8|(uint32_t)e->bytes[2]<<16|(uint32_t)e->bytes[3]<<24);
  putchar('\n');
 }
 if(dry) {puts("DRY RUN: all discovery, ABI, branch-range and padding checks passed; no output written.");free(buf);return 0;}
 for(size_t i=0;i<nedits;i++) memcpy(buf+edits[i].off,edits[i].bytes,edits[i].len);
 int fd=open(argv[2],O_WRONLY|O_CREAT|O_EXCL,0644);if(fd<0) die("create new output: %s",strerror(errno));
 size_t done=0;while(done<length) {
  ssize_t n=write(fd,buf+done,length-done);if(n<0 && errno==EINTR) continue;
  if(n<=0) {int saved=errno;close(fd);unlink(argv[2]);die("write output: %s",strerror(saved));}done+=(size_t)n;
 }
 if(fsync(fd)!=0) {int saved=errno;close(fd);unlink(argv[2]);die("sync output: %s",strerror(saved));}
 if(close(fd)!=0) {unlink(argv[2]);die("close output failed");}
 printf("Output: %s (%zu bytes), FNV1a64=%016" PRIx64 "\n",argv[2],length,hash64(buf,length));
 puts("STATIC PATCH CREATED. Hardware validation REQUIRED; no ARM64 code was executed/emulated.");free(buf);return 0;
}
