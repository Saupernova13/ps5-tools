/* SHA-256 (FIPS 180-4). SPDX-License-Identifier: GPL-3.0-or-later */
#pragma once

#include <stddef.h>
#include <stdint.h>

#define SHA256_BLOCK_SIZE 64
#define SHA256_DIGEST_SIZE 32

typedef struct {
    uint32_t state[8];
    uint64_t length;
    uint8_t pending[SHA256_BLOCK_SIZE];
} Sha256;

void sha256_init(Sha256 *hash);
void sha256_update(Sha256 *hash, const void *data, size_t size);
void sha256_final(Sha256 *hash, uint8_t digest[SHA256_DIGEST_SIZE]);
