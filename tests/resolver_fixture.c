/* SPDX-License-Identifier: MPL-2.0 */
/* Loads the native backend's resolver object into an initialized process and
 * reports what it left on the resolver descriptor. musl, which loads the
 * object in production, runs its constructor the same way after its own
 * startup. */
#define _GNU_SOURCE 1
#include <dlfcn.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

/* The descriptor this fixture inspects. Three places hold the same contract
 * independently: TM_RESOLVER_FD in src/native/tm-resolver.c opens the file
 * there, and the loader setting in src/native.c makes musl read
 * "/proc/self/fd/99" instead of "/etc/resolv.conf". The fixture keeps its own
 * copy, and tests/test_runtime.sh writes 99 out in its expectations, so a
 * change to either production definition fails the test instead of moving
 * the fixture with it. */
#define RESOLVER_FD 99
#define TEXT(value) #value
#define DESCRIPTOR_TEXT(value) TEXT(value)
#define RESOLVER_FD_PATH "/proc/self/fd/" DESCRIPTOR_TEXT(RESOLVER_FD)

enum argument { RESOLVER_OBJECT = 1, SCENARIO, ARGUMENT_COUNT };

/* This fixture's own statuses, in the sysexits range like fake patchelf's.
 * The numbers overlap but the meanings do not: fake patchelf's 65 is an
 * unreadable target and 66 a failed append, while here 65 means the
 * "occupied" descriptor could not be prepared and 66 that dlopen refused the
 * object. Each protocol is read only by its own test. */
enum failure {
    BAD_USAGE = 64,
    DESCRIPTOR_SETUP_FAILED = 65,
    LOAD_FAILED = 66,
};

int main(int argc, char **argv) {
    if (argc != ARGUMENT_COUNT)
        return BAD_USAGE;
    /* "occupied" starts with another file already on the descriptor. */
    if (!strcmp(argv[SCENARIO], "occupied")) {
        int fd = open("/dev/null", O_RDONLY);
        if (fd < 0 || dup2(fd, RESOLVER_FD) != RESOLVER_FD)
            return DESCRIPTOR_SETUP_FAILED;
        close(fd);
    }
    if (!dlopen(argv[RESOLVER_OBJECT], RTLD_NOW)) {
        fprintf(stderr, "%s\n", dlerror());
        return LOAD_FAILED;
    }
    /* A descriptor's target is a path, so it gets a path's capacity, as the
     * native backend's own readlink of /proc/self/exe does in src/native.c. */
    char target[PATH_MAX];
    ssize_t length = readlink(RESOLVER_FD_PATH, target, sizeof target - 1);
    if (length < 0) {
        puts("none");
        return 0;
    }
    target[length] = 0;
    int flags = fcntl(RESOLVER_FD, F_GETFD);
    printf("%d %s %s\n", RESOLVER_FD, flags >= 0 && (flags & FD_CLOEXEC) ? "cloexec" : "inherited",
           target);
    return 0;
}
