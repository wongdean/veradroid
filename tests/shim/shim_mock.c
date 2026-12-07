/* stand-in for ext3 on a 3.0 kernel: fallocate and the posix_ wrappers are not supported (loaded after libvdshim.so) */
#define _GNU_SOURCE
#include <errno.h>
#include <netdb.h>
#include <sys/types.h>
int fallocate(int fd, int mode, off_t o, off_t l) { (void)o; (void)l; (void)mode; if (fd < 0) { errno = EBADF; return -1; } errno = EOPNOTSUPP; return -1; }
int fallocate64(int fd, int mode, off64_t o, off64_t l) { (void)o; (void)l; (void)mode; if (fd < 0) { errno = EBADF; return -1; } errno = EOPNOTSUPP; return -1; }
int posix_fallocate(int fd, off_t o, off_t l) { (void)o; (void)l; return fd < 0 ? EBADF : EOPNOTSUPP; }
int posix_fallocate64(int fd, off64_t o, off64_t l) { (void)o; (void)l; return fd < 0 ? EBADF : EOPNOTSUPP; }
int getaddrinfo(const char *node, const char *service, const struct addrinfo *hints, struct addrinfo **res) {
    (void)node; (void)service; (void)hints; if (res) *res = 0; return EAI_AGAIN;
}
int android_getaddrinfofornet(const char *hostname, const char *servname, const struct addrinfo *hints,
                              unsigned netid, unsigned mark, struct addrinfo **res) {
    (void)hostname; (void)servname; (void)hints; (void)netid; (void)mark; if (res) *res = 0; return EAI_AGAIN;
}
