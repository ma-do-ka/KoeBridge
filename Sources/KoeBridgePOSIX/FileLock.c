#include "KoeBridgePOSIX.h"
#include <errno.h>
#include <sys/file.h>

int KBFileLockTryExclusive(int fd) {
    if (fd < 0) {
        errno = EBADF;
        return -1;
    }
    int rc;
    do {
        rc = flock(fd, LOCK_EX | LOCK_NB);
    } while (rc == -1 && errno == EINTR);
    return rc;
}
