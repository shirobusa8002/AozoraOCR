#pragma once

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

bool aozora_sampling_decode(void);
void aozora_record_gpu(const char * op, const char * type, const int64_t * lhs, const int64_t * rhs,
                       int fused, double start, double end);

#ifdef __cplusplus
}
#endif
