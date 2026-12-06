#ifndef VELO_ATOMICS_H
#define VELO_ATOMICS_H

#include <stdatomic.h>
#include <stdint.h>

typedef struct {
    _Atomic uint64_t value;
} VeloAtomicU64;

static inline void velo_atomic_u64_init(VeloAtomicU64 *a, uint64_t v) {
    atomic_init(&a->value, v);
}

static inline uint64_t velo_atomic_u64_load_acquire(const VeloAtomicU64 *a) {
    return atomic_load_explicit(&((VeloAtomicU64 *)a)->value, memory_order_acquire);
}

static inline uint64_t velo_atomic_u64_load_relaxed(const VeloAtomicU64 *a) {
    return atomic_load_explicit(&((VeloAtomicU64 *)a)->value, memory_order_relaxed);
}

static inline void velo_atomic_u64_store_release(VeloAtomicU64 *a, uint64_t v) {
    atomic_store_explicit(&a->value, v, memory_order_release);
}

static inline void velo_atomic_u64_store_relaxed(VeloAtomicU64 *a, uint64_t v) {
    atomic_store_explicit(&a->value, v, memory_order_relaxed);
}

static inline uint64_t velo_atomic_u64_exchange_acq_rel(VeloAtomicU64 *a, uint64_t v) {
    return atomic_exchange_explicit(&a->value, v, memory_order_acq_rel);
}

static inline uint64_t velo_atomic_u64_fetch_add_relaxed(VeloAtomicU64 *a, uint64_t delta) {
    return atomic_fetch_add_explicit(&a->value, delta, memory_order_relaxed);
}

#endif /* VELO_ATOMICS_H */
