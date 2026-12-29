#pragma once
#include <stddef.h>

void *memcpy(void *restrict dst, const void *restrict src, size_t size);
void *memmove(void *dst, const void *src, size_t size);
void *memset(void *dst, int value, size_t size);
int memcmp(const void *lhs, const void *rhs, size_t size);
size_t strlen(const char *s);
size_t strnlen(const char *s, size_t maxlen);
