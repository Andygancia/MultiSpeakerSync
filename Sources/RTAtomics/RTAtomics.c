#include "RTAtomics.h"

int64_t rt_i64_load(rt_atomic_i64 *a) { return atomic_load_explicit(&a->v, memory_order_acquire); }
void rt_i64_store(rt_atomic_i64 *a, int64_t v) { atomic_store_explicit(&a->v, v, memory_order_release); }
int64_t rt_i64_add(rt_atomic_i64 *a, int64_t d) { return atomic_fetch_add_explicit(&a->v, d, memory_order_acq_rel); }
int64_t rt_i64_exchange(rt_atomic_i64 *a, int64_t v) { return atomic_exchange_explicit(&a->v, v, memory_order_acq_rel); }

uint32_t rt_u32_load(rt_atomic_u32 *a) { return atomic_load_explicit(&a->v, memory_order_acquire); }
void rt_u32_store(rt_atomic_u32 *a, uint32_t v) { atomic_store_explicit(&a->v, v, memory_order_release); }
uint32_t rt_u32_exchange(rt_atomic_u32 *a, uint32_t v) { return atomic_exchange_explicit(&a->v, v, memory_order_acq_rel); }
