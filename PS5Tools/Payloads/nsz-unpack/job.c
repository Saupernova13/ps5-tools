/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "job.h"

#include <stdbool.h>
#include <stdio.h>
#include <string.h>

/* False for a missing or empty line, and for one that does not fit. */
static bool read_line(FILE *file, char *line, int size)
{
    if (!fgets(line, size, file))
        return false;
    size_t length = strcspn(line, "\r\n");
    bool complete = line[length] != '\0';
    line[length] = '\0';
    return complete && length > 0;
}

Error job_read(Job *job, const char *path)
{
    memset(job, 0, sizeof(*job));
    FILE *file = fopen(path, "r");
    if (!file)
        return "there is no job file";
    bool complete = read_line(file, job->id, sizeof(job->id)) && read_line(file, job->source, sizeof(job->source)) &&
                    read_line(file, job->destination, sizeof(job->destination));
    fclose(file);
    return complete ? NULL : "the job file is not complete";
}
