/* An .nsz is a PFS0 archive like an .nsp: a header, a list of files, their names, then the files. Some of the files
 * are .ncz instead of .nca. An .nca is named after the first half of its own SHA-256, which is what proves the result.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include "nsz.h"

#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

#include "ncz.h"

#define COPY_BUFFER_SIZE (1u << 16)
#define MAX_FILES 4096
#define MAX_NAMES_SIZE (1u << 20)
#define MAX_PATH_SIZE 1100
#define CHECKSUM_NAME_LENGTH 32

typedef struct {
    char magic[4];
    uint32_t file_count;
    uint32_t names_size;
    uint32_t reserved;
} ArchiveHeader;

typedef struct {
    uint64_t offset;
    uint64_t size;
    uint32_t name_offset;
    uint32_t reserved;
} ArchiveEntry;

/* The start of the archive as it is on disk, plus one zero byte so that the last name always ends. */
typedef struct {
    uint8_t *bytes;
    size_t size;
    ArchiveHeader *header;
    ArchiveEntry *entries;
    char *names;
} Directory;

static Error directory_read(Directory *directory, Input *input)
{
    ArchiveHeader header;
    Error error = input_read(input, &header, sizeof(header));
    if (error)
        return error;
    if (memcmp(header.magic, "PFS0", 4) != 0 || header.file_count > MAX_FILES || header.names_size > MAX_NAMES_SIZE)
        return "the source file is not an .nsz";

    size_t lists_size = header.file_count * sizeof(ArchiveEntry) + header.names_size;
    directory->size = sizeof(header) + lists_size;
    directory->bytes = calloc(1, directory->size + 1);
    if (!directory->bytes)
        return "not enough memory";
    memcpy(directory->bytes, &header, sizeof(header));
    directory->header = (ArchiveHeader *)directory->bytes;
    directory->entries = (ArchiveEntry *)(directory->bytes + sizeof(header));
    directory->names = (char *)(directory->entries + header.file_count);
    return input_read(input, directory->entries, lists_size);
}

static bool has_extension(const char *name, const char *extension)
{
    size_t name_length = strlen(name), extension_length = strlen(extension);
    return name_length > extension_length && strcmp(name + name_length - extension_length, extension) == 0;
}

static Error copy_entry(Input *input, uint64_t size, Output *output)
{
    uint8_t buffer[COPY_BUFFER_SIZE];
    Error error = NULL;
    while (!error && size > 0) {
        size_t part = size < sizeof(buffer) ? size : sizeof(buffer);
        error = input_read(input, buffer, part);
        if (!error)
            error = output_write(output, buffer, part);
        size -= part;
    }
    return error;
}

static bool matches_checksum_name(Output *output, const char *name)
{
    uint8_t digest[SHA256_DIGEST_SIZE];
    char expected[CHECKSUM_NAME_LENGTH + 1];
    sha256_final(&output->entry_hash, digest);
    for (int i = 0; i < CHECKSUM_NAME_LENGTH / 2; i++)
        snprintf(expected + 2 * i, 3, "%02x", digest[i]);
    return strncasecmp(expected, name, CHECKSUM_NAME_LENGTH) == 0;
}

static Error unpack_entry(Input *input, ArchiveEntry *entry, char *name, Output *output, NszSummary *summary)
{
    bool compressed = has_extension(name, ".ncz");
    output_begin_entry(output);
    Error error = compressed ? ncz_unpack(input, entry->size, output) : copy_entry(input, entry->size, output);
    if (error)
        return error;

    if (compressed)
        memcpy(name + strlen(name) - strlen("ncz"), "nca", strlen("nca"));
    if (has_extension(name, ".nca")) {
        if (!matches_checksum_name(output, name))
            return "a file inside does not match its checksum";
        summary->verified++;
    }
    entry->size = output->entry_size;
    summary->files++;
    return NULL;
}

/* Writes the old directory first to keep its place, and the corrected one when all sizes are known. */
static Error unpack_archive(Input *input, Directory *directory, Output *output, NszSummary *summary)
{
    uint64_t unpacked_offset = 0;
    Error error = output_write(output, directory->bytes, directory->size);
    for (uint32_t i = 0; !error && i < directory->header->file_count; i++) {
        ArchiveEntry *entry = &directory->entries[i];
        if (entry->name_offset >= directory->header->names_size)
            return "the source file has a damaged file list";
        error = input_seek(input, directory->size + entry->offset);
        if (!error)
            error = unpack_entry(input, entry, directory->names + entry->name_offset, output, summary);
        entry->offset = unpacked_offset;
        unpacked_offset += entry->size;
    }
    summary->size = directory->size + unpacked_offset;
    return error ? error : output_rewrite_start(output, directory->bytes, directory->size);
}

static Error unpack_to(const char *path, Input *input, Directory *directory, NszSummary *summary)
{
    Output output;
    Error error = output_open(&output, path);
    if (error)
        return error;
    error = unpack_archive(input, directory, &output, summary);
    Error close_error = output_close(&output);
    return error ? error : close_error;
}

static Error unpack_and_rename(Input *input, Directory *directory, const char *destination, NszSummary *summary)
{
    char partial[MAX_PATH_SIZE];
    if (snprintf(partial, sizeof(partial), "%s.part", destination) >= (int)sizeof(partial))
        return "the destination path is too long";
    Error error = unpack_to(partial, input, directory, summary);
    if (!error && rename(partial, destination) != 0)
        error = "cannot give the destination file its final name";
    if (error)
        remove(partial);
    return error;
}

Error nsz_unpack(const char *source, const char *destination, ProgressListener listener, NszSummary *summary)
{
    Input input;
    Directory directory = {0};
    *summary = (NszSummary){0};

    Error error = input_open(&input, source, listener);
    if (!error)
        error = directory_read(&directory, &input);
    if (!error)
        error = unpack_and_rename(&input, &directory, destination, summary);
    free(directory.bytes);
    input_close(&input);
    return error;
}
