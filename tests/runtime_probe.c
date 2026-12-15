/* SPDX-License-Identifier: MPL-2.0 */
/* Disposable executable fixture. It never reads account data or uses a network. */
#define _GNU_SOURCE 1
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <unistd.h>

extern char **environ;

/* The fixture's own exit statuses. Only tests/test_runtime.sh reads them, and
 * it writes the numbers out itself. 71 follows sysexits' EX_OSERR for an exec
 * that failed; the rest are distinct so a failure names its step. */
enum failure {
    BAD_USAGE = 64,
    EXEC_FAILED = 71,
    SELF_PATH_UNREADABLE = 72,
    SELF_PATH_MISMATCH = 73,
    READY_FILE_FAILED = 74,
    FORK_FAILED = 75,
    SETSID_FAILED = 76,
    RECORD_FILE_FAILED = 77,
};

/* Every mode is named by the first argument and takes its operands after it.
 * Each mode below numbers its own operands from FIRST_OPERAND; the layouts
 * differ, so they share no index names. */
enum position { MODE = 1, FIRST_OPERAND };

static void hex(const char *label, const char *value) {
    printf("%s:", label);
    for (const unsigned char *p = (const unsigned char *)value; *p; ++p)
        printf("%02x", *p);
    putchar('\n');
}

static void execute(char **command) {
    execve(command[0], command, environ);
    perror("fixture exec");
    exit(EXEC_FAILED);
}

/* The executable's own path, as the native backend reads it in src/native.c,
 * with a path's capacity. False if it cannot be read. */
static int read_self(char self[static PATH_MAX]) {
    ssize_t size = readlink("/proc/self/exe", self, PATH_MAX - 1);
    if (size < 0)
        return 0;
    self[size] = '\0';
    return 1;
}

static int unsupported(void) {
    fputs("fixture: unsupported invocation\n", stderr);
    return BAD_USAGE;
}

/* Print the arguments from index first on, the environment a launch controls
 * and whether the release lease survived exec. */
static int report(int argc, char **argv, int first) {
    for (int i = first; i < argc; ++i)
        hex("arg", argv[i]);
    const char *names[] = {"LD_PRELOAD",
                           "LD_LIBRARY_PATH",
                           "TM_PRELOAD",
                           "TM_LIBRARY_PATH",
                           "TM_RESOLV_CONF",
                           "DISABLE_AUTOUPDATER",
                           "USE_BUILTIN_RIPGREP",
                           "TM_CUSTOM_TEST",
                           "TMPDIR",
                           "BUN_TMPDIR",
                           "CLAUDE_CODE_TMPDIR",
                           "SSL_CERT_FILE",
                           "SHELL",
                           "PATH"};
    for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); ++i) {
        const char *value = getenv(names[i]);
        if (value)
            hex(names[i], value);
    }
    const char *fd_text = getenv("TM_RELEASE_FD");
    int flags = fd_text ? fcntl(atoi(fd_text), F_GETFD) : -1;
    puts(flags >= 0 && !(flags & FD_CLOEXEC) ? "lease:inherited" : "lease:missing");
    if (getenv("TM_PROBE_SIGNAL"))
        raise(atoi(getenv("TM_PROBE_SIGNAL")));
    return getenv("TM_PROBE_EXIT") ? atoi(getenv("TM_PROBE_EXIT")) : 0;
}

int main(int argc, char **argv) {
    const char *name = strrchr(argv[0], '/');
    name = name ? name + 1 : argv[0];
    /* PRoot's own arguments start where a mode would. */
    if (strcmp(name, "proot") == 0)
        return report(argc, argv, MODE);
    const char *mode = argc > MODE ? argv[MODE] : "";
    /* A native release is started directly, so the fixture reports as itself. */
    if (strcmp(mode, "--report") == 0) {
        hex("self", argv[0]);
        return report(argc, argv, FIRST_OPERAND);
    }
    if (strcmp(mode, "--shell") == 0) {
        char *command[] = {"/bin/sh", "-c", "test -n \"$BASH_VERSION\" && printf shell-ok", NULL};
        execute(command);
    }
    if (strcmp(mode, "--portable") == 0) {
        /* The operands are a whole command line, run as it is. */
        enum { COMMAND = FIRST_OPERAND, MINIMUM_COUNT };
        if (argc < MINIMUM_COUNT)
            return unsupported();
        execute(argv + COMMAND);
    }
    if (strcmp(mode, "--nested") == 0) {
        enum { CORE = FIRST_OPERAND, ROOT, PREFIX, ARGUMENT_COUNT };
        if (argc != ARGUMENT_COUNT)
            return unsupported();
        char self[PATH_MAX];
        if (!read_self(self))
            return SELF_PATH_UNREADABLE;
        char *command[] = {argv[CORE], "run", argv[ROOT],    argv[PREFIX], "current",
                           "normal",   "--",  "--self-path", self,         NULL};
        execute(command);
    }
    if (strcmp(mode, "--nested-exact") == 0) {
        enum { CORE = FIRST_OPERAND, ROOT, PREFIX, RELEASE, ARGUMENT_COUNT };
        if (argc != ARGUMENT_COUNT)
            return unsupported();
        char *command[] = {argv[CORE], "run", argv[ROOT],    argv[PREFIX], argv[RELEASE],
                           "probe",    "--",  "--native-ok", NULL};
        execute(command);
    }
    if (strcmp(mode, "--nested-shell-probe") == 0) {
        enum { CORE = FIRST_OPERAND, ROOT, PREFIX, ARGUMENT_COUNT };
        if (argc != ARGUMENT_COUNT)
            return unsupported();
        char *command[] = {argv[CORE], "shell-probe", argv[ROOT], argv[PREFIX], "current", NULL};
        execute(command);
    }
    if (strcmp(mode, "--native-ok") == 0) {
        if (argc != FIRST_OPERAND)
            return unsupported();
        puts("native-ok");
        return 0;
    }
    if (strcmp(mode, "--exec-argv0") == 0) {
        /* The program's argument vector starts with the argv[0] to give it. */
        enum { PROGRAM = FIRST_OPERAND, PROGRAM_ARGV, MINIMUM_COUNT };
        if (argc < MINIMUM_COUNT)
            return unsupported();
        execve(argv[PROGRAM], argv + PROGRAM_ARGV, environ);
        perror("fixture custom argv0 exec");
        return EXEC_FAILED;
    }
    if (strcmp(mode, "--self-path") == 0) {
        enum { EXPECTED_PATH = FIRST_OPERAND, ARGUMENT_COUNT };
        if (argc != ARGUMENT_COUNT)
            return unsupported();
        char self[PATH_MAX];
        if (!read_self(self))
            return SELF_PATH_UNREADABLE;
        if (strcmp(self, argv[EXPECTED_PATH]) != 0)
            return SELF_PATH_MISMATCH;
        puts("native-identity-ok");
        return 0;
    }
    if (strcmp(mode, "--hold") == 0) {
        enum { READY_FILE = FIRST_OPERAND, ARGUMENT_COUNT };
        if (argc != ARGUMENT_COUNT)
            return unsupported();
        FILE *ready = fopen(argv[READY_FILE], "w");
        if (!ready)
            return READY_FILE_FAILED;
        fprintf(ready, "%ld\n", (long)getpid());
        fclose(ready);
        for (;;)
            pause();
    }
    if (strcmp(mode, "--supervise") == 0) {
        /* The child holds RELEASE through CORE and writes READY_FILE; this
         * process records the child's process group in RECORD_FILE. */
        enum {
            CORE = FIRST_OPERAND,
            ROOT,
            PREFIX,
            RELEASE,
            READY_FILE,
            RECORD_FILE,
            ARGUMENT_COUNT
        };
        if (argc != ARGUMENT_COUNT)
            return unsupported();
        pid_t child = fork();
        if (child < 0)
            return FORK_FAILED;
        if (child == 0) {
            if (setsid() < 0)
                _exit(SETSID_FAILED);
            char *command[] = {argv[CORE], "run", argv[ROOT], argv[PREFIX],     argv[RELEASE],
                               "normal",   "--",  "--hold",   argv[READY_FILE], NULL};
            execute(command);
        }
        FILE *record = fopen(argv[RECORD_FILE], "w");
        if (!record)
            return RECORD_FILE_FAILED;
        fprintf(record, "%ld\n", (long)child);
        fclose(record);
        for (;;)
            pause();
    }
    return unsupported();
}
