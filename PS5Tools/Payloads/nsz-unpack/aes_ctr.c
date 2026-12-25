/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "aes_ctr.h"

#include <string.h>

static __m128i next_round_key(__m128i key, __m128i assist)
{
    assist = _mm_shuffle_epi32(assist, _MM_SHUFFLE(3, 3, 3, 3));
    key = _mm_xor_si128(key, _mm_slli_si128(key, 4));
    key = _mm_xor_si128(key, _mm_slli_si128(key, 4));
    key = _mm_xor_si128(key, _mm_slli_si128(key, 4));
    return _mm_xor_si128(key, assist);
}

void aes_ctr_init(AesCtr *cipher, const uint8_t key[AES_BLOCK_SIZE], const uint8_t nonce[AES_CTR_NONCE_SIZE])
{
    __m128i *keys = cipher->round_keys;
    memcpy(cipher->nonce, nonce, AES_CTR_NONCE_SIZE);
    keys[0] = _mm_loadu_si128((const __m128i *)key);

    /* the instruction takes its round constant only as a literal, so this cannot be a loop */
    keys[1] = next_round_key(keys[0], _mm_aeskeygenassist_si128(keys[0], 0x01));
    keys[2] = next_round_key(keys[1], _mm_aeskeygenassist_si128(keys[1], 0x02));
    keys[3] = next_round_key(keys[2], _mm_aeskeygenassist_si128(keys[2], 0x04));
    keys[4] = next_round_key(keys[3], _mm_aeskeygenassist_si128(keys[3], 0x08));
    keys[5] = next_round_key(keys[4], _mm_aeskeygenassist_si128(keys[4], 0x10));
    keys[6] = next_round_key(keys[5], _mm_aeskeygenassist_si128(keys[5], 0x20));
    keys[7] = next_round_key(keys[6], _mm_aeskeygenassist_si128(keys[6], 0x40));
    keys[8] = next_round_key(keys[7], _mm_aeskeygenassist_si128(keys[7], 0x80));
    keys[9] = next_round_key(keys[8], _mm_aeskeygenassist_si128(keys[8], 0x1b));
    keys[10] = next_round_key(keys[9], _mm_aeskeygenassist_si128(keys[9], 0x36));
}

/* The counter block is the nonce, then the block number as a big-endian number. */
static void make_key_stream(const AesCtr *cipher, uint64_t block_number, uint8_t key_stream[AES_BLOCK_SIZE])
{
    uint8_t counter[AES_BLOCK_SIZE];
    uint64_t big_endian_number = __builtin_bswap64(block_number);
    memcpy(counter, cipher->nonce, AES_CTR_NONCE_SIZE);
    memcpy(counter + AES_CTR_NONCE_SIZE, &big_endian_number, sizeof(big_endian_number));

    __m128i block = _mm_xor_si128(_mm_loadu_si128((const __m128i *)counter), cipher->round_keys[0]);
    for (int round = 1; round < AES_ROUNDS; round++)
        block = _mm_aesenc_si128(block, cipher->round_keys[round]);
    block = _mm_aesenclast_si128(block, cipher->round_keys[AES_ROUNDS]);
    _mm_storeu_si128((__m128i *)key_stream, block);
}

void aes_ctr_apply(const AesCtr *cipher, uint64_t offset, uint8_t *data, size_t size)
{
    size_t done = 0;
    while (done < size) {
        uint8_t key_stream[AES_BLOCK_SIZE];
        uint64_t position = offset + done;
        make_key_stream(cipher, position / AES_BLOCK_SIZE, key_stream);
        for (size_t i = position % AES_BLOCK_SIZE; i < AES_BLOCK_SIZE && done < size; i++)
            data[done++] ^= key_stream[i];
    }
}
