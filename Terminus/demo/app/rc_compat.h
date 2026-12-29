#import <Foundation/Foundation.h>
#import <stdint.h>
#import <string.h>
#import <stdlib.h>
#import <unistd.h>
#import <mach/mach.h>

#import "krw.h"

/// Binds the legacy RemoteCall helpers to the live layout that
/// RCDemoResolveTarget already proved for this boot.
BOOL rc_compat_init(void);

int kreadbuf(uint64_t va, void *out, size_t len);
uint64_t kread64(uint64_t va);
uint32_t kread32(uint64_t va);
uint8_t kread8(uint64_t va);
uint16_t kread16(uint64_t va);
uint64_t kread_ptr(uint64_t va);
uint64_t kread_smrptr(uint64_t va);
uint64_t kvtophys(uint64_t va);

uint64_t proc_self(void);
uint64_t proc_task(uint64_t proc);
uint64_t task_self(void);
uint64_t task_get_ipc_port_object(uint64_t task, mach_port_t port);
uint64_t task_get_ipc_port_kobject(uint64_t task, mach_port_t port);

void jbinfo_initialize_boot_constants(void);
void libjailbreak_translation_init(void);
