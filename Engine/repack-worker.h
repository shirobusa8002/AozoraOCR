#pragma once
#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif
bool aozora_packing(void);
bool aozora_pack_weight(const void * data);
void * aozora_packed_buffer(const void * data);
void aozora_count_packed(const char * name);
#ifdef __OBJC__
NSString * aozora_extend_packed(NSString * source, bool mma);
#endif
#ifdef __cplusplus
}
#endif
