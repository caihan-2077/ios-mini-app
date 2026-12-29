#ifndef KRW_HOST_VM_INFO64_COMPAT_H
#define KRW_HOST_VM_INFO64_COMPAT_H

#import <mach/host_info.h>
#import <mach/mach_host.h>
#import <stdint.h>
#import <string.h>

// The iOS 27 kernel (24A446 .. 24B156) returns 104 integer_t words, 416 bytes,
// for HOST_VM_INFO64. SDK headers older than iOS 27 declare a smaller
// vm_statistics64_data_t (160 bytes / 40 words on the iOS 26.2 SDK), which
// both fails the size assertions and makes host_statistics64 reject the call.
// Carry the 416-byte layout locally so the source builds against either SDK
// while the runtime call keeps its iOS 27 shape.
#define KRW_HOST_VM_INFO64_WORDS 0x68
#define KRW_HOST_VM_INFO64_BYTES (KRW_HOST_VM_INFO64_WORDS * sizeof(uint32_t))

typedef struct {
    uint32_t words[KRW_HOST_VM_INFO64_WORDS];
} KRWHostVMInfo64;

static inline kern_return_t KRWHostStatistics64(host_flavor_t flavor,
                                                KRWHostVMInfo64 *out,
                                                mach_msg_type_number_t *count) {
    return host_statistics64(mach_host_self(), flavor,
                             (host_info64_t)out, count);
}

#endif
