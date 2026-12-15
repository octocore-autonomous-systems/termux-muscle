/* SPDX-License-Identifier: MPL-2.0 */
/* Offline source fixtures. Never invoke a vendor binary or a package script. */
#include "tm.h"
#include <archive.h>
#include <archive_entry.h>
#include <elf.h>
#include <errno.h>
#include <fcntl.h>
#include <openssl/evp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define PACKAGE "@anthropic-ai/claude-code-linux-arm64-musl"
#define INTERPRETER "/lib/ld-musl-aarch64.so.1"
#define LIBC "libc.musl-aarch64.so.1"

static void value(json_object *obj, const char *key, const char *text) {
    json_object_object_add(obj, key, json_object_new_string(text));
}
static void platform_field(json_object *obj, const char *key, const char *text) {
    json_object *array = json_object_new_array();
    json_object_array_add(array, json_object_new_string(text));
    json_object_object_add(obj, key, array);
}
/* The synthetic image: one IMAGE_BYTES file loaded whole at IMAGE_BASE. The
 * ELF header comes first and the program headers follow it. Then come the
 * executable's interpreter string, its dynamic table, and its string table,
 * which begins with the empty string, so the first name is at index 1. The
 * loader keeps the strings the native backend looks for at LOADER_STRINGS.
 * These offsets belong to the fixture alone; the production reader finds
 * everything through the headers. */
enum image_layout {
    IMAGE_BYTES = 768,
    PROGRAM_HEADERS = sizeof(Elf64_Ehdr),
    INTERPRETER_STRING = 256,
    DYNAMIC_TABLE = 320,
    LOADER_STRINGS = 400,
    STRING_TABLE = 512,
    FIRST_NAME = 1,
};
#define IMAGE_BASE 0x400000
#define IMAGE_ALIGN 4096 /* one page */
enum { EXECUTABLE_HEADERS = 3, LOADER_HEADERS = 1, DYNAMIC_ENTRIES = 4 };
/* The executable's program headers: PT_LOAD, then PT_INTERP, then PT_DYNAMIC. */
enum {
    INTERPRETER_HEADER = PROGRAM_HEADERS + sizeof(Elf64_Phdr),
    DYNAMIC_HEADER = PROGRAM_HEADERS + 2 * sizeof(Elf64_Phdr),
};
_Static_assert(PROGRAM_HEADERS + EXECUTABLE_HEADERS * sizeof(Elf64_Phdr) <= INTERPRETER_STRING,
               "the program headers end before the interpreter string");
_Static_assert(DYNAMIC_TABLE + (DYNAMIC_ENTRIES + 1) * sizeof(Elf64_Dyn) <= LOADER_STRINGS &&
                   LOADER_STRINGS < STRING_TABLE && STRING_TABLE < IMAGE_BYTES,
               "the dynamic table, with one search-path entry, ends before the strings");
static void make_elf(unsigned char bytes[IMAGE_BYTES], bool loader, const char *mode) {
    memset(bytes, 0, IMAGE_BYTES);
    Elf64_Ehdr header = {0};
    memcpy(header.e_ident, ELFMAG, SELFMAG);
    header.e_ident[EI_CLASS] = ELFCLASS64;
    header.e_ident[EI_DATA] = ELFDATA2LSB;
    header.e_ident[EI_VERSION] = EV_CURRENT;
    header.e_type = loader ? ET_DYN : ET_EXEC;
    header.e_machine = (!loader && !strcmp(mode, "wrong-arch")) ? EM_X86_64 : EM_AARCH64;
    header.e_version = EV_CURRENT;
    header.e_ehsize = sizeof header;
    header.e_phoff = PROGRAM_HEADERS;
    header.e_phentsize = sizeof(Elf64_Phdr);
    header.e_phnum = loader ? LOADER_HEADERS : EXECUTABLE_HEADERS;
    memcpy(bytes, &header, sizeof header);
    Elf64_Phdr load = {.p_type = PT_LOAD,
                       .p_flags = PF_R | PF_X,
                       .p_vaddr = IMAGE_BASE,
                       .p_filesz = IMAGE_BYTES,
                       .p_memsz = IMAGE_BYTES,
                       .p_align = IMAGE_ALIGN};
    if (!loader && !strcmp(mode, "wrong-load-size"))
        load.p_memsz = IMAGE_BYTES - 1;
    if (!loader && !strcmp(mode, "wrong-load-range"))
        load.p_memsz = UINT64_MAX;
    if (loader && !strcmp(mode, "loader-no-load"))
        load.p_type = PT_NOTE;
    memcpy(bytes + PROGRAM_HEADERS, &load, sizeof load);
    if (loader) {
        /* The constants the native backend configures, as a real loader has them. */
        size_t offset = LOADER_STRINGS;
        const char *constants[] = {"/etc/resolv.conf", "LD_PRELOAD", "LD_LIBRARY_PATH",
                                   "/etc/resolv.conf"};
        for (size_t i = 0; i < sizeof constants / sizeof constants[0]; i++) {
            if ((i == 1 && !strcmp(mode, "native-missing-setting")) ||
                (i == 3 && strcmp(mode, "native-duplicate-setting")))
                continue;
            memcpy(bytes + offset, constants[i], strlen(constants[i]) + 1);
            offset += strlen(constants[i]) + 1;
        }
        return;
    }
    const char *interpreter =
        !strcmp(mode, "wrong-interpreter") ? "/lib/ld-linux-aarch64.so.1" : INTERPRETER;
    const char *needed = !strcmp(mode, "wrong-dependency") ? "libunavailable.so" : LIBC;
    Elf64_Phdr interp = {.p_type = PT_INTERP,
                         .p_flags = PF_R,
                         .p_offset = INTERPRETER_STRING,
                         .p_filesz = strlen(interpreter) + 1,
                         .p_memsz = strlen(interpreter) + 1,
                         .p_align = 1};
    Elf64_Phdr dynamic = {.p_type = PT_DYNAMIC,
                          .p_flags = PF_R,
                          .p_offset = DYNAMIC_TABLE,
                          .p_filesz = DYNAMIC_ENTRIES * sizeof(Elf64_Dyn),
                          .p_memsz = DYNAMIC_ENTRIES * sizeof(Elf64_Dyn),
                          .p_align = sizeof(Elf64_Xword)};
    memcpy(bytes + INTERPRETER_HEADER, &interp, sizeof interp);
    memcpy(bytes + DYNAMIC_HEADER, &dynamic, sizeof dynamic);
    memcpy(bytes + INTERPRETER_STRING, interpreter, strlen(interpreter) + 1);
    memcpy(bytes + STRING_TABLE + FIRST_NAME, needed, strlen(needed) + 1);
    /* The string table holds its leading empty string, the name and its NUL. */
    Elf64_Dyn values[DYNAMIC_ENTRIES] = {
        {.d_tag = DT_NEEDED, .d_un.d_val = FIRST_NAME},
        {.d_tag = DT_STRTAB, .d_un.d_ptr = IMAGE_BASE + STRING_TABLE},
        {.d_tag = DT_STRSZ, .d_un.d_val = FIRST_NAME + strlen(needed) + 1},
        {.d_tag = DT_NULL}};
    memcpy(bytes + DYNAMIC_TABLE, values, sizeof values);
    if (!strcmp(mode, "rpath-first") || !strcmp(mode, "runpath-first") ||
        !strcmp(mode, "wrong-searchpath-first")) {
        Elf64_Dyn reordered[DYNAMIC_ENTRIES + 1] = {
            {.d_tag = !strcmp(mode, "runpath-first") ? DT_RUNPATH : DT_RPATH, .d_un.d_val = 0}};
        memcpy(reordered + 1, values, sizeof values);
        if (!strcmp(mode, "wrong-searchpath-first")) {
            const char path[] = "$ORIGIN/../outside";
            size_t index = FIRST_NAME + strlen(needed) + 1;
            memcpy(bytes + STRING_TABLE + index, path, sizeof path);
            reordered[0].d_un.d_val = index;
            reordered[3].d_un.d_val = index + sizeof path;
        }
        memcpy(bytes + DYNAMIC_TABLE, reordered, sizeof reordered);
        dynamic.p_filesz = dynamic.p_memsz = sizeof reordered;
        memcpy(bytes + DYNAMIC_HEADER, &dynamic, sizeof dynamic);
    }
}
/* "program-headers-N" moves the executable's program header table past the
 * 768-byte image and lists N entries: the three real ones, then empty
 * PT_NULL entries. N = 0 keeps the three entries but declares none. A
 * "-last-out-of-bounds" suffix points the last entry past the end of the
 * file, which only a reader that examines every entry notices. These
 * counts are written out here, independently of TM_ELF_MAX_PROGRAM_HEADERS,
 * so that a change to the production limit fails the boundary tests. */
#define WIDE_TABLE_MAX_ENTRIES 257
#define WIDE_TABLE_OFFSET IMAGE_BYTES
#define REAL_PROGRAM_HEADERS EXECUTABLE_HEADERS
static size_t widen_program_headers(unsigned char *bytes, unsigned int count,
                                    bool last_out_of_bounds) {
    if (count > WIDE_TABLE_MAX_ENTRIES)
        tm_die("fixture_failed", "Program header count exceeds the fixture table.");
    unsigned int entries = count > REAL_PROGRAM_HEADERS ? count : REAL_PROGRAM_HEADERS;
    Elf64_Ehdr header;
    memcpy(&header, bytes, sizeof header);
    memset(bytes + WIDE_TABLE_OFFSET, 0, entries * sizeof(Elf64_Phdr));
    memcpy(bytes + WIDE_TABLE_OFFSET, bytes + header.e_phoff,
           REAL_PROGRAM_HEADERS * sizeof(Elf64_Phdr));
    header.e_phoff = WIDE_TABLE_OFFSET;
    header.e_phnum = (Elf64_Half)count;
    memcpy(bytes, &header, sizeof header);
    size_t size = WIDE_TABLE_OFFSET + entries * sizeof(Elf64_Phdr);
    if (last_out_of_bounds) {
        Elf64_Phdr last = {.p_type = PT_NULL, .p_offset = size + 1};
        memcpy(bytes + WIDE_TABLE_OFFSET + (count - 1) * sizeof last, &last, sizeof last);
    }
    return size;
}
/* "dynamic-..." scenarios move the executable's dynamic table past the
 * 768-byte image. "dynamic-references-N" lists one DT_NEEDED and N - 1
 * empty DT_RPATH entries; the others break the table's structure. Counts
 * are written out here, independently of src/acquire.c. */
#define DYNAMIC_TABLE_OFFSET IMAGE_BYTES
/* Room for "references-37": its 37 entries and the three that close the table. */
#define REWRITTEN_DYNAMIC_ENTRIES 40
static size_t rewrite_dynamic(unsigned char *bytes, const char *scenario) {
    Elf64_Dyn table[REWRITTEN_DYNAMIC_ENTRIES];
    size_t n = 0, extra_bytes = 0;
    Elf64_Dyn needed = {.d_tag = DT_NEEDED, .d_un.d_val = FIRST_NAME},
              strtab = {.d_tag = DT_STRTAB, .d_un.d_ptr = IMAGE_BASE + STRING_TABLE},
              strsz = {.d_tag = DT_STRSZ, .d_un.d_val = FIRST_NAME + strlen(LIBC) + 1},
              end = {.d_tag = DT_NULL};
    static const char references_prefix[] = "references-";
    if (!strncmp(scenario, references_prefix, sizeof references_prefix - 1)) {
        unsigned long references = strtoul(scenario + sizeof references_prefix - 1, NULL, 10);
        if (!references || references + 3 > sizeof table / sizeof table[0])
            tm_die("fixture_failed", "Unsupported dynamic reference count.");
        table[n++] = needed;
        for (unsigned long i = 1; i < references; i++)
            table[n++] = (Elf64_Dyn){.d_tag = DT_RPATH, .d_un.d_val = 0};
        table[n++] = strtab;
        table[n++] = strsz;
        table[n++] = end;
    } else if (!strcmp(scenario, "unterminated")) {
        table[n++] = needed;
        table[n++] = strtab;
        table[n++] = strsz;
    } else if (!strcmp(scenario, "misaligned")) {
        table[n++] = needed;
        table[n++] = strtab;
        table[n++] = strsz;
        table[n++] = end;
        extra_bytes = sizeof(Elf64_Dyn) / 2;
    } else if (!strcmp(scenario, "two-string-tables")) {
        table[n++] = needed;
        table[n++] = strtab;
        table[n++] = strtab;
        table[n++] = strsz;
        table[n++] = end;
    } else
        tm_die("fixture_failed", "Unknown dynamic table scenario.");
    size_t size = n * sizeof table[0] + extra_bytes;
    memset(bytes + DYNAMIC_TABLE_OFFSET, 0, size);
    memcpy(bytes + DYNAMIC_TABLE_OFFSET, table, n * sizeof table[0]);
    Elf64_Phdr dynamic;
    memcpy(&dynamic, bytes + DYNAMIC_HEADER, sizeof dynamic);
    dynamic.p_offset = DYNAMIC_TABLE_OFFSET;
    dynamic.p_filesz = dynamic.p_memsz = size;
    memcpy(bytes + DYNAMIC_HEADER, &dynamic, sizeof dynamic);
    return DYNAMIC_TABLE_OFFSET + size;
}
static struct archive *writer(const char *path) {
    struct archive *a = archive_write_new();
    archive_write_add_filter_gzip(a);
    archive_write_set_format_pax_restricted(a);
    if (archive_write_open_filename(a, path) != ARCHIVE_OK)
        tm_die("fixture_failed", "Cannot create archive fixture.");
    return a;
}
static void member(struct archive *a, const char *name, const void *bytes, size_t size,
                   const char *link) {
    struct archive_entry *entry = archive_entry_new();
    archive_entry_set_pathname(entry, name);
    archive_entry_set_filetype(entry, link ? AE_IFLNK : AE_IFREG);
    archive_entry_set_perm(entry, 0700);
    archive_entry_set_mtime(entry, 1, 12345);
    if (link) {
        archive_entry_set_symlink(entry, link);
        archive_entry_set_size(entry, 0);
    } else
        archive_entry_set_size(entry, (la_int64_t)size);
    if (archive_write_header(a, entry) != ARCHIVE_OK ||
        (!link && archive_write_data(a, bytes, size) != (la_ssize_t)size))
        tm_die("fixture_failed", "Cannot write archive fixture member.");
    archive_entry_free(entry);
}
static void folder(struct archive *a, const char *name) {
    struct archive_entry *entry = archive_entry_new();
    archive_entry_set_pathname(entry, name);
    archive_entry_set_filetype(entry, AE_IFDIR);
    archive_entry_set_perm(entry, 0755);
    archive_entry_set_mtime(entry, 1, 12345);
    archive_entry_set_size(entry, 0);
    if (archive_write_header(a, entry) != ARCHIVE_OK)
        tm_die("fixture_failed", "Cannot write archive fixture folder.");
    archive_entry_free(entry);
}
static void finish(struct archive *a) {
    if (archive_write_close(a) != ARCHIVE_OK || archive_write_free(a) != ARCHIVE_OK)
        tm_die("fixture_failed", "Cannot finish archive fixture.");
}
/* The root filesystem archive of a numbered Alpine release, as Alpine lays it
 * out: one gzip stream, every name under "./", and the loader among the files
 * of a whole small system. "release-merged-usr" is a layout Alpine does not
 * ship in these archives today: /lib as a link into /usr. */
static void release_archive(const char *path, const unsigned char *loader, size_t size,
                            const char *mode) {
    struct archive *a = writer(path);
    folder(a, "./");
    folder(a, "./bin/");
    member(a, "./bin/busybox", "fixture busybox\n", 16, NULL);
    member(a, "./bin/sh", NULL, 0, "/bin/busybox");
    folder(a, "./etc/");
    member(a, "./etc/alpine-release", "3.24.2\n", 7, NULL);
    if (!strcmp(mode, "release-merged-usr")) {
        member(a, "./lib", NULL, 0, "usr/lib");
        folder(a, "./usr/");
        folder(a, "./usr/lib/");
        member(a, "./usr/lib/libc.musl-aarch64.so.1", NULL, 0, "ld-musl-aarch64.so.1");
        member(a, "./usr/lib/ld-musl-aarch64.so.1", loader, size, NULL);
    } else {
        folder(a, "./lib/");
        member(a, "./lib/libc.musl-aarch64.so.1", NULL, 0, "ld-musl-aarch64.so.1");
        if (strcmp(mode, "release-missing-loader"))
            member(a, "./lib/ld-musl-aarch64.so.1", loader, size, NULL);
        folder(a, "./lib/apk/");
        folder(a, "./lib/apk/db/");
        member(a, "./lib/apk/db/installed", "P:musl\nV:1.2.6-r2\n\n", 19, NULL);
        folder(a, "./usr/");
        folder(a, "./usr/lib/");
    }
    folder(a, "./tmp/");
    finish(a);
}
static void append_file(FILE *out, const char *path) {
    FILE *in = fopen(path, "rb");
    unsigned char bytes[65536];
    size_t size;
    if (!in)
        tm_die("fixture_failed", "Cannot read archive fragment.");
    while ((size = fread(bytes, 1, sizeof bytes, in)) != 0)
        if (fwrite(bytes, 1, size, out) != size)
            tm_die("fixture_failed", "Cannot join archive fragments.");
    if (ferror(in) || fclose(in))
        tm_die("fixture_failed", "Cannot finish archive fragment.");
}
/* Decodes to 769 MiB, 1 MiB past the decoded-archive limit, written out here
 * independently of src/acquire.c. Written in 64 KiB blocks, so it is a
 * whole number of them. */
#define PADDING_BYTES (769ULL * 1024 * 1024)
static void padding_archive(const char *path) {
    struct archive *a = archive_write_new();
    archive_write_add_filter_gzip(a);
    archive_write_set_format_raw(a);
    if (archive_write_open_filename(a, path) != ARCHIVE_OK)
        tm_die("fixture_failed", "Cannot create padding fixture.");
    struct archive_entry *entry = archive_entry_new();
    archive_entry_set_pathname(entry, "padding");
    archive_entry_set_filetype(entry, AE_IFREG);
    archive_entry_set_size(entry, (la_int64_t)PADDING_BYTES);
    if (archive_write_header(a, entry) != ARCHIVE_OK)
        tm_die("fixture_failed", "Cannot create padding header.");
    unsigned char zeros[65536] = {0};
    for (size_t i = 0; i < PADDING_BYTES / sizeof zeros; i++)
        if (archive_write_data(a, zeros, sizeof zeros) != sizeof zeros)
            tm_die("fixture_failed", "Cannot write padding fixture.");
    archive_entry_free(entry);
    finish(a);
}
int main(int argc, char **argv) {
    if (argc != 3)
        tm_die("invalid_arguments", "Fixture needs an existing directory and scenario.");
    const char *directory = argv[1], *mode = argv[2];
    tm_directory(directory, false);
    static unsigned char binary[WIDE_TABLE_OFFSET + WIDE_TABLE_MAX_ENTRIES * sizeof(Elf64_Phdr)];
    unsigned char loader[IMAGE_BYTES];
    make_elf(binary, false, mode);
    make_elf(loader, true, mode);
    size_t binary_size = IMAGE_BYTES;
    static const char headers_prefix[] = "program-headers-", dynamic_prefix[] = "dynamic-";
    if (!strncmp(mode, headers_prefix, sizeof headers_prefix - 1)) {
        char *suffix;
        unsigned int count = (unsigned int)strtoul(mode + sizeof headers_prefix - 1, &suffix, 10);
        bool last_out_of_bounds = !strcmp(suffix, "-last-out-of-bounds");
        if (last_out_of_bounds ? !count : *suffix)
            tm_die("fixture_failed", "Unknown program header scenario.");
        binary_size = widen_program_headers(binary, count, last_out_of_bounds);
    }
    if (!strncmp(mode, dynamic_prefix, sizeof dynamic_prefix - 1))
        binary_size = rewrite_dynamic(binary, mode + sizeof dynamic_prefix - 1);
    char *binary_path = tm_path(directory, "original-claude"),
         *loader_path = tm_path(directory, "original-loader");
    tm_atomic_write(binary_path, binary, binary_size, 0700);
    tm_atomic_write(loader_path, loader, sizeof loader, 0700);
    /* Scenarios named "release-..." take the loader from the archive of an
     * Alpine release, the others from Alpine's musl package. */
    bool release = !strncmp(mode, "release-", 8);
    char *npm_path = tm_path(directory, "npm.tgz"),
         *apk_path = tm_path(directory, release ? "alpine-minirootfs.tar.gz" : "musl.apk");
    /* "signed" matches the version of the real signed manifest in tests/fixtures. */
    const char *version = !strcmp(mode, "unverified") ? "2.1.271"
                          : !strcmp(mode, "signed")   ? "2.1.295"
                                                      : "2.1.270";
    json_object *package = json_object_new_object();
    value(package, "name", PACKAGE);
    value(package, "version", !strcmp(mode, "manifest-mismatch") ? "9.9.9" : version);
    platform_field(package, "os", "linux");
    platform_field(package, "cpu", "arm64");
    platform_field(package, "libc", "musl");
    const char *package_text = json_object_to_json_string_ext(package, JSON_C_TO_STRING_PLAIN);
    struct archive *a = writer(npm_path);
    if (!strcmp(mode, "traversal"))
        member(a, "../../escape", "unsafe", 6, NULL);
    if (!strcmp(mode, "symlink"))
        member(a, "package/claude", NULL, 0, "/system/bin/sh");
    if (!strcmp(mode, "parent-link"))
        member(a, "package", NULL, 0, "/tmp");
    /* "entries-N" fills the package to N archive entries in all. */
    static const char entries_prefix[] = "entries-";
    if (!strncmp(mode, entries_prefix, sizeof entries_prefix - 1))
        for (unsigned long i = 3, total = strtoul(mode + sizeof entries_prefix - 1, NULL, 10);
             i < total; i++) {
            /* The member name and any decimal unsigned long, with room to spare. */
            char filler[sizeof "package/filler-" + 3 * sizeof(unsigned long)];
            snprintf(filler, sizeof filler, "package/filler-%lu", i);
            member(a, filler, "", 0, NULL);
        }
    if (strcmp(mode, "missing-binary"))
        member(a, "package/claude", binary, binary_size, NULL);
    if (!strcmp(mode, "duplicate"))
        member(a, "./package/claude", binary, binary_size, NULL);
    if (!strcmp(mode, "duplicate-manifest"))
        member(a, "package/package.json", package_text, strlen(package_text), NULL);
    if (!strcmp(mode, "manifest-nul")) {
        size_t length = strlen(package_text);
        char *nul_text = tm_alloc(length + 5);
        memcpy(nul_text, package_text, length);
        memcpy(nul_text + length + 1, "bad", 3);
        member(a, "package/package.json", nul_text, length + 4, NULL);
        free(nul_text);
    } else if (strcmp(mode, "missing-manifest"))
        member(a, "package/package.json", package_text, strlen(package_text), NULL);
    if (strcmp(mode, "no-license"))
        member(a, "package/LICENSE.md", "Fixture vendor license\n", 23, NULL);
    finish(a);
    char *signature = tm_path(directory, "signature.gz"),
         *metadata = tm_path(directory, "metadata.gz"), *payload = tm_path(directory, "payload.gz");
    a = writer(signature);
    member(a, ".SIGN.RSA.fixture", "signature", 9, NULL);
    finish(a);
    a = writer(metadata);
    member(a, ".PKGINFO", "pkgname = musl\n", 15, NULL);
    finish(a);
    a = writer(payload);
    if (strcmp(mode, "missing-loader"))
        member(a, "lib/ld-musl-aarch64.so.1", loader, sizeof loader, NULL);
    member(a, "lib/libc.musl-aarch64.so.1", NULL, 0, "ld-musl-aarch64.so.1");
    finish(a);
    if (release)
        release_archive(apk_path, loader, sizeof loader, mode);
    else {
        FILE *joined = fopen(apk_path, "wb");
        if (!joined)
            tm_die("fixture_failed", "Cannot create APK fixture.");
        append_file(joined, signature);
        append_file(joined, metadata);
        append_file(joined, payload);
        if (!strcmp(mode, "expansion-bomb")) {
            char *padding = tm_path(directory, "padding.gz");
            padding_archive(padding);
            append_file(joined, padding);
            free(padding);
        }
        if (fclose(joined))
            tm_die("fixture_failed", "Cannot finish APK fixture.");
    }
    if (!strcmp(mode, "truncated")) {
        struct stat st;
        if (stat(npm_path, &st) || truncate(npm_path, st.st_size - 9))
            tm_die("fixture_failed", "Cannot truncate source fixture.");
    }
    char binary_hash[TM_SHA256_TEXT_BYTES], loader_hash[TM_SHA256_TEXT_BYTES],
        apk_hash[TM_SHA256_TEXT_BYTES], configured_hash[TM_SHA256_TEXT_BYTES];
    tm_sha256(binary_path, binary_hash);
    tm_sha256(loader_path, loader_hash);
    tm_sha256(apk_path, apk_hash);
    /* The loader as the native backend configures it: three constants replaced
     * by others of the same length, written out here independently of native.c. */
    unsigned char configured[768];
    memcpy(configured, loader, sizeof configured);
    const char *settings[][2] = {{"/etc/resolv.conf", "/proc/self/fd/99"},
                                 {"LD_PRELOAD", "TM_PRELOAD"},
                                 {"LD_LIBRARY_PATH", "TM_LIBRARY_PATH"}};
    for (size_t i = 0; i < 3; i++) {
        unsigned char *match =
            memmem(configured, sizeof configured, settings[i][0], strlen(settings[i][0]) + 1);
        if (match)
            memcpy(match, settings[i][1], strlen(settings[i][1]) + 1);
    }
    char *configured_path = tm_path(directory, "configured-loader");
    tm_atomic_write(configured_path, configured, sizeof configured, 0700);
    tm_sha256(configured_path, configured_hash);
    free(configured_path);
    /* EVP_EncodeBlock writes the Base64 text and a NUL. */
    unsigned char digest[EVP_MAX_MD_SIZE], encoded[TM_SHA512_BASE64_CHARS + 1];
    unsigned int length;
    tm_digest(npm_path, "sha512", digest, &length);
    EVP_EncodeBlock(encoded, digest, (int)length);
    char integrity[sizeof "sha512-" + TM_SHA512_BASE64_CHARS];
    snprintf(integrity, sizeof integrity, "sha512-%s", encoded);
    json_object *manifest = json_object_new_object(), *claude = json_object_new_object(),
                *musl = json_object_new_object();
    json_object_object_add(manifest, "schema", json_object_new_int(1));
    value(claude, "version", "2.1.270");
    value(claude, "package", PACKAGE);
    value(claude, "tarball",
          !strcmp(mode, "nonofficial") ? "https://evil.invalid/payload.tgz"
                                       : "https://registry.npmjs.org/" PACKAGE
                                         "/-/claude-code-linux-arm64-musl-2.1.270.tgz");
    value(claude, "integrity", integrity);
    value(claude, "binary_sha256",
          !strcmp(mode, "wrong-binary-hash")
              ? "0000000000000000000000000000000000000000000000000000000000000000"
              : binary_hash);
    value(musl, "version", "1.2.6-r2");
    value(musl, "url",
          release ? TM_ALPINE "v3.24/releases/aarch64/alpine-minirootfs-3.24.2-aarch64.tar.gz"
                  : TM_ALPINE "v3.24/main/aarch64/musl-1.2.6-r2.apk");
    value(musl, "sha256", apk_hash);
    value(musl, "loader_sha256",
          !strcmp(mode, "wrong-loader-hash")
              ? "0000000000000000000000000000000000000000000000000000000000000000"
              : loader_hash);
    if (strcmp(mode, "native-unpinned"))
        value(musl, "native_loader_sha256",
              !strcmp(mode, "native-wrong-loader-hash")
                  ? "0000000000000000000000000000000000000000000000000000000000000000"
                  : configured_hash);
    json_object_object_add(manifest, "claude", claude);
    json_object_object_add(manifest, "musl", musl);
    char *manifest_path = tm_path(directory, "compatibility.json");
    tm_json_write(manifest_path, manifest);
    json_object *dist = json_object_new_object();
    char url[256];
    snprintf(url, sizeof url,
             "https://registry.npmjs.org/" PACKAGE "/-/claude-code-linux-arm64-musl-%s.tgz",
             version);
    value(dist, "tarball",
          !strcmp(mode, "metadata-other") ? "https://registry.npmjs.org/other/-/other-1.0.0.tgz"
                                          : url);
    value(dist, "integrity", integrity);
    json_object_object_add(package, "dist", dist);
    char *metadata_path = tm_path(directory, "registry.json");
    tm_json_write(metadata_path, package);
    json_object_put(package);
    json_object_put(manifest);
    free(binary_path);
    free(loader_path);
    free(npm_path);
    free(apk_path);
    free(signature);
    free(metadata);
    free(payload);
    free(manifest_path);
    free(metadata_path);
    return 0;
}
