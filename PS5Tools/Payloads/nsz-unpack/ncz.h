/* One .ncz, the compressed form of an NCA (a Switch content file). SPDX-License-Identifier: GPL-3.0-or-later */
#pragma once

#include <stdint.h>

#include "error.h"
#include "stream.h"

/* Writes the original NCA of the .ncz that takes the next `size` bytes of the input. */
Error ncz_unpack(Input *input, uint64_t size, Output *output);
