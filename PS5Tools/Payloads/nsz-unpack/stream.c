/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "stream.h"

Error input_open(Input *input, const char *path, ProgressListener listener)
{
    input->listener = listener;
    input->file = fopen(path, "rb");
    if (!input->file)
        return "cannot open the source file";
    if (fseeko(input->file, 0, SEEK_END) != 0)
        return "cannot read the size of the source file";
    input->size = (uint64_t)ftello(input->file);
    return input_seek(input, 0);
}

Error input_read(Input *input, void *data, size_t size)
{
    if (fread(data, 1, size, input->file) != size)
        return "the source file ends too early";
    input->listener.on_read(input->listener.context, input_position(input), input->size);
    return NULL;
}

Error input_seek(Input *input, uint64_t offset)
{
    return fseeko(input->file, (off_t)offset, SEEK_SET) == 0 ? NULL : "cannot move inside the source file";
}

uint64_t input_position(const Input *input)
{
    return (uint64_t)ftello(input->file);
}

void input_close(Input *input)
{
    if (input->file)
        fclose(input->file);
    input->file = NULL;
}

Error output_open(Output *output, const char *path)
{
    output->file = fopen(path, "wb");
    output_begin_entry(output);
    return output->file ? NULL : "cannot create the destination file";
}

void output_begin_entry(Output *output)
{
    output->entry_size = 0;
    sha256_init(&output->entry_hash);
}

Error output_write(Output *output, const void *data, size_t size)
{
    if (fwrite(data, 1, size, output->file) != size)
        return "cannot write the destination file, is the disk full?";
    sha256_update(&output->entry_hash, data, size);
    output->entry_size += size;
    return NULL;
}

Error output_rewrite_start(Output *output, const void *data, size_t size)
{
    if (fseeko(output->file, 0, SEEK_SET) != 0 || fwrite(data, 1, size, output->file) != size)
        return "cannot write the file list of the destination file";
    return NULL;
}

/* The last bytes only reach the disk here, so a failure counts. */
Error output_close(Output *output)
{
    FILE *file = output->file;
    output->file = NULL;
    if (file && fclose(file) != 0)
        return "cannot finish the destination file, is the disk full?";
    return NULL;
}
