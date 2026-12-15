/* SPDX-License-Identifier: MPL-2.0 */
#ifndef TM_H
#define TM_H
#define _GNU_SOURCE 1
#include <json-c/json.h>
#include <openssl/sha.h>
#include <stdbool.h>
#include <stddef.h>
#include <sys/types.h>

#ifndef TM_VERSION
#define TM_VERSION "0.1.0"
#endif
#define TM_METADATA_MAX (1024U * 1024U)
/* Inherited descriptors. A caller may name any descriptor above the standard
 * streams (TM_LOCK_FD, TM_TOOL_FD); one kept across exec is moved to
 * TM_KEPT_FD_FLOOR or above, clear of the 3 to 9 that shells give to
 * redirections. */
#define TM_INHERITED_FD_MIN 3
#define TM_KEPT_FD_FLOOR 10
/* Owned trees are removed without following links, at most this deep. Every
 * tree Termux Muscle publishes is shallower. */
#define TM_REMOVE_MAX_DEPTH 32U
/* The deepest nesting any metadata parser accepts, in json-c's levels: each
 * object or array is one, and so is a member's scalar value. */
#define TM_JSON_MAX_DEPTH 32
/* A macro's value as a string literal, for limits quoted in messages. */
#define TM_STRINGIFY_VALUE(x) #x
#define TM_STRINGIFY(x) TM_STRINGIFY_VALUE(x)
/* Digests travel as text, two lowercase hex digits per byte. Storage adds the
 * terminating NUL. Use the character count to validate text and the byte
 * count to size a buffer. */
#define TM_HEX_CHARS(bytes) (2 * (bytes))
#define TM_HEX_TEXT_BYTES(bytes) (TM_HEX_CHARS(bytes) + 1)
#define TM_SHA256_HEX_CHARS TM_HEX_CHARS(SHA256_DIGEST_LENGTH)
#define TM_SHA256_TEXT_BYTES TM_HEX_TEXT_BYTES(SHA256_DIGEST_LENGTH)
#define TM_SHA512_HEX_CHARS TM_HEX_CHARS(SHA512_DIGEST_LENGTH)
#define TM_SHA512_TEXT_BYTES TM_HEX_TEXT_BYTES(SHA512_DIGEST_LENGTH)
/* npm records a package's SHA-512 as a Subresource Integrity value: the
 * prefix, then the 64-byte digest in padded base64 (RFC 4648), which takes
 * 4 characters for every 3 bytes begun. Of those 88 characters the last two
 * are "=" padding. EVP_DecodeBlock counts the padding, so the text decodes
 * to 66 bytes: the digest and two zero bytes. */
#define TM_SRI_SHA512_PREFIX "sha512-"
#define TM_SRI_PREFIX_CHARS (sizeof TM_SRI_SHA512_PREFIX - 1)
#define TM_SHA512_BASE64_CHARS (4 * ((SHA512_DIGEST_LENGTH + 2) / 3))
#define TM_SHA512_BASE64_PADDING 2
#define TM_SHA512_BASE64_DECODED_BYTES (3 * TM_SHA512_BASE64_CHARS / 4)
#define TM_SRI_SHA512_CHARS (TM_SRI_PREFIX_CHARS + TM_SHA512_BASE64_CHARS)
/* A Claude Code version is MAJOR.MINOR.PATCH: three decimal groups without
 * leading zeros, joined by two dots, at most TM_VERSION_MAX_CHARS long. */
#define TM_VERSION_GROUPS 3
#define TM_VERSION_MAX_CHARS 48
#define TM_VERSION_TEXT_BYTES (TM_VERSION_MAX_CHARS + 1)
/* A release or tool ID is VERSION-SUFFIX, the suffix being
 * TM_ID_RANDOM_BYTES random bytes in hex (tm_random_hex). */
#define TM_ID_RANDOM_BYTES 6
#define TM_ID_SUFFIX_CHARS TM_HEX_CHARS(TM_ID_RANDOM_BYTES)
#define TM_ID_MAX_CHARS (TM_VERSION_MAX_CHARS + 1 + TM_ID_SUFFIX_CHARS)
#define TM_ID_TEXT_BYTES (TM_ID_MAX_CHARS + 1)
/* Random bytes in the names of staged, backup, conflict and deleted files,
 * which their validators expect as TM_NAME_RANDOM_CHARS hex digits. */
#define TM_NAME_RANDOM_BYTES 12
#define TM_NAME_RANDOM_CHARS TM_HEX_CHARS(TM_NAME_RANDOM_BYTES)
/* tm_now writes YYYY-MM-DDTHH:MM:SSZ in UTC: 20 characters and a NUL, in
 * storage with room to spare. Unrelated to any digest length. */
#define TM_UTC_TEXT_BYTES 32
/* The date part of that text, YYYY-MM-DD, and of other UTC timestamps. */
#define TM_UTC_DATE_CHARS 10
/* The most ELF program headers acquisition (acquire.c) and the native backend
 * (native.c) read from one executable; acquisition's program header table has
 * this many entries. A real executable has about ten. */
#define TM_ELF_MAX_PROGRAM_HEADERS 256U
/* Exit statuses of a forked child that redirects its standard streams and
 * then executes an external tool (gpgv in acquire.c, patchelf in native.c),
 * after the shell's convention. The child reports TM_CHILD_SETUP_FAILED when
 * opening /dev/null or a dup2 fails, before anything runs, and
 * TM_CHILD_EXEC_FAILED when execvp fails, which the parent reports as a
 * missing prerequisite. A tool that itself exits 127 is indistinguishable
 * from one that could not be executed. */
#define TM_CHILD_SETUP_FAILED 126
#define TM_CHILD_EXEC_FAILED 127
#define TM_OWNER "termux-muscle"
/* How a release runs: under PRoot with every downloaded byte unchanged, or as
 * an ordinary process prepared once at installation (see native.c). */
#define TM_BACKEND_PROOT "unmodified-musl-proot"
#define TM_BACKEND_NATIVE "musl-native"
/* Alpine Linux's download host, the only origin a musl loader pin may name. */
#define TM_ALPINE "https://dl-cdn.alpinelinux.org/alpine/"
/* Where a musl loader pin points. Alpine publishes the root filesystem archive
 * of a numbered release once and keeps it. The package file in a branch's
 * rolling repository is replaced, and the old file removed, whenever Alpine
 * rebuilds musl: a pin on it stops downloading from that day on. */
enum tm_musl_source {
    TM_MUSL_SOURCE_INVALID,
    TM_MUSL_SOURCE_PACKAGE, /* vX.Y/main/aarch64/musl-VERSION.apk */
    TM_MUSL_SOURCE_RELEASE  /* vX.Y/releases/aarch64/alpine-minirootfs-X.Y.Z-aarch64.tar.gz */
};

/* Fatal errors are intentional at command boundaries: no untrusted payload is
 * executed after a failed validation. The kernel closes locks on exit. */
_Noreturn void tm_die(const char *code, const char *message);
void *tm_alloc(size_t size);
char *tm_strdup(const char *s);
char *tm_path(const char *base, const char *suffix);
char *tm_canonical(const char *path, bool allow_missing_leaf);
void tm_regular(const char *path);
void tm_directory(const char *path, bool create);
void tm_write_all(int fd, const void *data, size_t size);
void tm_sync_dir(const char *path);
void tm_atomic_write(const char *path, const void *data, size_t size, mode_t mode);
char *tm_read_file(const char *path, size_t maximum, size_t *size);
void tm_random_hex(char *out, size_t bytes);
void tm_sha256(const char *path, char out[TM_SHA256_TEXT_BYTES]);
void tm_digest(const char *path, const char *algorithm, unsigned char *out, unsigned int *length);
void tm_now(char out[TM_UTC_TEXT_BYTES]);
bool tm_version_valid(const char *s);
bool tm_release_valid(const char *s);
bool tm_hex_valid(const char *s, size_t length);
bool tm_backend_native(const char *backend);
const char *tm_verified_by(const char *policy);
/* The one-line health summary that opens both version listings: an optional
 * status such as "Up to date", then the active version and what verified it.
 * A NULL version says that no release is active. */
void tm_print_active_summary(const char *status, const char *version, const char *policy);
enum tm_musl_source tm_musl_source(const char *url, const char *version);
json_object *tm_json_read(const char *path);
json_object *tm_json_parse(const char *text, size_t size);
/* An ASCII control character: C0 (below the space) or DEL. Bytes from 0x80
 * belong to UTF-8 text and are not controls here; callers that also refuse
 * the space say so. */
static inline bool tm_ascii_control(unsigned char c) {
    return c < 0x20 || c == 0x7f;
}
void tm_json_write(const char *path, json_object *obj);
json_object *tm_json_field(json_object *obj, const char *key, enum json_type type);
const char *tm_json_string(json_object *obj, const char *key);
const char *tm_json_optional_string(json_object *obj, const char *key);
void tm_json_print(json_object *obj);

/* Store paths returned here are allocated. Returned JSON objects are owned by
 * the caller. Validation rejects symlink roots/metadata and foreign objects. */
char *tm_store_root(const char *path);
json_object *tm_store_identity(const char *root);
json_object *tm_store_state(const char *root);
void tm_store_require_lock(const char *root);
char *tm_store_release(const char *root, const char *id);
void tm_store_verify(const char *release);
void tm_store_installed(json_object *receipt, const char **binary, const char **loader);
json_object *tm_native_install(const char *release, const char *expected_loader);
int tm_store_lease(const char *root, const char *id, bool exclusive, bool nonblock);

/* Dispatch argv[0] is the subcommand, e.g. "state", "run", "acquire-plan". */
int tm_state_main(int argc, char **argv);
int tm_links_main(int argc, char **argv);
int tm_runtime_main(int argc, char **argv);
int tm_acquire_main(int argc, char **argv);
int tm_report_main(int argc, char **argv);
int tm_migration_main(int argc, char **argv);
int tm_release_main(int argc, char **argv);
int tm_tooling_main(int argc, char **argv);
int tm_native_main(int argc, char **argv);
#endif
