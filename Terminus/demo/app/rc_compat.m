#import "rc_compat.h"
#import "demo_target.h"

static const RCDemoLayout *gLayout;

static BOOL RCKernelPtr(uint64_t v)
{
    if (!gLayout || !v) return NO;
    uint64_t mask = (UINT64_C(1) << gLayout->kernel_va_bits) - 1;
    uint64_t canonical = v & mask;
    if (canonical & (UINT64_C(1) << (gLayout->kernel_va_bits - 1))) {
        canonical |= ~mask;
    }
    uint64_t top = canonical >> 32;
    BOOL range = gLayout->kernel_va_bits == 39 ?
        top >= UINT64_C(0xffffffc0) && top <= UINT64_C(0xfffffff0) :
        top >= UINT64_C(0xfffffc00) && top <= UINT64_C(0xfffffeff);
    return canonical == v && range;
}

BOOL rc_compat_init(void)
{
    gLayout = RCDemoCurrentLayout();
    return gLayout && gLayout->target == RCDemoTargetLegacy;
}

int kreadbuf(uint64_t va, void *out, size_t len)
{
    return krw_kreadbuf(va, out, len);
}

uint64_t kread64(uint64_t va)
{
    uint64_t v = 0;
    krw_kreadbuf(va, &v, sizeof(v));
    return v;
}

uint32_t kread32(uint64_t va)
{
    uint32_t v = 0;
    krw_kreadbuf(va, &v, sizeof(v));
    return v;
}

uint8_t kread8(uint64_t va)
{
    uint8_t v = 0;
    krw_kreadbuf(va, &v, sizeof(v));
    return v;
}

uint16_t kread16(uint64_t va)
{
    uint16_t v = 0;
    krw_kreadbuf(va, &v, sizeof(v));
    return v;
}

uint64_t kread_ptr(uint64_t va)
{
    uint64_t v = kread64(va);
    if (!v || !gLayout) return 0;
    uint64_t mask = (UINT64_C(1) << gLayout->kernel_va_bits) - 1;
    v &= mask;
    if (v & (UINT64_C(1) << (gLayout->kernel_va_bits - 1))) v |= ~mask;
    return v;
}

// SMR (safe memory reclamation) pointer reconstruction, matching the kernel's
// two tag bits above the 39-bit VA: bits = smrBase << (62 - T1SZ_BOOT) with
// smrBase = 2 (iOS 16.3+) and T1SZ_BOOT = 25.
uint64_t kread_smrptr(uint64_t va)
{
    uint64_t value = kread_ptr(va);
    if (!gLayout) return 0;
    if (gLayout->kernel_va_bits == 42) {
        const uint64_t sign = UINT64_C(1) << 41;
        if ((value & sign) == 0) {
            if (!value) return 0;
            value = (value & ~UINT64_C(0x3fff) & ~sign) | sign;
        } else {
            value &= ~UINT64_C(0x1f);
        }
        uint64_t mask = (UINT64_C(1) << 42) - 1;
        value &= mask;
        if (value & sign) value |= ~mask;
        return value;
    }
    const uint64_t bits = 2ULL << 37;
    uint64_t case1 = 0xFFFFFFFFFFFFC000ULL & ~bits;
    uint64_t case2 = 0xFFFFFFFFFFFFFFE0ULL & ~bits;
    if ((value & bits) == 0) {
        if (value) value = (value & case1) | bits;
    } else {
        value = (value & case2) | bits;
    }
    return value;
}

// The app has no page-table walk; kread/kwrite report unmapped addresses
// themselves.  Keep the call sites' canonical-range guard meaningful.
uint64_t kvtophys(uint64_t va)
{
    return RCKernelPtr(va) ? va : 0;
}

uint64_t proc_task(uint64_t proc)
{
    if (!gLayout || !proc) return 0;
    uint64_t task = 0;
    return RCDemoResolveTaskForProc(proc, &task, NULL) ? task : 0;
}

uint64_t proc_self(void)
{
    return gLayout ? gLayout->self_proc : 0;
}

uint64_t task_self(void)
{
    return proc_task(proc_self());
}

uint64_t task_get_ipc_port_object(uint64_t task, mach_port_t port)
{
    if (!gLayout || !task || port == MACH_PORT_NULL) return 0;
    uint64_t space = kread_ptr(task + gLayout->task_itk_space);
    if (!RCKernelPtr(space)) return 0;
    uint64_t table = kread_smrptr(space + gLayout->ipc_space_table);
    if (!RCKernelPtr(table)) return 0;
    uint64_t entry = table +
        gLayout->ipc_entry_size * ((uint64_t)(uint32_t)port >> 8);
    uint64_t object = kread_ptr(entry + gLayout->ipc_entry_object);
    if (!RCKernelPtr(object)) return 0;
    return object;
}

uint64_t task_get_ipc_port_kobject(uint64_t task, mach_port_t port)
{
    uint64_t object = task_get_ipc_port_object(task, port);
    if (!object) return 0;
    return kread_ptr(object + gLayout->ipc_port_kobject);
}

void jbinfo_initialize_boot_constants(void) {}
void libjailbreak_translation_init(void) {}
