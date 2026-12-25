/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "status.h"

#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#define LINE_SIZE 512

Error status_open(Status *status, const char *path)
{
    memset(status, 0, sizeof(*status));
    status->job_id = "none";
    status->file = open(path, O_RDWR | O_CREAT, 0666);
    if (status->file < 0)
        return "cannot open the status file";
    /* the lock ends with the program, also after a crash */
    struct flock whole_file = {.l_type = F_WRLCK, .l_whence = SEEK_SET};
    return fcntl(status->file, F_SETLK, &whole_file) == 0 ? NULL : "another file is being unpacked";
}

static void write_line(Status *status, const char *state, const NszSummary *summary, const char *error)
{
    char line[LINE_SIZE];
    int length = snprintf(line, sizeof(line),
                          "job=%s state=%s read=%llu total=%llu files=%u verified=%u size=%llu error=%s\n",
                          status->job_id, state, (unsigned long long)status->read, (unsigned long long)status->total,
                          summary->files, summary->verified, (unsigned long long)summary->size, error);
    /* overwrite, then cut: a reader always finds a complete first line */
    if (pwrite(status->file, line, length, 0) == length && ftruncate(status->file, length) == 0)
        status->last_written = time(NULL);
}

void status_running(Status *status, uint64_t read, uint64_t total)
{
    static const NszSummary NOTHING_YET = {0};
    status->read = read;
    status->total = total;
    if (time(NULL) != status->last_written)
        write_line(status, "running", &NOTHING_YET, "");
}

void status_finished(Status *status, const NszSummary *summary, Error error)
{
    write_line(status, error ? "failed" : "done", summary, error ? error : "");
}
