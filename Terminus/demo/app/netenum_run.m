// NetEnum core: read-only enumeration of kernel TCP/UDP PCB metadata.
//
// This file intentionally uses krw_kreadbuf only.  It never calls any kernel
// write primitive, never installs an exception port, and never touches
// SpringBoard.  All structural offsets are verified against live kernel
// objects before the enumeration starts; on any ambiguity it fails closed.

#import <Foundation/Foundation.h>
#import <mach/mach.h>
#if __has_include(<libproc.h>)
#import <libproc.h>
#endif
#import <sys/sysctl.h>
#import <string.h>
#import <stdlib.h>
#import "krw.h"
#import "krw_private.h"
#import "demo_target.h"
#import "netenum_config.h"
#import "netenum_run.h"

// ---------------------------------------------------------------------------
// Logging
// ---------------------------------------------------------------------------

static void NELog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void NELog(NSString *format, ...)
{
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[netenum] %@", line);

    static NSFileHandle *handle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:
            @"Documents/NetEnum.log"];
        if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
            [[NSFileManager defaultManager] createFileAtPath:path
                contents:nil attributes:nil];
        }
        handle = [NSFileHandle fileHandleForWritingAtPath:path];
        [handle seekToEndOfFile];
    });
    @try {
        [handle writeData:[[line stringByAppendingString:@"\n"]
            dataUsingEncoding:NSUTF8StringEncoding]];
    } @catch (__unused NSException *e) {
    }
}

// ---------------------------------------------------------------------------
// Safe kernel read helpers
// ---------------------------------------------------------------------------

static uint64_t NEPtr(uint64_t raw)
{
    // 39-bit kernel logical address, sign-extended from bit 38.  This strips
    // PAC/MTE bits in 59:56 while preserving the canonical kernel address.
    uint64_t v = raw & NE_PTR_MASK;
    if (v & (UINT64_C(1) << (NE_KERNEL_VA_BITS - 1))) {
        v |= ~NE_PTR_MASK;
    }
    return v;
}

static BOOL NEKernelPtr(uint64_t v)
{
    uint64_t p = NEPtr(v);
    return p >= 0xffffff8000000000ULL && p != UINT64_MAX;
}

static BOOL NERead(uint64_t addr, void *out, size_t size)
{
    if (!out || size == 0) return NO;
    memset(out, 0, size);
    return krw_kreadbuf(addr, out, size) == KRWStatusOK;
}

static BOOL NERead64(uint64_t addr, uint64_t *out)
{
    return NERead(addr, out, sizeof(uint64_t));
}

static BOOL NERead32(uint64_t addr, uint32_t *out)
{
    return NERead(addr, out, sizeof(uint32_t));
}

// Reads a whole inpcb header in one call to minimize socket round trips.
static BOOL NEReadINPCB(uint64_t addr, uint8_t *out)
{
    return NERead(addr, out, NE_INPCB_SCAN_BYTES);
}

static uint64_t NEQWord(const uint8_t *buf, size_t off)
{
    uint64_t v = 0;
    memcpy(&v, buf + off, sizeof(v));
    return v;
}

static uint16_t NEWord(const uint8_t *buf, size_t off)
{
    uint16_t v = 0;
    memcpy(&v, buf + off, sizeof(v));
    return v;
}

static uint8_t NEByte(const uint8_t *buf, size_t off)
{
    return buf[off];
}

// Finds a qword whose low 48 bits equal `want` inside a live object.
static int NEFindQWord(const uint8_t *buf, size_t size, uint64_t want)
{
    for (size_t off = 0; off + 8 <= size; off += 4) {
        if ((NEQWord(buf, off) & NE_PTR_MASK) == (want & NE_PTR_MASK)) {
            return (int)off;
        }
    }
    return -1;
}

static uint32_t NEPortWord(const uint8_t *buf, size_t off)
{
    return NEWord(buf, off);
}

// ---------------------------------------------------------------------------
// Result model (declared in netenum_run.h)
// ---------------------------------------------------------------------------

@implementation NEConnection
@end

@implementation NEResult
@end

// ---------------------------------------------------------------------------
// Address formatting
// ---------------------------------------------------------------------------

static NSString *NEFormatAddr(const uint8_t *in6, uint8_t vflag)
{
    if (!in6) return @"-";
    // XNU stores IPv4 in inp_depend{l,f}addr as struct in_addr_4in6
    // (12 zero pad bytes + 4 bytes IPv4), or as IPv4-mapped ::ffff:a.b.c.d.
    static const uint8_t zero12[12] = {0};
    BOOL mapped = memcmp(in6, zero12, 10) == 0 &&
                  in6[10] == 0xff && in6[11] == 0xff;
    BOOL compat = (vflag & NE_INP_IPV4) && !(vflag & NE_INP_IPV6) &&
                  memcmp(in6, zero12, 12) == 0;
    if (mapped || compat) {
        return [NSString stringWithFormat:@"%u.%u.%u.%u",
            in6[12], in6[13], in6[14], in6[15]];
    }
    BOOL allZero = YES;
    for (int i = 0; i < 16; i++) if (in6[i]) { allZero = NO; break; }
    if (allZero) return (vflag & NE_INP_IPV6) ? @"::" : @"0.0.0.0";

    uint16_t words[8];
    for (int i = 0; i < 8; i++) {
        words[i] = ((uint16_t)in6[2 * i] << 8) | in6[2 * i + 1];
    }
    // Pick longest run of zero words for RFC 5952 compression.
    int bestStart = -1, bestLen = 0, curStart = -1, curLen = 0;
    for (int i = 0; i < 8; i++) {
        if (words[i] == 0) {
            if (curStart < 0) { curStart = i; curLen = 1; }
            else curLen++;
            if (curLen > bestLen) { bestStart = curStart; bestLen = curLen; }
        } else {
            curStart = -1; curLen = 0;
        }
    }
    if (bestLen < 2) { bestStart = -1; bestLen = 0; }
    NSMutableString *s = [NSMutableString string];
    for (int i = 0; i < 8; ) {
        if (i == bestStart) {
            [s appendString:@"::"];
            i += bestLen;
            continue;
        }
        if (i > 0 && !(bestStart >= 0 && i == bestStart + bestLen)) {
            [s appendString:@":"];
        }
        [s appendFormat:@"%x", words[i]];
        i++;
    }
    return s;
}

static NSString *NETCPStateName(int state)
{
    switch (state) {
        case 0:  return @"CLOSED";
        case 1:  return @"LISTEN";
        case 2:  return @"SYN_SENT";
        case 3:  return @"SYN_RECV";
        case 4:  return @"ESTABLISHED";
        case 5:  return @"CLOSE_WAIT";
        case 6:  return @"FIN_WAIT_1";
        case 7:  return @"CLOSING";
        case 8:  return @"LAST_ACK";
        case 9:  return @"FIN_WAIT_2";
        case 10: return @"TIME_WAIT";
        default: return [NSString stringWithFormat:@"?%d", state];
    }
}

// ---------------------------------------------------------------------------
// Verified on-device layout
// ---------------------------------------------------------------------------

typedef struct {
    uint32_t listheadOffset;    // in struct inpcbinfo
    int32_t  pcbInfoOffset;     // in struct inpcb
    int32_t  fportOffset;
    int32_t  lportOffset;
    int32_t  listOffset;        // inp_list.tqe_next
    int32_t  ppcbOffset;
    int32_t  socketOffset;
    int32_t  vflagOffset;
    int32_t  faddrOffset;
    int32_t  laddrOffset;
    uint32_t procPidOffset;
    int32_t  procFdOffset;
    uint32_t fdNfilesOffset;
    uint32_t fdOfilesOffset;
    uint32_t procNameOffset;
} NEVerifiedLayout;

// Checks that a candidate inpcb buffer satisfies the structural invariants of
// a live TCP or UDP PCB belonging to `pcbInfo`.
static BOOL NEInPCBPlausible(const uint8_t *buf, uint64_t pcbInfo,
                             int32_t pcbInfoOff)
{
    uint64_t gotInfo = NEQWord(buf, (size_t)pcbInfoOff) & NE_PTR_MASK;
    if (gotInfo != (pcbInfo & NE_PTR_MASK)) return NO;
    uint8_t vflag = NEByte(buf, (size_t)(pcbInfoOff + NE_INP_VFLAG_REL));
    return (vflag & (NE_INP_IPV4 | NE_INP_IPV6)) != 0;
}

// Discovers ipi_listhead and the inpcb field offsets from a live pcbinfo.
// No offset is trusted until several live inpcb objects agree.
static BOOL NEDiscoverPCBInfo(uint64_t pcbInfo, int proto,
                              NEVerifiedLayout *layout)
{
    uint8_t infoBytes[NE_INPCBINFO_SIZE] = {0};
    if (!NERead(pcbInfo, infoBytes, sizeof(infoBytes))) {
        NELog(@"cannot read pcbinfo %#llx", pcbInfo);
        return NO;
    }

    for (uint32_t ioff = NE_IPI_LISTHEAD_MIN;
         ioff <= NE_IPI_LISTHEAD_MAX; ioff += 8) {
        uint64_t head = NEPtr(NEQWord(infoBytes, ioff));
        if (!NEKernelPtr(head)) {
            NELog(@"pcbinfo %#llx: listhead candidate +%#x = %#llx rejected",
                  pcbInfo, ioff, head);
            continue;
        }

        uint64_t first = 0, last = 0;
        if (!NERead64(head, &first) || !NERead64(head + 8, &last)) {
            NELog(@"pcbinfo %#llx: cannot read listhead %#llx", pcbInfo, head);
            continue;
        }
        first = NEPtr(first);
        if (!NEKernelPtr(first)) {
            NELog(@"pcbinfo %#llx: first inpcb %#llx rejected",
                  pcbInfo, first);
            continue;
        }

        uint8_t buf[NE_INPCB_SCAN_BYTES] = {0};
        if (!NEReadINPCB(first, buf)) continue;
        int pinfoOff = NEFindQWord(buf, sizeof(buf), pcbInfo);
        if (pinfoOff < 0) continue;
        if (!NEInPCBPlausible(buf, pcbInfo, pinfoOff)) continue;

        int32_t listOff = pinfoOff + NE_INP_LIST_REL;
        int32_t fportOff = pinfoOff + NE_INP_FPORT_REL;
        int32_t lportOff = pinfoOff + NE_INP_LPORT_REL;
        int32_t ppcbOff = pinfoOff + NE_INP_PPCB_REL;
        int32_t socketOff = pinfoOff + NE_INP_SOCKET_REL;
        int32_t vflagOff = pinfoOff + NE_INP_VFLAG_REL;
        int32_t faddrOff = pinfoOff + NE_INP_FADDR_REL;
        int32_t laddrOff = pinfoOff + NE_INP_LADDR_REL;
        if (listOff < 0 || fportOff < 0 || lportOff < 0 ||
            ppcbOff < 0 || socketOff < 0 || vflagOff < 4 ||
            faddrOff < 0 || laddrOff < 0 ||
            (size_t)(laddrOff + 16) > sizeof(buf)) {
            continue;
        }

        // Validate the TAILQ link and neighbouring fields on up to 4 live PCBs.
        uint64_t cursor = first;
        int sampled = 0, tcpStateChecked = 0, skipped = 0;
        for (int n = 0; n < 12 && cursor && NEKernelPtr(cursor); n++) {
            if (!NEReadINPCB(cursor, buf)) break;
            if (!NEInPCBPlausible(buf, pcbInfo, pinfoOff)) break;
            uint16_t fp = NEPortWord(buf, (size_t)fportOff);
            uint16_t lp = NEPortWord(buf, (size_t)lportOff);
            if (fp > 65535 || lp > 65535) break;
            // TIME_WAIT / detached PCBs may have inp_socket == NULL or
            // inp_ppcb == NULL (they use inp_tw instead of a tcpcb).
            uint64_t so = NEPtr(NEQWord(buf, (size_t)socketOff));
            if (so != 0 && !NEKernelPtr(so)) break;
            uint8_t vf = NEByte(buf, (size_t)vflagOff);
            if ((vf & (NE_INP_IPV4 | NE_INP_IPV6)) == 0) break;
            if (proto == 6) {
                uint64_t ppcb = NEPtr(NEQWord(buf, (size_t)ppcbOff));
                uint32_t state = 0;
                if (NEKernelPtr(ppcb) &&
                    NERead32(ppcb + NE_TCPCB_STATE_OFFSET, &state) &&
                    state <= 16) {
                    tcpStateChecked++;
                } else {
                    skipped++;
                }
            }
            cursor = NEPtr(NEQWord(buf, (size_t)listOff));
            sampled++;
            if (sampled >= 4 && (proto != 6 || tcpStateChecked >= 1)) break;
        }
        if (sampled < 4 || (proto == 6 && tcpStateChecked == 0)) {
            NELog(@"pcbinfo %#llx: sample rejected proto=%d sampled=%d "
                  @"tcpStateChecked=%d skipped=%d",
                  pcbInfo, proto, sampled, tcpStateChecked, skipped);
            continue;
        }

        NELog(@"verified proto=%d pcbinfo=%#llx listhead=+%#x "
              @"pcb{pinfo=%#x list=%#x fport=%#x lport=%#x ppcb=%#x "
              @"socket=%#x vflag=%#x faddr=%#x laddr=%#x} samples=%d",
              proto, pcbInfo, ioff, pinfoOff, listOff, fportOff, lportOff,
              ppcbOff, socketOff, vflagOff, faddrOff, laddrOff, sampled);

        layout->listheadOffset = ioff;
        layout->pcbInfoOffset = pinfoOff;
        layout->fportOffset = fportOff;
        layout->lportOffset = lportOff;
        layout->listOffset = listOff;
        layout->ppcbOffset = ppcbOff;
        layout->socketOffset = socketOff;
        layout->vflagOffset = vflagOff;
        layout->faddrOffset = faddrOff;
        layout->laddrOffset = laddrOff;
        return YES;
    }
    NELog(@"could not verify %s pcbinfo at %#llx",
          proto == 6 ? "TCP" : "UDP", pcbInfo);
    return NO;
}

// ---------------------------------------------------------------------------
// Process / socket owner map
// ---------------------------------------------------------------------------

@interface NESocketOwner : NSObject
@property (nonatomic, assign) int32_t pid;
@property (nonatomic, copy) NSString *name;
@end
@implementation NESocketOwner
@end

static NSString *NEProcName(uint64_t proc, uint32_t nameOff)
{
    if (!nameOff) return @"";
    char raw[16] = {0};
    if (!NERead(proc + nameOff, raw, sizeof(raw))) return @"";
    raw[15] = '\0';
    for (int i = 0; i < 16; i++) {
        if (raw[i] == 0) break;
        if (raw[i] < 0x20 || raw[i] > 0x7e) return @"";
    }
    return [NSString stringWithUTF8String:raw] ?: @"";
}

// Probes the fileproc->fp_glob and fileglob->fg_data offsets against the set
// of inp_socket pointers observed in the live PCB lists.  A correct pair maps
// many file descriptors onto those exact socket addresses; a wrong pair only
// produces coincidental matches.
static void NEProbeFDChain(uint64_t selfProc, uint32_t pidOff,
                           int32_t fdOff, uint32_t nfilesOff,
                           uint32_t ofilesOff, NSSet<NSNumber *> *socketHints,
                           uint32_t *fpGlobOffOut, uint32_t *fgDataOffOut)
{
    uint32_t fpGlobCands[] = {0x08, 0x10, 0x18, 0x20};
    uint32_t fgDataCands[] = {0x28, 0x30, 0x38, 0x40, 0x48, 0x50};
    uint64_t fps[96];
    int nfp = 0;

    uint8_t link[0x10] = {0};
    uint64_t proc = selfProc;
    for (int p = 0; p < 8 && NEKernelPtr(proc) && nfp < 96; p++) {
        uint8_t fdesc[0x60] = {0};
        if (NERead(proc + fdOff, fdesc, sizeof(fdesc))) {
            uint32_t nfiles = 0;
            memcpy(&nfiles, fdesc + nfilesOff, 4);
            uint64_t table = NEPtr(NEQWord(fdesc, ofilesOff));
            if (nfiles > 0 && nfiles <= NE_MAX_FDS_PER_PROC &&
                NEKernelPtr(table)) {
                uint32_t take = MIN(nfiles, 16U);
                size_t tableBytes = (size_t)take * 8;
                uint8_t *slots = (uint8_t *)calloc(1, tableBytes);
                if (slots && NERead(table, slots, tableBytes)) {
                    for (uint32_t i = 0; i < take && nfp < 96; i++) {
                        uint64_t fp = NEPtr(NEQWord(slots, (size_t)i * 8));
                        if (NEKernelPtr(fp)) fps[nfp++] = fp;
                    }
                }
                free(slots);
            }
        }
        if (!NERead(proc, link, sizeof(link))) break;
        uint64_t next = NEPtr(NEQWord(link, 0));
        if (!NEKernelPtr(next) || next == proc || next == selfProc) break;
        uint32_t pid = 0;
        if (!NERead32(next + pidOff, &pid) || pid == 0 || pid > 999999) break;
        proc = next;
    }
    if (nfp < 2) {
        NELog(@"owner map: probe had only %d fp samples", nfp);
        return;
    }

    int bestScore = -1, bestFg = 0;
    uint32_t bestGlob = NE_FP_GLOB_OFFSET, bestData = NE_FG_DATA_OFFSET;
    for (size_t gi = 0; gi < sizeof(fpGlobCands)/sizeof(fpGlobCands[0]); gi++) {
        uint64_t fgs[96];
        int nfg = 0;
        for (int i = 0; i < nfp; i++) {
            uint64_t fg = 0;
            if (!NERead64(fps[i] + fpGlobCands[gi], &fg)) continue;
            fg = NEPtr(fg);
            if (NEKernelPtr(fg)) fgs[nfg++] = fg;
        }
        for (size_t di = 0; di < sizeof(fgDataCands)/sizeof(fgDataCands[0]); di++) {
            int hintHits = 0;
            for (int i = 0; i < nfg; i++) {
                uint64_t so = 0;
                if (!NERead64(fgs[i] + fgDataCands[di], &so)) continue;
                so = NEPtr(so);
                if (NEKernelPtr(so) && socketHints &&
                    [socketHints containsObject:@(so)]) {
                    hintHits++;
                }
            }
            int score = hintHits * 1000 + nfg;
            if (fpGlobCands[gi] == NE_FP_GLOB_OFFSET &&
                fgDataCands[di] == NE_FG_DATA_OFFSET) score += 1;
            if (score > bestScore) {
                bestScore = score;
                bestFg = nfg;
                bestGlob = fpGlobCands[gi];
                bestData = fgDataCands[di];
            }
        }
    }
    NELog(@"owner map: probed fp_glob=+%#x fg_data=+%#x "
          @"(fp=%d fg=%d hintHits=%d)",
          bestGlob, bestData, nfp, bestFg, bestScore / 1000);
    *fpGlobOffOut = bestGlob;
    *fgDataOffOut = bestData;
}

// Discovers p_fd, fd_nfiles and fd_ofiles offsets on the live self process,
// then walks the kernel proc list to build socket -> (pid, name).
static NSDictionary<NSNumber *, NESocketOwner *> *NEBuildOwnerMap(
    NEVerifiedLayout *layout, uint64_t selfProc,
    const RCDemoLayout *demoLayout, NSSet<NSNumber *> *socketHints)
{
    layout->procPidOffset = demoLayout->proc_pid;
    layout->procNameOffset = demoLayout->proc_name_count > 0 ?
        demoLayout->proc_name[0] : 0;

    uint32_t pidOff = layout->procPidOffset;
    int32_t fdOff = 0;
    uint32_t nfilesOff = 0, ofilesOff = 0;

    // Validate p_fd against our own proc with candidate absolute offsets.
    uint32_t fdCandidates[] = {0xd8, 0xd0, 0xc8, 0xe0, 0xc0};
    for (size_t i = 0; i < sizeof(fdCandidates)/sizeof(fdCandidates[0]); i++) {
        uint32_t cand = fdCandidates[i];
        uint8_t fdesc[0x60] = {0};
        if (!NERead(selfProc + cand, fdesc, sizeof(fdesc))) continue;
        uint32_t nfCands[] = NE_FD_NFILES_CANDIDATES;
        uint32_t ofCands[] = NE_FD_OFILES_CANDIDATES;
        for (size_t a = 0; a < sizeof(nfCands)/sizeof(nfCands[0]); a++) {
            uint32_t nf = 0;
            memcpy(&nf, fdesc + nfCands[a], 4);
            if (nf < 3 || nf > 4096) continue;
            for (size_t b = 0; b < sizeof(ofCands)/sizeof(ofCands[0]); b++) {
                uint64_t table = NEPtr(NEQWord(fdesc, ofCands[b]));
                if (!NEKernelPtr(table)) continue;
                uint8_t slots[8 * 8] = {0};
                if (!NERead(table, slots, sizeof(slots))) continue;
                int nonNull = 0;
                for (int k = 0; k < 8; k++) {
                    if (NEKernelPtr(NEQWord(slots, (size_t)k * 8))) nonNull++;
                }
                if (nonNull >= 2 && nonNull <= 8) {
                    fdOff = (int32_t)cand;
                    nfilesOff = nfCands[a];
                    ofilesOff = ofCands[b];
                    break;
                }
            }
            if (ofilesOff) break;
        }
        if (ofilesOff) break;
    }
    if (!ofilesOff) {
        NELog(@"owner map: could not verify filedesc layout; PIDs unavailable");
        return nil;
    }
    layout->procFdOffset = fdOff;
    layout->fdNfilesOffset = nfilesOff;
    layout->fdOfilesOffset = ofilesOff;
    NELog(@"owner map: p_fd=+%#x fd_nfiles=+%#x fd_ofiles=+%#x",
          fdOff, nfilesOff, ofilesOff);

    uint32_t fpGlobOff = NE_FP_GLOB_OFFSET;
    uint32_t fgDataOff = NE_FG_DATA_OFFSET;
    NEProbeFDChain(selfProc, pidOff, fdOff, nfilesOff, ofilesOff,
                   socketHints, &fpGlobOff, &fgDataOff);

    NSMutableDictionary<NSNumber *, NESocketOwner *> *map = [NSMutableDictionary dictionary];

    // Walk the doubly linked proc list in both directions from self_proc.
    // p_list is at offset 0, so le_prev points directly at the previous proc.
    uint8_t selfBytes[0x10] = {0};
    if (!NERead(selfProc, selfBytes, sizeof(selfBytes))) return nil;
    uint64_t forward = NEPtr(NEQWord(selfBytes, 0));
    uint64_t backward = NEPtr(NEQWord(selfBytes, 8));
    uint64_t chain[2] = {forward, backward};
    int walked = 0, fdTables = 0, fdEntries = 0;
    for (int dir = 0; dir < 2; dir++) {
        uint64_t proc = chain[dir];
        for (int count = 0; count < NE_MAX_PROCS && NEKernelPtr(proc); count++) {
            uint32_t pid = 0;
            if (!NERead32(proc + pidOff, &pid) || pid == 0 || pid > 999999) break;
            walked++;
            NSString *name = NEProcName(proc, layout->procNameOffset);

            uint8_t fdesc[0x60] = {0};
            if (NERead(proc + fdOff, fdesc, sizeof(fdesc))) {
                uint32_t nfiles = 0;
                memcpy(&nfiles, fdesc + nfilesOff, 4);
                if (nfiles > 0 && nfiles <= NE_MAX_FDS_PER_PROC) {
                    uint64_t table = NEPtr(NEQWord(fdesc, ofilesOff));
                    if (NEKernelPtr(table)) {
                        size_t tableBytes = (size_t)nfiles * 8;
                        uint8_t *slots = (uint8_t *)calloc(1, tableBytes);
                        if (slots && NERead(table, slots, tableBytes)) {
                            fdTables++;
                            for (uint32_t fd = 0; fd < nfiles; fd++) {
                                uint64_t fp = NEPtr(NEQWord(slots, (size_t)fd * 8));
                                if (!NEKernelPtr(fp)) continue;
                                fdEntries++;
                                uint64_t fg = 0, so = 0;
                                if (!NERead64(fp + fpGlobOff, &fg)) continue;
                                fg = NEPtr(fg);
                                if (!NEKernelPtr(fg)) continue;
                                if (!NERead64(fg + fgDataOff, &so)) continue;
                                so = NEPtr(so);
                                if (!NEKernelPtr(so)) continue;
                                NESocketOwner *owner = [[NESocketOwner alloc] init];
                                owner.pid = (int32_t)pid;
                                owner.name = name ?: @"";
                                map[@(so)] = owner;
                            }
                        }
                        free(slots);
                    }
                }
            }

            uint8_t nextBytes[0x10] = {0};
            if (!NERead(proc, nextBytes, sizeof(nextBytes))) break;
            uint64_t next = dir == 0 ? NEPtr(NEQWord(nextBytes, 0))
                                     : NEPtr(NEQWord(nextBytes, 8));
            if (next == proc || next == selfProc) break;
            proc = next;
        }
    }
    NELog(@"owner map: walked=%d fdTables=%d fdEntries=%d, %lu socket owners resolved",
          walked, fdTables, fdEntries, (unsigned long)map.count);
    return map;
}

// ---------------------------------------------------------------------------
// PCB enumeration
// ---------------------------------------------------------------------------

static NSArray<NEConnection *> *NEEnumeratePCBInfo(
    uint64_t pcbInfo, int proto, const NEVerifiedLayout *layout,
    NSMutableSet<NSNumber *> *socketHints)
{
    uint32_t count = 0;
    if (!NERead32(pcbInfo + NE_IPI_COUNT_OFFSET, &count)) count = 0;
    // ipi_listhead is a pointer to a TAILQ_HEAD; dereference twice:
    //   pcbinfo + 0x48 -> head (TAILQ_HEAD) -> tqh_first (first inpcb).
    uint64_t head = 0, first = 0;
    if (!NERead64(pcbInfo + layout->listheadOffset, &head)) {
        NELog(@"enumerated %s: cannot read ipi_listhead", proto == 6 ? "TCP" : "UDP");
        return @[];
    }
    head = NEPtr(head);
    if (!NEKernelPtr(head) || !NERead64(head, &first)) {
        NELog(@"enumerated %s: bad listhead %#llx", proto == 6 ? "TCP" : "UDP", head);
        return @[];
    }
    uint64_t cursor = NEPtr(first);
    NELog(@"enumerated %s: ipi_count=%u head=%#llx first=%#llx",
          proto == 6 ? "TCP" : "UDP", count, head, cursor);

    uint32_t limit = count > 0 ? MIN(count, NE_MAX_PCB_PER_PROTO)
                               : NE_MAX_PCB_PER_PROTO;
    NSMutableArray<NEConnection *> *out = [NSMutableArray array];
    uint8_t buf[NE_INPCB_SCAN_BYTES] = {0};

    for (uint32_t i = 0; i < limit && NEKernelPtr(cursor); i++) {
        if (!NEReadINPCB(cursor, buf)) break;
        if (!NEInPCBPlausible(buf, pcbInfo, layout->pcbInfoOffset)) break;

        NEConnection *c = [[NEConnection alloc] init];
        c.proto = proto;
        c.inpAddress = cursor;
        c.localPort = NEPortWord(buf, (size_t)layout->lportOffset);
        c.remotePort = NEPortWord(buf, (size_t)layout->fportOffset);
        uint8_t vflag = NEByte(buf, (size_t)layout->vflagOffset);
        c.localAddr = NEFormatAddr(buf + layout->laddrOffset, vflag);
        c.remoteAddr = NEFormatAddr(buf + layout->faddrOffset, vflag);
        c.tcpState = -1;

        uint64_t so = NEPtr(NEQWord(buf, (size_t)layout->socketOffset));
        c.socketAddress = so;
        c.pid = -1;
        c.procName = @"";
        if (NEKernelPtr(so)) [socketHints addObject:@(so)];

        if (proto == 6) {
            uint64_t ppcb = NEPtr(NEQWord(buf, (size_t)layout->ppcbOffset));
            uint32_t state = 0;
            if (NEKernelPtr(ppcb) &&
                NERead32(ppcb + NE_TCPCB_STATE_OFFSET, &state) &&
                state <= 16) {
                c.tcpState = (int)state;
            }
        }
        [out addObject:c];
        if (out.count >= NE_MAX_CONNECTIONS) break;
        cursor = NEPtr(NEQWord(buf, (size_t)layout->listOffset));
    }
    NELog(@"enumerated %s: count=%u, collected=%lu",
          proto == 6 ? "TCP" : "UDP", count, (unsigned long)out.count);
    return out;
}

// Fills pid / procName after the owner map has been built from the live
// socket addresses, with inp_last_proc_name as a fallback for detached PCBs.
static void NEApplyOwners(NSArray<NEConnection *> *connections,
                          NSDictionary<NSNumber *, NESocketOwner *> *owners)
{
    for (NEConnection *c in connections) {
        NESocketOwner *owner = c.socketAddress ? owners[@(c.socketAddress)] : nil;
        if (owner) {
            c.pid = owner.pid;
            c.procName = owner.name ?: @"";
            continue;
        }
        char rawName[NE_INP_LAST_PROC_NAME_LEN + 1] = {0};
        if (NERead(c.inpAddress + NE_INP_LAST_PROC_NAME_OFFSET,
                   rawName, NE_INP_LAST_PROC_NAME_LEN)) {
            for (int k = 0; k < NE_INP_LAST_PROC_NAME_LEN; k++) {
                if (rawName[k] == 0) break;
                if (rawName[k] < 0x20 || rawName[k] > 0x7e) {
                    rawName[k] = 0;
                    break;
                }
            }
            NSString *cached = [NSString stringWithUTF8String:rawName];
            if (cached.length > 0) c.procName = cached;
        }
    }
}

// ---------------------------------------------------------------------------
// Public entry point
// ---------------------------------------------------------------------------

void NERunEnumeration(void (^progress)(NSString *stage),
                      void (^completion)(NEResult *result))
{
    void (^report)(NSString *) = [progress copy];
    void (^done)(NEResult *) = [completion copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NEResult *result = [[NEResult alloc] init];
        result.connections = @[];
        result.ok = NO;

        NELog(@"NetEnum start");

        if (report) report(@"初始化内核读写...");
        int status = krw_init(^(NSString *line) {
            NELog(@"KRW %@", line);
        });
        if (status != KRWStatusOK) {
            result.summary = [NSString stringWithFormat:
                @"krw_init failed: %d (%@)", status, krw_last_error()];
            NELog(@"%@", result.summary);
            if (report) report(result.summary);
            if (done) done(result);
            return;
        }
        KRWInfo info = krw_info();
        NELog(@"KRW ready slide=%#llx base=%#llx", info.kernelSlide,
              info.kernelBase);

        // Resolve the live proc layout needed for the owner map.  This also
        // validates the exact kernelcache and socket carrier.
        if (report) report(@"解析进程布局...");
        NSString *layoutError = nil;
        if (!RCDemoResolveTarget(&layoutError)) {
            result.summary = [NSString stringWithFormat:
                @"layout resolution failed: %@",
                layoutError ?: @"unknown error"];
            NELog(@"%@", result.summary);
            krw_deinit();
            if (report) report(result.summary);
            if (done) done(result);
            return;
        }
        const RCDemoLayout *demoLayout = RCDemoCurrentLayout();

        uint64_t slide = info.kernelSlide;
        uint64_t tcbInfo = NE_TCBINFO_UNSLID + slide;
        uint64_t udbInfo = NE_UDBINFO_UNSLID + slide;

        NEVerifiedLayout tcpLayout = {0};
        NEVerifiedLayout udpLayout = {0};
        if (report) report(@"校验 TCP/UDP PCB 布局...");
        BOOL tcpOK = NEDiscoverPCBInfo(tcbInfo, 6, &tcpLayout);
        BOOL udpOK = NEDiscoverPCBInfo(udbInfo, 17, &udpLayout);
        if (!tcpOK && !udpOK) {
            result.summary = @"PCB layout verification failed (fail-closed)";
            NELog(@"%@", result.summary);
            krw_deinit();
            if (report) report(result.summary);
            if (done) done(result);
            return;
        }

        NSMutableSet<NSNumber *> *socketHints = [NSMutableSet set];
        NSMutableArray<NEConnection *> *all = [NSMutableArray array];
        if (tcpOK) {
            [all addObjectsFromArray:
                NEEnumeratePCBInfo(tcbInfo, 6, &tcpLayout, socketHints)];
        }
        if (udpOK) {
            [all addObjectsFromArray:
                NEEnumeratePCBInfo(udbInfo, 17, &udpLayout, socketHints)];
        }

        if (report) report(@"关联进程与 socket...");
        NSDictionary<NSNumber *, NESocketOwner *> *owners =
            NEBuildOwnerMap(&tcpLayout, demoLayout->self_proc,
                            demoLayout, socketHints);
        NEApplyOwners(all, owners);

        result.connections = all;
        NSInteger tcpCount = 0, udpCount = 0, matched = 0;
        for (NEConnection *c in all) {
            if (c.proto == 6) tcpCount++; else udpCount++;
            if (c.pid > 0) matched++;
        }
        result.summary = [NSString stringWithFormat:
            @"完成：TCP %ld，UDP %ld，共 %lu 条连接；已关联 PID %ld 条",
            (long)tcpCount, (long)udpCount, (unsigned long)all.count,
            (long)matched];
        result.ok = YES;
        NELog(@"%@", result.summary);

        int cleanup = krw_deinit();
        if (cleanup != KRWStatusOK) {
            NELog(@"KRW cleanup failed: %d %@", cleanup, krw_last_error());
            result.summary = [result.summary stringByAppendingString:
                @"；KRW 清理异常，请重启设备"];
        }
        if (report) report(result.summary);
        if (done) done(result);
    });
}
