/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "sections.h"

#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

#include "aes_ctr.h"

#define MAX_SECTIONS (1u << 20)

enum { CRYPTO_CTR = 3, CRYPTO_BKTR = 4 };

/* As stored in the file. */
typedef struct {
    uint64_t offset;
    uint64_t size;
    uint64_t crypto_type;
    uint64_t reserved;
    uint8_t key[AES_BLOCK_SIZE];
    uint8_t counter[AES_BLOCK_SIZE];
} SectionRecord;

struct Section {
    uint64_t start;
    uint64_t end;
    bool encrypted;
    AesCtr cipher;
};

static void section_from_record(Section *section, const SectionRecord *record)
{
    section->start = record->offset;
    section->end = record->offset + record->size;
    section->encrypted = record->crypto_type == CRYPTO_CTR || record->crypto_type == CRYPTO_BKTR;
    aes_ctr_init(&section->cipher, record->key, record->counter);
}

Error sections_read(SectionTable *table, Input *input)
{
    static const char MAGIC[8] = {'N', 'C', 'Z', 'S', 'E', 'C', 'T', 'N'};
    struct {
        char magic[8];
        uint64_t count;
    } header;

    table->items = NULL;
    table->count = 0;
    Error error = input_read(input, &header, sizeof(header));
    if (error)
        return error;
    if (memcmp(header.magic, MAGIC, sizeof(MAGIC)) != 0 || header.count == 0 || header.count > MAX_SECTIONS)
        return "a compressed file inside has no valid section table";

    /* the ciphers hold 16-byte aligned values */
    table->items = aligned_alloc(_Alignof(Section), header.count * sizeof(Section));
    if (!table->items)
        return "not enough memory";
    for (; table->count < header.count; table->count++) {
        SectionRecord record;
        error = input_read(input, &record, sizeof(record));
        if (error)
            return error;
        section_from_record(&table->items[table->count], &record);
    }
    return NULL;
}

/* The section that holds `offset`, or NULL between sections. Lowers *end to where that answer stops being true. */
static const Section *find_section(const SectionTable *table, uint64_t offset, uint64_t *end)
{
    for (uint64_t i = 0; i < table->count; i++) {
        const Section *section = &table->items[i];
        if (offset >= section->start && offset < section->end) {
            if (section->end < *end)
                *end = section->end;
            return section;
        }
        if (section->start > offset && section->start < *end)
            *end = section->start;
    }
    return NULL;
}

void sections_encrypt(const SectionTable *table, uint64_t offset, uint8_t *data, size_t size)
{
    uint64_t end = offset + size;
    while (offset < end) {
        uint64_t part_end = end;
        const Section *section = find_section(table, offset, &part_end);
        size_t part_size = part_end - offset;
        if (section && section->encrypted)
            aes_ctr_apply(&section->cipher, offset, data, part_size);
        data += part_size;
        offset = part_end;
    }
}

void sections_free(SectionTable *table)
{
    free(table->items);
    table->items = NULL;
    table->count = 0;
}
