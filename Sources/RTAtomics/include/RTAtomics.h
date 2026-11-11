#ifndef RTAtomics_h
#define RTAtomics_h

#include <stdint.h>
#include <stdatomic.h>

typedef struct { _Atomic int64_t v; } rt_atomic_i64;
typedef struct { _Atomic uint32_t v; } rt_atomic_u32;

int64_t rt_i64_load(rt_atomic_i64 *a);
void rt_i64_store(rt_atomic_i64 *a, int64_t v);
int64_t rt_i64_add(rt_atomic_i64 *a, int64_t d);
int64_t rt_i64_exchange(rt_atomic_i64 *a, int64_t v);

uint32_t rt_u32_load(rt_atomic_u32 *a);
void rt_u32_store(rt_atomic_u32 *a, uint32_t v);
uint32_t rt_u32_exchange(rt_atomic_u32 *a, uint32_t v);

#endif
