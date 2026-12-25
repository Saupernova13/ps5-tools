/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "sha256.h"

#include <string.h>

#define LENGTH_FIELD_SIZE 8

static const uint32_t ROUND_CONSTANTS[64] = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
};

static uint32_t rotate_right(uint32_t value, int bits)
{
    return (value >> bits) | (value << (32 - bits));
}

static uint32_t read_big_endian(const uint8_t *bytes)
{
    uint32_t value;
    memcpy(&value, bytes, sizeof(value));
    return __builtin_bswap32(value);
}

static void write_big_endian(uint8_t *bytes, uint32_t value)
{
    value = __builtin_bswap32(value);
    memcpy(bytes, &value, sizeof(value));
}

static void expand_schedule(const uint8_t *block, uint32_t schedule[64])
{
    for (int i = 0; i < 16; i++)
        schedule[i] = read_big_endian(block + 4 * i);
    for (int i = 16; i < 64; i++) {
        uint32_t near = schedule[i - 2], far = schedule[i - 15];
        uint32_t sigma0 = rotate_right(far, 7) ^ rotate_right(far, 18) ^ (far >> 3);
        uint32_t sigma1 = rotate_right(near, 17) ^ rotate_right(near, 19) ^ (near >> 10);
        schedule[i] = schedule[i - 16] + sigma0 + schedule[i - 7] + sigma1;
    }
}

/* The variable names a to h are the ones of the standard. */
static void compress_block(uint32_t state[8], const uint8_t *block)
{
    uint32_t schedule[64];
    expand_schedule(block, schedule);

    uint32_t a = state[0], b = state[1], c = state[2], d = state[3];
    uint32_t e = state[4], f = state[5], g = state[6], h = state[7];
    for (int i = 0; i < 64; i++) {
        uint32_t sum1 = rotate_right(e, 6) ^ rotate_right(e, 11) ^ rotate_right(e, 25);
        uint32_t choice = (e & f) ^ (~e & g);
        uint32_t temp1 = h + sum1 + choice + ROUND_CONSTANTS[i] + schedule[i];
        uint32_t sum0 = rotate_right(a, 2) ^ rotate_right(a, 13) ^ rotate_right(a, 22);
        uint32_t majority = (a & b) ^ (a & c) ^ (b & c);
        h = g;
        g = f;
        f = e;
        e = d + temp1;
        d = c;
        c = b;
        b = a;
        a = temp1 + sum0 + majority;
    }
    state[0] += a;
    state[1] += b;
    state[2] += c;
    state[3] += d;
    state[4] += e;
    state[5] += f;
    state[6] += g;
    state[7] += h;
}

void sha256_init(Sha256 *hash)
{
    static const uint32_t INITIAL_STATE[8] = {
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    };
    memcpy(hash->state, INITIAL_STATE, sizeof(hash->state));
    hash->length = 0;
}

void sha256_update(Sha256 *hash, const void *data, size_t size)
{
    const uint8_t *bytes = data;
    size_t filled = hash->length % SHA256_BLOCK_SIZE;
    hash->length += size;

    if (filled > 0) {
        size_t missing = SHA256_BLOCK_SIZE - filled;
        size_t taken = size < missing ? size : missing;
        memcpy(hash->pending + filled, bytes, taken);
        if (taken < missing)
            return;
        compress_block(hash->state, hash->pending);
        bytes += taken;
        size -= taken;
    }
    for (; size >= SHA256_BLOCK_SIZE; bytes += SHA256_BLOCK_SIZE, size -= SHA256_BLOCK_SIZE)
        compress_block(hash->state, bytes);
    memcpy(hash->pending, bytes, size);
}

void sha256_final(Sha256 *hash, uint8_t digest[SHA256_DIGEST_SIZE])
{
    static const uint8_t PADDING[SHA256_BLOCK_SIZE] = {0x80};
    uint64_t length_in_bits = __builtin_bswap64(hash->length * 8);
    size_t filled = hash->length % SHA256_BLOCK_SIZE;
    size_t last_data_byte = SHA256_BLOCK_SIZE - LENGTH_FIELD_SIZE;
    size_t padding = (filled < last_data_byte ? last_data_byte : last_data_byte + SHA256_BLOCK_SIZE) - filled;

    sha256_update(hash, PADDING, padding);
    sha256_update(hash, &length_in_bits, sizeof(length_in_bits));
    for (int i = 0; i < 8; i++)
        write_big_endian(digest + 4 * i, hash->state[i]);
}
