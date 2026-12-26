/* AES-128 in counter mode, as Switch games use it. SPDX-License-Identifier: GPL-3.0-or-later */
#pragma once

#include <stddef.h>
#include <stdint.h>
#include <wmmintrin.h>

#define AES_BLOCK_SIZE 16
#define AES_ROUNDS 10
#define AES_CTR_NONCE_SIZE 8

typedef struct {
    __m128i round_keys[AES_ROUNDS + 1];
    uint8_t nonce[AES_CTR_NONCE_SIZE];
} AesCtr;

void aes_ctr_init(AesCtr *cipher, const uint8_t key[AES_BLOCK_SIZE], const uint8_t nonce[AES_CTR_NONCE_SIZE]);

/* Encrypts (or decrypts, it is the same step) bytes that sit at `offset` of the encrypted file. */
void aes_ctr_apply(const AesCtr *cipher, uint64_t offset, uint8_t *data, size_t size);
