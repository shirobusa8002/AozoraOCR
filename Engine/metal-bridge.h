#pragma once

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

bool aozora_collect_windows(void);
void aozora_gpu_window(double start, double end);
bool aozora_fixed_enabled(void);
void aozora_fixed_dispatch(void);
bool aozora_sampling_decode(void);
void aozora_begin_op(void);
void aozora_dispatch_name(const char * name);
bool aozora_iq3_rows2_enabled(void);
bool aozora_iq3_xxs_rows2_enabled(void);
void aozora_record_gpu(const char * op, const char * type, const int64_t * lhs, const int64_t * rhs,
                       int fused, uint64_t matrix_bytes, double start, double end);

#ifdef __cplusplus
}
#endif
