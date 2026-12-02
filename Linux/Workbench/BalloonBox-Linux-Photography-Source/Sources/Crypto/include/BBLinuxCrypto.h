#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct evp_md_ctx_st BBHashContext;
BBHashContext *bb_sha256_create(void);
bool bb_sha256_update(BBHashContext *context, const void *bytes, size_t count);
bool bb_sha256_finish(BBHashContext *context, uint8_t digest[32]);
void bb_sha256_destroy(BBHashContext *context);
