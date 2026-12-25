/* What to unpack: a small text file that Expand-PS5Nsz writes. SPDX-License-Identifier: GPL-3.0-or-later */
#pragma once

#include "error.h"

#define JOB_ID_SIZE 64
#define JOB_PATH_SIZE 1024

typedef struct {
    char id[JOB_ID_SIZE];
    char source[JOB_PATH_SIZE];
    char destination[JOB_PATH_SIZE];
} Job;

/* The file holds the id, the source path and the destination path, one on each line. */
Error job_read(Job *job, const char *path);
