/* Unpacks small archives that are made here, so no game is needed. Run with "make check".
 *
 * The zstd frames are written by hand (RFC 8878): the test then needs no compressor, and does not trust the code it
 * tests for its input.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

#include "aes_ctr.h"
#include "job.h"
#include "nsz.h"
#include "sha256.h"
#include "status.h"

#define NCA_HEADER_SIZE 0x4000
#define PLAIN_SECTION_SIZE 0x1000
#define BLOCK_EXPONENT 14
#define BLOCK_SIZE (1u << BLOCK_EXPONENT)
#define ZSTD_MAX_BLOCK (1u << 17)
#define ARCHIVE_START_SIZE (16 + 2 * 24 + 64)
#define TICKET "a ticket"

#define CHECK(condition) check(condition, #condition, __func__, __LINE__)

static const uint8_t KEY[16] = "sixteen byte key";
static const uint8_t COUNTER[16] = "nonce..";
static int failures;

typedef struct {
    uint8_t *bytes;
    size_t size;
} Buffer;

typedef enum { AS_STREAM, AS_STREAM_OF_ONE_BYTE, AS_BLOCKS } Packing;
typedef enum { STORED = 0, ONE_BYTE_REPEATED = 1 } ZstdBlockType;

static void check(bool passed, const char *condition, const char *test, int line)
{
    if (passed)
        return;
    failures++;
    printf("FAILED %s, line %d: %s\n", test, line, condition);
}

static void append(Buffer *buffer, const void *data, size_t size)
{
    buffer->bytes = realloc(buffer->bytes, buffer->size + size);
    memcpy(buffer->bytes + buffer->size, data, size);
    buffer->size += size;
}

static void append_number(Buffer *buffer, uint64_t number, size_t size)
{
    append(buffer, &number, size);
}

/* ---- the archive under test ---- */

static void append_zstd_frame(Buffer *buffer, const uint8_t *data, size_t size, ZstdBlockType block_type)
{
    append_number(buffer, 0xFD2FB528, 4);
    append_number(buffer, 0x3800, 2); /* no options, a window of 128 KB */
    for (size_t done = 0; done < size;) {
        size_t part = size - done < ZSTD_MAX_BLOCK ? size - done : ZSTD_MAX_BLOCK;
        bool last = done + part == size;
        append_number(buffer, last | block_type << 1 | part << 3, 3);
        append(buffer, data + done, block_type == ONE_BYTE_REPEATED ? 1 : part);
        done += part;
    }
}

/* Every other block of 16 KB repeats one byte, so that the block form has both kinds of block. */
static uint8_t *make_plain_body(size_t size, Packing packing)
{
    uint8_t *body = malloc(size);
    for (size_t i = 0; i < size; i++)
        body[i] = packing == AS_STREAM_OF_ONE_BYTE || i / BLOCK_SIZE % 2 == 0 ? 0x5A : (uint8_t)(i * 7 + i / 251);
    return body;
}

static void append_blocks(Buffer *ncz, const uint8_t *body, size_t size)
{
    uint32_t count = (size + BLOCK_SIZE - 1) / BLOCK_SIZE;
    Buffer sizes = {0}, blocks = {0};
    for (uint32_t i = 0; i < count; i++) {
        size_t start = (size_t)i * BLOCK_SIZE;
        size_t part = size - start < BLOCK_SIZE ? size - start : BLOCK_SIZE;
        size_t before = blocks.size;
        if (i % 2 == 0)
            append_zstd_frame(&blocks, body + start, part, ONE_BYTE_REPEATED);
        else
            append(&blocks, body + start, part);
        append_number(&sizes, blocks.size - before, 4);
    }
    append(ncz, "NCZBLOCK\2\1\0", 11);
    append_number(ncz, BLOCK_EXPONENT, 1);
    append_number(ncz, count, 4);
    append_number(ncz, size, 8);
    append(ncz, sizes.bytes, sizes.size);
    append(ncz, blocks.bytes, blocks.size);
    free(sizes.bytes);
    free(blocks.bytes);
}

static void append_section(Buffer *ncz, uint64_t offset, uint64_t size, uint64_t crypto_type)
{
    append_number(ncz, offset, 8);
    append_number(ncz, size, 8);
    append_number(ncz, crypto_type, 8);
    append_number(ncz, 0, 8);
    append(ncz, KEY, sizeof(KEY));
    append(ncz, COUNTER, sizeof(COUNTER));
}

static Buffer make_ncz(const uint8_t *header, const uint8_t *body, size_t size, Packing packing)
{
    Buffer ncz = {0};
    append(&ncz, header, NCA_HEADER_SIZE);
    append(&ncz, "NCZSECTN", 8);
    append_number(&ncz, 2, 8);
    append_section(&ncz, NCA_HEADER_SIZE, PLAIN_SECTION_SIZE, 1);
    append_section(&ncz, NCA_HEADER_SIZE + PLAIN_SECTION_SIZE, size - PLAIN_SECTION_SIZE, 3);
    if (packing == AS_BLOCKS)
        append_blocks(&ncz, body, size);
    else
        append_zstd_frame(&ncz, body, size, packing == AS_STREAM ? STORED : ONE_BYTE_REPEATED);
    return ncz;
}

/* The original file: the same body, with its second section encrypted. */
static Buffer make_nca(const uint8_t *header, const uint8_t *body, size_t size)
{
    AesCtr cipher;
    Buffer nca = {0};
    append(&nca, header, NCA_HEADER_SIZE);
    append(&nca, body, size);
    aes_ctr_init(&cipher, KEY, COUNTER);
    size_t start = NCA_HEADER_SIZE + PLAIN_SECTION_SIZE;
    aes_ctr_apply(&cipher, start, nca.bytes + start, nca.size - start);
    return nca;
}

static void checksum_name(const Buffer *nca, char name[33])
{
    Sha256 hash;
    uint8_t digest[SHA256_DIGEST_SIZE];
    sha256_init(&hash);
    sha256_update(&hash, nca->bytes, nca->size);
    sha256_final(&hash, digest);
    for (int i = 0; i < 16; i++)
        snprintf(name + 2 * i, 3, "%02x", digest[i]);
}

/* An archive of one content file and one small file that is never compressed. */
static Buffer make_archive(const char *name, const char *extension, const Buffer *content)
{
    char names[64] = {0};
    int second_name = snprintf(names, sizeof(names), "%s.%s", name, extension) + 1;
    snprintf(names + second_name, sizeof(names) - second_name, "ticket.tik");

    Buffer archive = {0};
    append(&archive, "PFS0", 4);
    append_number(&archive, 2, 4);
    append_number(&archive, sizeof(names), 4);
    append_number(&archive, 0, 4);
    append_number(&archive, 0, 8);
    append_number(&archive, content->size, 8);
    append_number(&archive, 0, 8);
    append_number(&archive, content->size, 8);
    append_number(&archive, strlen(TICKET), 8);
    append_number(&archive, second_name, 8);
    append(&archive, names, sizeof(names));
    append(&archive, content->bytes, content->size);
    append(&archive, TICKET, strlen(TICKET));
    return archive;
}

static void make_game(size_t body_size, Packing packing, Buffer *nsz, Buffer *nsp)
{
    uint8_t header[NCA_HEADER_SIZE];
    char name[33];
    memset(header, 0xC3, sizeof(header));
    uint8_t *body = make_plain_body(body_size, packing);
    Buffer nca = make_nca(header, body, body_size);
    Buffer ncz = make_ncz(header, body, body_size, packing);
    checksum_name(&nca, name);
    *nsz = make_archive(name, "ncz", &ncz);
    *nsp = make_archive(name, "nca", &nca);
    free(body);
    free(nca.bytes);
    free(ncz.bytes);
}

/* ---- files ---- */

static void write_file(const char *path, const void *data, size_t size)
{
    FILE *file = fopen(path, "wb");
    fwrite(data, 1, size, file);
    fclose(file);
}

static bool file_equals(const char *path, const void *data, size_t size)
{
    uint8_t *found = malloc(size + 1);
    FILE *file = fopen(path, "rb");
    bool equal = file && fread(found, 1, size + 1, file) == size && memcmp(found, data, size) == 0;
    if (file)
        fclose(file);
    free(found);
    return equal;
}

static bool file_exists(const char *path)
{
    return access(path, F_OK) == 0;
}

static void remember_read(void *context, uint64_t read, uint64_t total)
{
    *(bool *)context = read == total;
}

static Error unpack(const Buffer *nsz, bool *read_to_the_end, NszSummary *summary)
{
    ProgressListener listener = {.on_read = remember_read, .context = read_to_the_end};
    write_file("game.nsz", nsz->bytes, nsz->size);
    remove("game.nsp");
    return nsz_unpack("game.nsz", "game.nsp", listener, summary);
}

/* ---- tests ---- */

static void test_sha256_known_answer(void)
{
    static const uint8_t EXPECTED[4] = {0xba, 0x78, 0x16, 0xbf};
    Sha256 hash;
    uint8_t digest[SHA256_DIGEST_SIZE];
    sha256_init(&hash);
    sha256_update(&hash, "abc", 3);
    sha256_final(&hash, digest);
    CHECK(memcmp(digest, EXPECTED, sizeof(EXPECTED)) == 0);
}

/* Test cases 1 and 2 of the AES-GCM specification hold these two blocks. */
static void test_aes_ctr_known_answer(void)
{
    static const uint8_t EXPECTED[32] = {0x66, 0xe9, 0x4b, 0xd4, 0xef, 0x8a, 0x2c, 0x3b, 0x88, 0x4c, 0xfa,
                                         0x59, 0xca, 0x34, 0x2b, 0x2e, 0x58, 0xe2, 0xfc, 0xce, 0xfa, 0x7e,
                                         0x30, 0x61, 0x36, 0x7f, 0x1d, 0x57, 0xa4, 0xe7, 0x45, 0x5a};
    static const uint8_t ZERO[16] = {0};
    AesCtr cipher;
    uint8_t data[32] = {0};
    aes_ctr_init(&cipher, ZERO, ZERO);
    aes_ctr_apply(&cipher, 0, data, 5);
    aes_ctr_apply(&cipher, 5, data + 5, sizeof(data) - 5);
    CHECK(memcmp(data, EXPECTED, sizeof(EXPECTED)) == 0);
}

static void check_unpacks(size_t body_size, Packing packing)
{
    Buffer nsz, nsp;
    NszSummary summary;
    bool read_to_the_end = false;
    make_game(body_size, packing, &nsz, &nsp);
    CHECK(unpack(&nsz, &read_to_the_end, &summary) == NULL);
    CHECK(file_equals("game.nsp", nsp.bytes, nsp.size));
    CHECK(!file_exists("game.nsp.part"));
    CHECK(read_to_the_end);
    CHECK(summary.files == 2 && summary.verified == 1 && summary.size == nsp.size);
    free(nsz.bytes);
    free(nsp.bytes);
}

static void test_unpacks_a_stream(void)
{
    check_unpacks(3000001, AS_STREAM);
}

/* The last output buffer is then exactly full when the stream ends. */
static void test_unpacks_a_stream_of_whole_megabytes(void)
{
    check_unpacks(2 << 20, AS_STREAM_OF_ONE_BYTE);
}

static void test_unpacks_blocks(void)
{
    check_unpacks(5 * BLOCK_SIZE + 123, AS_BLOCKS);
}

static void check_refuses(const Buffer *nsz)
{
    NszSummary summary;
    bool read_to_the_end;
    CHECK(unpack(nsz, &read_to_the_end, &summary) != NULL);
    CHECK(!file_exists("game.nsp"));
    CHECK(!file_exists("game.nsp.part"));
}

static void test_refuses_a_damaged_file(void)
{
    Buffer nsz, nsp;
    make_game(100000, AS_STREAM, &nsz, &nsp);
    nsz.bytes[nsz.size / 2] ^= 1;
    check_refuses(&nsz);
    free(nsz.bytes);
    free(nsp.bytes);
}

static void test_refuses_a_file_that_is_cut_off(void)
{
    Buffer nsz, nsp;
    make_game(100000, AS_BLOCKS, &nsz, &nsp);
    nsz.size -= 5000;
    check_refuses(&nsz);
    free(nsz.bytes);
    free(nsp.bytes);
}

static void test_refuses_another_kind_of_file(void)
{
    char text[] = "this is a text file and not a game";
    Buffer nsz = {(uint8_t *)text, sizeof(text)};
    check_refuses(&nsz);
}

static void test_reads_a_job(void)
{
    static const char JOB[] = "42\n/data/My Game.nsz\n/data/My Game.nsp\n";
    Job job;
    write_file("job", JOB, strlen(JOB));
    CHECK(job_read(&job, "job") == NULL);
    CHECK(strcmp(job.id, "42") == 0);
    CHECK(strcmp(job.source, "/data/My Game.nsz") == 0);
    CHECK(strcmp(job.destination, "/data/My Game.nsp") == 0);
}

static void test_refuses_half_a_job(void)
{
    static const char HALF[] = "42\n/data/My Game.nsz\n/data/My Ga";
    Job job;
    write_file("job", HALF, strlen(HALF));
    CHECK(job_read(&job, "job") != NULL);
    CHECK(job_read(&job, "no-such-job") != NULL);
}

static void test_writes_the_status(void)
{
    static const char RUNNING[] = "job=42 state=running read=10 total=20 files=0 verified=0 size=0 error=\n";
    static const char FAILED[] = "job=42 state=failed read=10 total=20 files=1 verified=0 size=0 error=no luck\n";
    NszSummary summary = {.files = 1};
    Status status;
    CHECK(status_open(&status, "status") == NULL);
    status.job_id = "42";
    status_running(&status, 10, 20);
    CHECK(file_equals("status", RUNNING, strlen(RUNNING)));
    status_finished(&status, &summary, "no luck");
    CHECK(file_equals("status", FAILED, strlen(FAILED)));
    close(status.file);
}

static void test_only_one_run_holds_the_status(void)
{
    Status status, second;
    int refused = 0;
    CHECK(status_open(&status, "status") == NULL);
    if (fork() == 0)
        _exit(status_open(&second, "status") ? 1 : 0);
    wait(&refused);
    CHECK(WIFEXITED(refused) && WEXITSTATUS(refused) == 1);
    close(status.file);
}

int main(void)
{
    char folder[] = "/tmp/nsz-unpack-test-XXXXXX";
    if (!mkdtemp(folder) || chdir(folder) != 0)
        return 1;

    test_sha256_known_answer();
    test_aes_ctr_known_answer();
    test_unpacks_a_stream();
    test_unpacks_a_stream_of_whole_megabytes();
    test_unpacks_blocks();
    test_refuses_a_damaged_file();
    test_refuses_a_file_that_is_cut_off();
    test_refuses_another_kind_of_file();
    test_reads_a_job();
    test_refuses_half_a_job();
    test_writes_the_status();
    test_only_one_run_holds_the_status();

    static const char *const LEFT_BEHIND[] = {"game.nsz", "game.nsp", "job", "status"};
    for (size_t i = 0; i < sizeof(LEFT_BEHIND) / sizeof(LEFT_BEHIND[0]); i++)
        remove(LEFT_BEHIND[i]);
    if (chdir("/") == 0)
        rmdir(folder);
    printf(failures ? "%d checks failed\n" : "all checks passed\n", failures);
    return failures ? 1 : 0;
}
