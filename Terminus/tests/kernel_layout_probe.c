#include "../sources/kaslr/kernel_layout.h"

#include <errno.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void *read_file(const char *path, size_t *length)
{
    FILE *file = fopen(path, "rb");
    if (!file) return NULL;
    if (fseek(file, 0, SEEK_END) != 0) {
        fclose(file);
        return NULL;
    }
    long end = ftell(file);
    if (end <= 0 || fseek(file, 0, SEEK_SET) != 0) {
        fclose(file);
        return NULL;
    }
    void *bytes = malloc((size_t)end);
    if (!bytes || fread(bytes, 1, (size_t)end, file) != (size_t)end) {
        free(bytes);
        fclose(file);
        return NULL;
    }
    fclose(file);
    *length = (size_t)end;
    return bytes;
}

int main(int argc, char **argv)
{
    if (argc != 2) return 64;
    size_t length = 0;
    void *bytes = read_file(argv[1], &length);
    if (!bytes) {
        fprintf(stderr, "read failed: %s\n", strerror(errno));
        return 1;
    }
    KRWKernelLayout layout = {0};
    char reason[256] = {0};
    int status = krw_kernel_layout_resolve(
        bytes, length, &layout, reason, sizeof(reason));
    free(bytes);
    if (status != 0) {
        fprintf(stderr, "resolve failed: %s\n", reason);
        return 1;
    }
    printf("base=%#" PRIx64 " generation=%u scratch=%#" PRIx64 "\n",
           layout.staticKernelBase, layout.aneGeneration,
           layout.scratchBase);
    printf("socket=%#" PRIx64 "/%#" PRIx64 "/%#" PRIx64 "/%#" PRIx64 "\n",
           layout.socketPIDHashDescriptor,
           layout.socketApertureCountPointer,
           layout.socketApertureTablePointer,
           layout.socketDebug);
    printf("remote=%#" PRIx64 " spill=%d mutex=%#x ctid=%#x ipc=%#x ast=%#x guard=%#x action=%#x\n",
           layout.remoteCallTROLockReturn,
           (int32_t)layout.remoteCallTROSpillFromFP,
           layout.remoteCallThreadMutexOffset,
           layout.remoteCallThreadCtidOffset,
           layout.remoteCallThreadIPCActiveOffset,
           layout.remoteCallThreadASTOffset,
           layout.remoteCallTaskExcGuardOffset,
           layout.remoteCallExceptionActionSize);
    return 0;
}
