#include "BBLinuxCrypto.h"
#include <openssl/evp.h>

BBHashContext *bb_sha256_create(void) {
    EVP_MD_CTX *context = EVP_MD_CTX_new();
    if (!context) return NULL;
    if (EVP_DigestInit_ex(context, EVP_sha256(), NULL) != 1) {
        EVP_MD_CTX_free(context);
        return NULL;
    }
    return context;
}

bool bb_sha256_update(BBHashContext *context, const void *bytes, size_t count) {
    return EVP_DigestUpdate(context, bytes, count) == 1;
}

bool bb_sha256_finish(BBHashContext *context, uint8_t digest[32]) {
    unsigned int count = 0;
    return EVP_DigestFinal_ex(context, digest, &count) == 1 && count == 32;
}

void bb_sha256_destroy(BBHashContext *context) { EVP_MD_CTX_free(context); }
