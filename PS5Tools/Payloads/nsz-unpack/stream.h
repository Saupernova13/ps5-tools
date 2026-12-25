/* The .nsz that is read and the .nsp that is written. SPDX-License-Identifier: GPL-3.0-or-later */
#pragma once

#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

#include "error.h"
#include "sha256.h"

/* Told how many bytes of the source have been read so far. */
typedef struct {
    void (*on_read)(void *context, uint64_t read, uint64_t total);
    void *context;
} ProgressListener;

typedef struct {
    FILE *file;
    uint64_t size;
    ProgressListener listener;
} Input;

/* Counts and hashes what is written since the last output_begin_entry. */
typedef struct {
    FILE *file;
    uint64_t entry_size;
    Sha256 entry_hash;
} Output;

Error input_open(Input *input, const char *path, ProgressListener listener);
Error input_read(Input *input, void *data, size_t size);
Error input_seek(Input *input, uint64_t offset);
uint64_t input_position(const Input *input);
void input_close(Input *input);

Error output_open(Output *output, const char *path);
void output_begin_entry(Output *output);
Error output_write(Output *output, const void *data, size_t size);
Error output_rewrite_start(Output *output, const void *data, size_t size);
Error output_close(Output *output);
