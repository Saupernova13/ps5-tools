/* An .ncz is: the first 16 KB of the NCA as they are, the section table, then the rest of the NCA decrypted and
 * compressed with zstd, either as one stream or as blocks that each stand alone.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include "ncz.h"

#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <zstd.h>

#include "sections.h"

#define NCA_HEADER_SIZE 0x4000
#define STREAM_BUFFER_SIZE (1u << 20)
#define MIN_BLOCK_EXPONENT 14
#define MAX_BLOCK_EXPONENT 27
#define MAX_WINDOW_LOG 31

static const char BLOCK_MAGIC[8] = {'N', 'C', 'Z', 'B', 'L', 'O', 'C', 'K'};
static const char OUT_OF_MEMORY[] = "not enough memory";
static const char DAMAGED[] = "the compressed data is damaged";

/* What follows the magic of a file that is stored in blocks. */
typedef struct {
    uint8_t version;
    uint8_t type;
    uint8_t reserved;
    uint8_t block_exponent;
    uint32_t block_count;
    uint64_t unpacked_size;
} BlockHeader;

typedef struct {
    Input *input;
    uint64_t end;
    Output *output;
    SectionTable sections;
    ZSTD_DCtx *zstd;
} NczReader;

static Error copy_header(NczReader *reader)
{
    uint8_t header[NCA_HEADER_SIZE];
    Error error = input_read(reader->input, header, sizeof(header));
    return error ? error : output_write(reader->output, header, sizeof(header));
}

static Error write_encrypted(NczReader *reader, uint8_t *data, size_t size)
{
    sections_encrypt(&reader->sections, reader->output->entry_size, data, size);
    return output_write(reader->output, data, size);
}

/* Writes all that zstd can make of `packed`. *frame_complete tells whether the stream ended there. */
static Error unpack_chunk(NczReader *reader, ZSTD_inBuffer *packed, uint8_t *unpacked, bool *frame_complete)
{
    bool output_full;
    do {
        ZSTD_outBuffer result = {unpacked, STREAM_BUFFER_SIZE, 0};
        size_t hint = ZSTD_decompressStream(reader->zstd, &result, packed);
        if (ZSTD_isError(hint))
            return DAMAGED;
        *frame_complete = hint == 0;
        output_full = result.pos == result.size;
        Error error = write_encrypted(reader, unpacked, result.pos);
        if (error)
            return error;
    } while (packed->pos < packed->size || (output_full && !*frame_complete));
    return NULL;
}

static Error unpack_stream(NczReader *reader)
{
    bool frame_complete = false;
    uint8_t *packed = malloc(STREAM_BUFFER_SIZE);
    uint8_t *unpacked = malloc(STREAM_BUFFER_SIZE);
    Error error = packed && unpacked ? NULL : OUT_OF_MEMORY;

    while (!error && input_position(reader->input) < reader->end) {
        uint64_t left = reader->end - input_position(reader->input);
        ZSTD_inBuffer chunk = {packed, left < STREAM_BUFFER_SIZE ? left : STREAM_BUFFER_SIZE, 0};
        error = input_read(reader->input, packed, chunk.size);
        if (!error)
            error = unpack_chunk(reader, &chunk, unpacked, &frame_complete);
    }
    if (!error && !frame_complete)
        error = DAMAGED;
    free(packed);
    free(unpacked);
    return error;
}

/* A block that would not get smaller is stored as it is. */
static Error unpack_block(NczReader *reader, uint8_t *packed, size_t packed_size, uint8_t *unpacked, size_t size)
{
    if (packed_size > size)
        return DAMAGED;
    Error error = input_read(reader->input, packed, packed_size);
    if (error)
        return error;
    if (packed_size == size)
        return write_encrypted(reader, packed, size);
    if (ZSTD_decompressDCtx(reader->zstd, unpacked, size, packed, packed_size) != size)
        return DAMAGED;
    return write_encrypted(reader, unpacked, size);
}

static Error unpack_blocks(NczReader *reader)
{
    BlockHeader header;
    Error error = input_read(reader->input, &header, sizeof(header));
    if (error)
        return error;
    if (header.block_exponent < MIN_BLOCK_EXPONENT || header.block_exponent > MAX_BLOCK_EXPONENT)
        return DAMAGED;
    size_t block_size = (size_t)1 << header.block_exponent;
    size_t sizes_length = header.block_count * sizeof(uint32_t);
    uint64_t left = header.unpacked_size;
    uint32_t *packed_sizes = malloc(sizes_length);
    uint8_t *packed = malloc(block_size);
    uint8_t *unpacked = malloc(block_size);

    error = packed_sizes && packed && unpacked ? NULL : OUT_OF_MEMORY;
    if (!error)
        error = input_read(reader->input, packed_sizes, sizes_length);
    for (uint32_t i = 0; !error && i < header.block_count; i++) {
        size_t size = left < block_size ? left : block_size;
        error = unpack_block(reader, packed, packed_sizes[i], unpacked, size);
        left -= size;
    }
    if (!error && left > 0)
        error = DAMAGED;
    free(packed_sizes);
    free(packed);
    free(unpacked);
    return error;
}

static Error unpack_body(NczReader *reader)
{
    uint64_t body_start = input_position(reader->input);
    char magic[sizeof(BLOCK_MAGIC)];
    Error error = input_read(reader->input, magic, sizeof(magic));
    if (error)
        return error;
    if (memcmp(magic, BLOCK_MAGIC, sizeof(magic)) == 0)
        return unpack_blocks(reader);
    error = input_seek(reader->input, body_start);
    return error ? error : unpack_stream(reader);
}

Error ncz_unpack(Input *input, uint64_t size, Output *output)
{
    NczReader reader = {.input = input, .end = input_position(input) + size, .output = output};
    reader.zstd = ZSTD_createDCtx();
    if (!reader.zstd)
        return OUT_OF_MEMORY;
    ZSTD_DCtx_setParameter(reader.zstd, ZSTD_d_windowLogMax, MAX_WINDOW_LOG);

    Error error = copy_header(&reader);
    if (!error)
        error = sections_read(&reader.sections, input);
    if (!error)
        error = unpack_body(&reader);
    sections_free(&reader.sections);
    ZSTD_freeDCtx(reader.zstd);
    return error;
}
