/* Ejects the disc in software, for a PS5 whose eject button does not work. Sent by Dismount-PS5Disc.
 *
 * The eject routine is from BD-EJ (https://github.com/SeregonWar/BD-EJ), Copyright (C) 2026 SeregonWar: open
 * /dev/cd0, CDIOCALLOW, CDIOCEJECT.
 * Built with ps5-payload-dev SDK v0.45; BD-EJ's own v0.1.1 release binary did not eject on firmware 13.60, this did.
 * Result: klog line "[disc-eject] ..." and /data/disc-eject.txt.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/cdio.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

#include <ps5/klog.h>

static void report(const char *dev, int open_errno, int allow_errno, int eject_errno)
{
    char line[256];
    snprintf(line, sizeof(line), "time=%ld dev=%s open=%d allow=%d eject=%d result=%s\n", (long)time(NULL), dev,
             open_errno, allow_errno, eject_errno, (open_errno == 0 && eject_errno == 0) ? "ejected" : "failed");
    klog_printf("[disc-eject] %s", line);
    FILE *f = fopen("/data/disc-eject.txt", "w");
    if (f) {
        fputs(line, f);
        fclose(f);
    }
}

int main(void)
{
    const char *dev = "/dev/cd0";
    int fd = open(dev, O_RDONLY | O_NONBLOCK);
    if (fd < 0) {
        dev = "/dev/cd1";
        fd = open(dev, O_RDONLY | O_NONBLOCK);
    }
    if (fd < 0) {
        report(dev, errno, -1, -1);
        return 1;
    }
    int allow_errno = ioctl(fd, CDIOCALLOW) == 0 ? 0 : errno; /* the tray lock; failure is not fatal */
    int eject_errno = ioctl(fd, CDIOCEJECT) == 0 ? 0 : errno;
    close(fd);
    report(dev, 0, allow_errno, eject_errno);
    return eject_errno == 0 ? 0 : 1;
}
