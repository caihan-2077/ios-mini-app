#import <Foundation/Foundation.h>
#import <sys/types.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSUInteger, RCDemoTarget) {
    RCDemoTargetUnsupported,
    RCDemoTargetLegacy,
    RCDemoTargetDuo,
};

// One live RemoteCall layout. The resolver starts from the exact kernel's
// PID-hash descriptor, locates this process and its task, then proves the
// thread, thread_ro, and IPC relationships with kernel reads. Offsets are
// byte distances from the object named by each field. The object is valid for
// this process and boot only; no machine or build value selects it.
typedef struct {
    RCDemoTarget target;
    uint32_t kernel_va_bits;
    uint64_t pid_hash_descriptor;
    uint64_t tro_lock_return;
    int32_t tro_spill_from_fp;
    uint64_t self_proc;
    uint64_t self_task;

    uint32_t proc_list_next;
    uint32_t proc_pid;
    uint32_t proc_ro;
    uint32_t proc_pid_hash_link;
    uint32_t proc_ro_task;
    uint32_t proc_name_count;
    uint32_t proc_name[4];

    uint32_t task_threads;
    uint32_t task_itk_space;
    uint32_t task_exc_guard;
    uint32_t task_shared_region_slide;

    uint32_t thread_task_threads;
    uint32_t thread_t_tro;
    uint32_t thread_options;
    uint32_t thread_machine_flags;
    uint32_t thread_machine_kstackptr;
    uint32_t thread_rop_pid;
    uint32_t thread_jop_pid;
    uint32_t thread_mutex_lck_mtx_data;
    uint32_t thread_ctid;
    uint32_t thread_mach_exc_os_reason;
    uint32_t thread_mach_exc_type;
    uint32_t thread_mach_exc_code;
    uint32_t thread_mach_exc_subcode;
    uint32_t thread_ipc_active;
    uint32_t thread_ast;

    uint32_t thread_ro_owner;
    uint32_t thread_ro_proc;
    uint32_t thread_ro_task;
    uint32_t thread_ro_exc_actions;
    uint32_t exception_action_size;
    uint32_t arm_kernel_saved_state_sp;

    uint32_t ipc_space_table;
    uint32_t ipc_entry_object;
    uint32_t ipc_entry_size;
    uint32_t ipc_port_kobject;
} RCDemoLayout;

/// Resolves and validates the current boot's RemoteCall layout. KRW must be
/// active. The stable socket carrier is used when available.
FOUNDATION_EXPORT BOOL RCDemoResolveTarget(
    NSString * _Nullable * _Nullable error);
FOUNDATION_EXPORT RCDemoTarget RCDemoCurrentTarget(void);
FOUNDATION_EXPORT const RCDemoLayout * _Nullable RCDemoCurrentLayout(void);

/// Resolves a live proc object through the exact kernel's PID hash. The PID
/// comes from user space. The returned address is a canonical kernel byte
/// address for this boot.
FOUNDATION_EXPORT BOOL RCDemoResolveProcByPID(
    pid_t pid, uint64_t *proc, NSString * _Nullable * _Nullable error);

/// Resolves the task owned by a proc through the live proc and proc_ro
/// relationship. Both addresses are canonical kernel byte addresses.
FOUNDATION_EXPORT BOOL RCDemoResolveTaskForProc(
    uint64_t proc, uint64_t *task, NSString * _Nullable * _Nullable error);

/// Finds a live process ID through libproc without a kernel list walk.
FOUNDATION_EXPORT pid_t RCDemoPIDForName(const char *name);

NS_ASSUME_NONNULL_END
