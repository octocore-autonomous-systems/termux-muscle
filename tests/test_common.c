/* SPDX-License-Identifier: MPL-2.0 */
#include "tm.h"
#include <assert.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

static void rejects_json(const char *s, size_t n) {
    fflush(NULL);
    pid_t child = fork();
    assert(child >= 0);
    if (!child) {
        int null = open("/dev/null", O_WRONLY);
        assert(null >= 0);
        dup2(null, 2);
        close(null);
        json_object_put(tm_json_parse(s, n));
        _exit(0);
    }
    int status;
    assert(waitpid(child, &status, 0) == child);
    if (!WIFEXITED(status) || WEXITSTATUS(status) == 0)
        fprintf(stderr, "Unexpected JSON acceptance: %.*s\n", (int)n, s);
    assert(WIFEXITED(status) && WEXITSTATUS(status) != 0);
}
int main(void) {
    char near_limit[PATH_MAX];
    memset(near_limit, 'a', sizeof near_limit);
    near_limit[PATH_MAX - 4] = 0;
    char *joined = tm_path(near_limit, "b");
    assert(strlen(joined) == PATH_MAX - 2 && joined[PATH_MAX - 4] == '/' &&
           joined[PATH_MAX - 3] == 'b');
    assert(!memcmp(joined, near_limit, PATH_MAX - 4));
    free(joined);
    near_limit[PATH_MAX - 4] = 'a';
    near_limit[PATH_MAX - 3] = 0;
    fflush(NULL);
    pid_t path_child = fork();
    assert(path_child >= 0);
    if (!path_child) {
        int null = open("/dev/null", O_WRONLY);
        assert(null >= 0);
        dup2(null, 2);
        close(null);
        free(tm_path(near_limit, "b"));
        _exit(0);
    }
    int path_status;
    assert(waitpid(path_child, &path_status, 0) == path_child);
    assert(WIFEXITED(path_status) && WEXITSTATUS(path_status));
    puts("PASS C unit: joined paths preserve exact boundary bytes and reject excessive length");
    assert(tm_version_valid("0.1.0"));
    assert(tm_version_valid("2.1.270"));
    const char *invalid[] = {"", "2.1", "2.1.0-beta", "02.1.0", "-1.0.0", "2.1.0\n", "2.1.0/../x"};
    for (size_t i = 0; i < sizeof invalid / sizeof *invalid; i++)
        assert(!tm_version_valid(invalid[i]));
    assert(tm_release_valid("2.1.270-012345abcdef"));
    assert(!tm_release_valid("../../2.1.270-012345abcdef"));
    assert(!tm_release_valid("2.1.270-012345abcdeg"));
    puts("PASS C unit: versions and release identifiers cannot contain paths or shell syntax");
    /* Boundaries written out independently of tm.h: a version has at most 48
     * characters and a release ID at most 61 (version, hyphen, 12 hex). */
    char version[64] = "1.2.";
    memset(version + 4, '9', 44);
    version[48] = 0;
    assert(strlen(version) == 48 && tm_version_valid(version));
    char release[80];
    snprintf(release, sizeof release, "%s-0123456789ab", version);
    assert(strlen(release) == 61 && tm_release_valid(release));
    version[48] = '9';
    version[49] = 0;
    assert(!tm_version_valid(version));
    snprintf(release, sizeof release, "%s-0123456789ab", version);
    assert(!tm_release_valid(release));
    const char *groups[] = {"1.2.3.4", "1..3", "1.2.", ".1.2", "1.02.3", "1.2.03", "1.2.3."};
    for (size_t i = 0; i < sizeof groups / sizeof *groups; i++)
        assert(!tm_version_valid(groups[i]));
    assert(tm_version_valid("0.0.0") && tm_version_valid("10.20.30"));
    assert(!tm_release_valid("2.1.270-0123456789a") && !tm_release_valid("2.1.270-0123456789abc"));
    char now[40];
    memset(now, 'x', sizeof now);
    tm_now(now);
    assert(strlen(now) == 20 && now[4] == '-' && now[7] == '-' && now[10] == 'T' &&
           now[13] == ':' && now[16] == ':' && now[19] == 'Z');
    puts("PASS C unit: version and release ID length boundaries, malformed groups and UTC text");
    /* A musl loader pin is one of Alpine's two exact addresses: the archive of
     * a numbered release, which Alpine keeps, or the package of one build,
     * which Alpine replaces. */
    const char *build = "1.2.6-r3";
    assert(tm_musl_source(TM_ALPINE
                          "v3.24/releases/aarch64/alpine-minirootfs-3.24.4-aarch64.tar.gz",
                          build) == TM_MUSL_SOURCE_RELEASE);
    assert(tm_musl_source(TM_ALPINE "v3.5/releases/aarch64/alpine-minirootfs-3.5.0-aarch64.tar.gz",
                          build) == TM_MUSL_SOURCE_RELEASE);
    assert(tm_musl_source(TM_ALPINE
                          "v3.20/releases/aarch64/alpine-minirootfs-3.20.10-aarch64.tar.gz",
                          build) == TM_MUSL_SOURCE_RELEASE);
    assert(tm_musl_source(TM_ALPINE "v3.24/main/aarch64/musl-1.2.6-r3.apk", build) ==
           TM_MUSL_SOURCE_PACKAGE);
    /* Branch and release numbers have up to four digits. */
    assert(tm_musl_source(TM_ALPINE "v3456.2345/releases/aarch64/"
                                    "alpine-minirootfs-3456.2345.4444-aarch64.tar.gz",
                          build) == TM_MUSL_SOURCE_RELEASE);
    const char *refused[] = {
        "", TM_ALPINE,
        /* The package of another build than the pin names. */
        TM_ALPINE "v3.24/main/aarch64/musl-1.2.6-r2.apk",
        TM_ALPINE "v3.24/community/aarch64/musl-1.2.6-r3.apk",
        TM_ALPINE "v3.24/main/x86_64/musl-1.2.6-r3.apk",
        /* A release of another branch, a release candidate, no patch number. */
        TM_ALPINE "v3.24/releases/aarch64/alpine-minirootfs-3.23.4-aarch64.tar.gz",
        TM_ALPINE "v3.24/releases/aarch64/alpine-minirootfs-3.24.0_rc1-aarch64.tar.gz",
        TM_ALPINE "v3.24/releases/aarch64/alpine-minirootfs-3.24-aarch64.tar.gz",
        TM_ALPINE "v3.24/releases/aarch64/alpine-minirootfs-3.24.-aarch64.tar.gz",
        TM_ALPINE "v3.24/releases/aarch64/alpine-minirootfs-3.24.04-aarch64.tar.gz",
        TM_ALPINE "v3.24/releases/aarch64/alpine-minirootfs-3.24.44444-aarch64.tar.gz",
        TM_ALPINE "v34567.24/releases/aarch64/alpine-minirootfs-34567.24.4-aarch64.tar.gz",
        TM_ALPINE "v3/releases/aarch64/alpine-minirootfs-3.4-aarch64.tar.gz",
        TM_ALPINE "v03.24/releases/aarch64/alpine-minirootfs-03.24.4-aarch64.tar.gz",
        /* Another architecture or product, or anything after the file name. */
        TM_ALPINE "v3.24/releases/x86_64/alpine-minirootfs-3.24.4-x86_64.tar.gz",
        TM_ALPINE "v3.24/releases/aarch64/alpine-minirootfs-3.24.4-x86_64.tar.gz",
        TM_ALPINE "v3.24/releases/aarch64/alpine-standard-3.24.4-aarch64.iso",
        TM_ALPINE "v3.24/releases/aarch64/alpine-minirootfs-3.24.4-aarch64.tar.gz.asc",
        TM_ALPINE "v3.24/releases/aarch64/alpine-minirootfs-3.24.4-aarch64.tar.gz?mirror=1",
        TM_ALPINE "v3.24/releases/aarch64/alpine-minirootfs-3.24.4-aarch64.tar.gz ",
        TM_ALPINE "v3.24/releases/aarch64/../aarch64/alpine-minirootfs-3.24.4-aarch64.tar.gz",
        TM_ALPINE "v3.24//releases/aarch64/alpine-minirootfs-3.24.4-aarch64.tar.gz",
        /* Names that move: a branch alias and the rolling development branch. */
        TM_ALPINE "latest-stable/releases/aarch64/alpine-minirootfs-3.24.4-aarch64.tar.gz",
        TM_ALPINE "edge/releases/aarch64/alpine-minirootfs-20261101-aarch64.tar.gz",
        TM_ALPINE "V3.24/releases/aarch64/alpine-minirootfs-3.24.4-aarch64.tar.gz",
        /* Another scheme or host. */
        "http://dl-cdn.alpinelinux.org/alpine/v3.24/releases/aarch64/alpine-minirootfs-3.24.4-aarch64.tar.gz",
        "https://dl-cdn.alpinelinux.org.attacker.example/alpine/v3.24/releases/aarch64/alpine-minirootfs-3.24.4-aarch64.tar.gz",
        "https://attacker.example/alpine/v3.24/releases/aarch64/alpine-minirootfs-3.24.4-aarch64.tar.gz"};
    for (size_t i = 0; i < sizeof refused / sizeof *refused; i++) {
        if (tm_musl_source(refused[i], build) != TM_MUSL_SOURCE_INVALID)
            fprintf(stderr, "Unexpected loader source acceptance: %s\n", refused[i]);
        assert(tm_musl_source(refused[i], build) == TM_MUSL_SOURCE_INVALID);
    }
    assert(tm_musl_source(NULL, build) == TM_MUSL_SOURCE_INVALID);
    assert(tm_musl_source(TM_ALPINE "v3.24/main/aarch64/musl-1.2.6-r3.apk", NULL) ==
           TM_MUSL_SOURCE_INVALID);
    puts("PASS C unit: a musl loader pin is an exact Alpine release archive or package address");
    /* Every byte below the space and DEL are ASCII controls; the space, the
     * other printable characters and UTF-8 bytes are not. */
    for (unsigned c = 0; c <= 0xff; c++)
        assert(tm_ascii_control((unsigned char)c) == (c <= 0x1f || c == 0x7f));
    puts("PASS C unit: ASCII controls are 0x00 to 0x1f and 0x7f, never the space or UTF-8 bytes");
    const char *bad[] = {"{", "[]", "{}{}", "{\"x\":NaN}", "{\"x\":1,}", "{\"x\":\"\xff\"}"};
    for (size_t i = 0; i < sizeof bad / sizeof *bad; i++)
        rejects_json(bad[i], strlen(bad[i]));
    rejects_json("{}\0junk", 7);
    const char *nul_key = "{\"schema\\u0000ignored\":1}";
    const char *nul_value = "{\"value\":\"\\u0000\"}";
    rejects_json(nul_key, strlen(nul_key));
    rejects_json(nul_value, strlen(nul_value));
    char deep[2048];
    size_t at = 0;
    for (int i = 0; i < 40; i++) {
        memcpy(deep + at, "{\"x\":", 5);
        at += 5;
    }
    deep[at++] = '0';
    for (int i = 0; i < 40; i++)
        deep[at++] = '}';
    rejects_json(deep, at);
    /* 32 levels are accepted and 33 are not, written out here independently
     * of TM_JSON_MAX_DEPTH. A member's scalar value is a level of its own:
     * 32 empty objects or 31 objects around a number make 32. */
    for (int levels = 32; levels <= 33; levels++)
        for (int scalar = 0; scalar <= 1; scalar++) {
            int objects = levels - scalar;
            at = 0;
            for (int i = 1; i < objects; i++) {
                memcpy(deep + at, "{\"x\":", 5);
                at += 5;
            }
            memcpy(deep + at, scalar ? "{\"x\":0}" : "{}", scalar ? 7 : 2);
            at += scalar ? 7 : 2;
            for (int i = 1; i < objects; i++)
                deep[at++] = '}';
            if (levels == 33)
                rejects_json(deep, at);
            else
                json_object_put(tm_json_parse(deep, at));
        }
    const char *valid = "{\"quoted\":\"$(false)\",\"n\":1}\n";
    json_object *j = tm_json_parse(valid, strlen(valid));
    assert(!strcmp(tm_json_string(j, "quoted"), "$(false)"));
    json_object_put(j);
    const char *literal = "{\"literal\":\"\\\\u0000\",\"encoded\":\"\\u005cu0000\"}";
    j = tm_json_parse(literal, strlen(literal));
    assert(!strcmp(tm_json_string(j, "literal"), "\\u0000"));
    assert(!strcmp(tm_json_string(j, "encoded"), "\\u0000"));
    json_object_put(j);
    puts(
        "PASS C unit: bounded strict UTF-8 JSON rejects truncation, trailing objects and excessive nesting");
    char template[4096];
    snprintf(template, sizeof template, "%s/tm-common.XXXXXX",
             getenv("TMPDIR") ? getenv("TMPDIR") : "/tmp");
    char *root = mkdtemp(template);
    assert(root);
    char *p = tm_path(root, "state.json");
    tm_atomic_write(p, "before", 6, 0600);
    tm_atomic_write(p, "after", 5, 0600);
    size_t size;
    char *value = tm_read_file(p, 100, &size);
    assert(size == 5 && !strcmp(value, "after"));
    free(value);
    struct stat st;
    assert(!stat(p, &st));
    assert((st.st_mode & 0777) == 0600);
    char digest[65];
    tm_sha256(p, digest);
    assert(!strcmp(digest, "f39592393ef0859cb196a52693d2cea00fb2df784b3c04ae54aa7cadb8e562f8"));
    puts(
        "PASS C unit: atomic replacement preserves complete bytes, private permissions and known digest");
    /* SHA-256 text: 64 lowercase hex digits and a NUL in 65 bytes (FIPS 180-4
     * test vector "abc"). */
    char *abc = tm_path(root, "abc.txt");
    tm_atomic_write(abc, "abc", 3, 0600);
    char text[80];
    memset(text, 'x', sizeof text);
    tm_sha256(abc, text);
    assert(!strcmp(text, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"));
    assert(text[64] == 0 && text[65] == 'x');
    assert(tm_hex_valid(text, 64));
    text[63] = 0;
    assert(!tm_hex_valid(text, 64));
    assert(!tm_hex_valid("BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD", 64));
    assert(!tm_hex_valid("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad0", 64));
    free(abc);
    puts("PASS C unit: SHA-256 text is 64 lowercase digits and a NUL; short, long and upper case "
         "digests are refused");
    char *link = tm_path(root, "foreign.json");
    assert(!symlink(p, link));
    fflush(NULL);
    pid_t child = fork();
    assert(child >= 0);
    if (!child) {
        int null = open("/dev/null", O_WRONLY);
        dup2(null, 2);
        close(null);
        tm_atomic_write(link, "bad", 3, 0600);
        _exit(0);
    }
    int status;
    assert(waitpid(child, &status, 0) == child);
    assert(WIFEXITED(status) && WEXITSTATUS(status));
    value = tm_read_file(p, 100, &size);
    assert(size == 5 && !strcmp(value, "after"));
    free(value);
    assert(!lstat(link, &st) && S_ISLNK(st.st_mode));
    puts("PASS C unit: unsafe metadata symlink and its target are preserved");
    j = json_object_new_object();
    json_object_object_add(j, "payload", json_object_new_string(""));
    size_t overhead = strlen(json_object_to_json_string_ext(j, JSON_C_TO_STRING_PRETTY |
                                                                   JSON_C_TO_STRING_NOSLASHESCAPE));
    size_t payload_size = TM_METADATA_MAX - overhead;
    char *large = tm_alloc(payload_size + 1);
    memset(large, 'a', payload_size);
    json_object_object_add(j, "payload", json_object_new_string_len(large, (int)payload_size));
    free(large);
    assert(strlen(json_object_to_json_string_ext(
               j, JSON_C_TO_STRING_PRETTY | JSON_C_TO_STRING_NOSLASHESCAPE)) == TM_METADATA_MAX);
    fflush(NULL);
    child = fork();
    assert(child >= 0);
    if (!child) {
        int null = open("/dev/null", O_WRONLY);
        dup2(null, 2);
        close(null);
        tm_json_write(p, j);
        _exit(0);
    }
    assert(waitpid(child, &status, 0) == child);
    assert(WIFEXITED(status) && WEXITSTATUS(status));
    value = tm_read_file(p, 100, &size);
    assert(size == 5 && !strcmp(value, "after"));
    free(value);
    json_object_put(j);
    puts("PASS C unit: metadata at the size boundary cannot publish a file its reader rejects");
    char *fifo = tm_path(root, "metadata.fifo");
    assert(!mkfifo(fifo, 0600));
    for (int operation = 0; operation < 2; operation++) {
        fflush(NULL);
        child = fork();
        assert(child >= 0);
        if (!child) {
            int null = open("/dev/null", O_WRONLY);
            dup2(null, 2);
            close(null);
            alarm(2);
            if (operation)
                tm_sha256(fifo, digest);
            else {
                value = tm_read_file(fifo, 100, &size);
                free(value);
            }
            _exit(0);
        }
        assert(waitpid(child, &status, 0) == child);
        assert(WIFEXITED(status) && WEXITSTATUS(status));
    }
    puts("PASS C unit: FIFO metadata and payload paths reject immediately without a writer");
    unlink(fifo);
    free(fifo);
    unlink(link);
    unlink(p);
    rmdir(root);
    free(link);
    free(p);
    return 0;
}
