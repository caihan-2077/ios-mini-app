#include <stddef.h>

typedef unsigned int u_int;

#include <kern/task.h>
#include <kern/thread.h>
#include <arm/thread.h>
#include <ipc/ipc_entry.h>
#include <ipc/ipc_port.h>
#include <ipc/ipc_space.h>

#define LAYOUT(name, type, field) \
    const unsigned long layout_##name = offsetof(type, field)

LAYOUT(task_map, struct task, map);
LAYOUT(task_threads, struct task, threads);
LAYOUT(task_itk_space, struct task, itk_space);
LAYOUT(task_exc_guard, struct task, task_exc_guard);
LAYOUT(task_bsd_info_ro, struct task, bsd_info_ro);

LAYOUT(thread_t_tro, struct thread, t_tro);
LAYOUT(thread_options, struct thread, options);
LAYOUT(thread_task_threads, struct thread, task_threads);
LAYOUT(thread_ast, struct thread, ast);
LAYOUT(thread_mutex, struct thread, mutex);
LAYOUT(thread_ctid, struct thread, ctid);
LAYOUT(thread_mach_exc_info, struct thread, mach_exc_info);
LAYOUT(thread_mach_exc_info_os_reason, struct thread,
       mach_exc_info.os_reason);
LAYOUT(thread_mach_exc_info_exception_type, struct thread,
       mach_exc_info.exception_type);
LAYOUT(thread_mach_exc_info_code, struct thread, mach_exc_info.code);
LAYOUT(thread_machine, struct thread, machine);

LAYOUT(thread_ro_tro_proc, struct thread_ro, tro_proc);
LAYOUT(thread_ro_tro_task, struct thread_ro, tro_task);

LAYOUT(machine_kstackptr, struct machine_thread, kstackptr);
LAYOUT(machine_rop_pid, struct machine_thread, rop_pid);
LAYOUT(machine_jop_pid, struct machine_thread, jop_pid);

LAYOUT(ipc_space_is_table, struct ipc_space, is_table);
LAYOUT(ipc_entry_ie_object, struct ipc_entry, ie_object);
LAYOUT(ipc_port_ip_kobject, struct ipc_port, ip_kobject);

const unsigned long layout_sizeof_ipc_entry = sizeof(struct ipc_entry);
