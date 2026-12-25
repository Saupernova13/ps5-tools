/* Unpacks one .nsz (a compressed Switch game) on the PS5 itself. Sent by Expand-PS5Nsz.
 *
 * Reads the job from /data/nsz-unpack.job and keeps its progress and result in /data/nsz-unpack.txt.
 * Built with ps5-payload-dev SDK v0.45 and zstd 1.5.7 (LICENSE.zstd).
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include <ps5/klog.h>

#include "job.h"
#include "nsz.h"
#include "status.h"

#define JOB_FILE "/data/nsz-unpack.job"
#define STATUS_FILE "/data/nsz-unpack.txt"

static void show_progress(void *context, uint64_t read, uint64_t total)
{
    status_running(context, read, total);
}

static Error run_job(Status *status, NszSummary *summary)
{
    static Job job; /* the status keeps pointing at its id */
    Error error = job_read(&job, JOB_FILE);
    if (error)
        return error;
    status->job_id = job.id;
    klog_printf("[nsz-unpack] unpacking %s\n", job.source);
    ProgressListener listener = {.on_read = show_progress, .context = status};
    return nsz_unpack(job.source, job.destination, listener, summary);
}

int main(void)
{
    Status status;
    NszSummary summary = {0};
    Error error = status_open(&status, STATUS_FILE);
    if (!error) {
        error = run_job(&status, &summary);
        status_finished(&status, &summary, error);
    }
    klog_printf("[nsz-unpack] %s\n", error ? error : "done");
    return error ? 1 : 0;
}
