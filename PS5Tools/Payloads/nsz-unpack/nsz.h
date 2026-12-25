/* Unpacks an .nsz (a compressed Switch game) into the .nsp it was made from.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#pragma once

#include <stdint.h>

#include "error.h"
#include "stream.h"

typedef struct {
    uint32_t files;
    uint32_t verified; /* files whose name holds their checksum, and that match it */
    uint64_t size;
} NszSummary;

/* The destination only appears once every checksum is right; until then its name ends in ".part". */
Error nsz_unpack(const char *source, const char *destination, ProgressListener listener, NszSummary *summary);
