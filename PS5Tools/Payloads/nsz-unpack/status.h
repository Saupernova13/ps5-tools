/* The status file: one line that Expand-PS5Nsz reads while the job runs. SPDX-License-Identifier: GPL-3.0-or-later */
#pragma once

#include <stdint.h>
#include <time.h>

#include "error.h"
#include "nsz.h"

typedef struct {
    int file;
    const char *job_id;
    uint64_t read;
    uint64_t total;
    time_t last_written;
} Status;

/* Fails while another run holds the status file, so that two runs never write the same game. */
Error status_open(Status *status, const char *path);
void status_running(Status *status, uint64_t read, uint64_t total);
void status_finished(Status *status, const NszSummary *summary, Error error);
