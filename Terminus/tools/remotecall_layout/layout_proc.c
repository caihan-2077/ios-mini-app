#include <stddef.h>

#include <sys/proc_internal.h>
#include <sys/proc_ro.h>

#define LAYOUT(name, type, field) \
    const unsigned long layout_##name = offsetof(type, field)

LAYOUT(proc_p_list, struct proc, p_list);
LAYOUT(proc_p_proc_ro, struct proc, p_proc_ro);
LAYOUT(proc_p_pid, struct proc, p_pid);
LAYOUT(proc_p_name, struct proc, p_name);
LAYOUT(proc_ro_pr_task, struct proc_ro, pr_task);
