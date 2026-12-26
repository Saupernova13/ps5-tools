/* The encrypted parts of an NCA (a Switch content file). An .ncz stores them decrypted, because encrypted data
 * does not compress; this puts the encryption back. SPDX-License-Identifier: GPL-3.0-or-later */
#pragma once

#include <stddef.h>
#include <stdint.h>

#include "error.h"
#include "stream.h"

typedef struct Section Section;

typedef struct {
    Section *items;
    uint64_t count;
} SectionTable;

/* Reads the table at the input's position. Free it with sections_free, also after an error. */
Error sections_read(SectionTable *table, Input *input);
void sections_encrypt(const SectionTable *table, uint64_t offset, uint8_t *data, size_t size);
void sections_free(SectionTable *table);
