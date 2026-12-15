/* SPDX-License-Identifier: MPL-2.0 */
#include "tm.h"
#include "release_key.h"
#include <archive.h>
#include <archive_entry.h>
#include <ctype.h>
#include <dirent.h>
#include <elf.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <limits.h>
#include <openssl/crypto.h>
#include <openssl/evp.h>
#include <regex.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#define PACKAGE "@anthropic-ai/claude-code-linux-arm64-musl"
#define REGISTRY "https://registry.npmjs.org/"
#define RELEASES "https://downloads.claude.ai/claude-code-releases/"
#define PLATFORM "linux-arm64-musl"
/* Registry metadata for one version or channel, and Anthropic's signed
 * manifest and signature for one version. */
#define METADATA_URL_PREFIX REGISTRY "@anthropic-ai%2fclaude-code-linux-arm64-musl/"
#define MANIFEST_URL_SUFFIX "/manifest.json"
#define SIGNATURE_URL_SUFFIX "/manifest.json.sig"
#define MAX_SIGNATURE_STATUS 16384U
#define INTERPRETER "/lib/ld-musl-aarch64.so.1"
#define LIBC "libc.musl-aarch64.so.1"
#define MAX_ARCHIVE (384ULL * 1024 * 1024)
#define MAX_BINARY (512ULL * 1024 * 1024)
#define MAX_DECODED (768ULL * 1024 * 1024)
#define MAX_LOADER (8ULL * 1024 * 1024)
/* The most entries a source archive may list, used or not. */
#define MAX_ARCHIVE_ENTRIES 10000U
/* matches() refuses longer text before compiling a pattern. */
#define MAX_MATCHED_TEXT 2048
/* The most bytes a detached signature file may have. */
#define MAX_SIGNATURE_BYTES (64U * 1024U)

static void add_string(json_object *obj, const char *key, const char *value) {
    json_object_object_add(obj, key, json_object_new_string(value));
}
static bool matches(const char *value, const char *pattern) {
    if (!value || strlen(value) > MAX_MATCHED_TEXT)
        return false;
    regex_t re;
    if (regcomp(&re, pattern, REG_EXTENDED | REG_NOSUB))
        tm_die("invalid_pattern", "Cannot validate artifact metadata.");
    bool ok = regexec(&re, value, 0, NULL, 0) == 0;
    regfree(&re);
    return ok;
}
static void exact_array(json_object *obj, const char *key, const char *value) {
    json_object *array = tm_json_field(obj, key, json_type_array);
    json_object *item = json_object_array_get_idx(array, 0);
    if (json_object_array_length(array) != 1 || !json_object_is_type(item, json_type_string) ||
        strcmp(json_object_get_string(item), value) ||
        json_object_get_string_len(item) != (int)strlen(value))
        tm_die("invalid_metadata",
               "The package does not identify the supported Linux ARM64 musl platform.");
}
/* The official package URL; a version of TM_VERSION_MAX_CHARS fits. */
#define TARBALL_URL_FORMAT REGISTRY PACKAGE "/-/claude-code-linux-arm64-musl-%s.tgz"
#define TARBALL_URL_BYTES (sizeof TARBALL_URL_FORMAT - sizeof "%s" + TM_VERSION_TEXT_BYTES)
static char *tarball_url(const char *version) {
    if (!tm_version_valid(version))
        tm_die("invalid_version", "Choose an exact X.Y.Z Claude Code version.");
    char *value = tm_alloc(TARBALL_URL_BYTES);
    snprintf(value, TARBALL_URL_BYTES, TARBALL_URL_FORMAT, version);
    return value;
}
/* An npm SHA-512 integrity value as the hex digest that names its cache file. */
static void sri_hex(const char *integrity, char out[TM_SHA512_TEXT_BYTES]) {
    const size_t padding_at = TM_SRI_SHA512_CHARS - TM_SHA512_BASE64_PADDING;
    if (!integrity || strlen(integrity) != TM_SRI_SHA512_CHARS ||
        strncmp(integrity, TM_SRI_SHA512_PREFIX, TM_SRI_PREFIX_CHARS) ||
        strcmp(integrity + padding_at, "=="))
        tm_die("invalid_integrity", "The npm source needs its canonical SHA-512 integrity value.");
    const char *encoded = integrity + TM_SRI_PREFIX_CHARS;
    for (size_t i = TM_SRI_PREFIX_CHARS; i < padding_at; i++) {
        unsigned char c = (unsigned char)integrity[i];
        if (!(isalnum(c) || c == '+' || c == '/'))
            tm_die("invalid_integrity", "The npm SHA-512 integrity encoding is invalid.");
    }
    unsigned char bytes[TM_SHA512_BASE64_DECODED_BYTES];
    if (EVP_DecodeBlock(bytes, (const unsigned char *)encoded, TM_SHA512_BASE64_CHARS) !=
        TM_SHA512_BASE64_DECODED_BYTES)
        tm_die("invalid_integrity", "Cannot decode the npm SHA-512 integrity value.");
    unsigned char canonical[TM_SHA512_BASE64_CHARS + 1];
    EVP_EncodeBlock(canonical, bytes, SHA512_DIGEST_LENGTH);
    if (strcmp((const char *)canonical, encoded))
        tm_die("invalid_integrity", "The npm SHA-512 integrity encoding is not canonical.");
    for (size_t i = 0; i < SHA512_DIGEST_LENGTH; i++)
        snprintf(out + i * 2, 3, "%02x", bytes[i]);
}
static json_object *claude_source(json_object *source, bool require_binary) {
    const char *version = tm_json_string(source, "version");
    const char *package = tm_json_string(source, "package");
    const char *url = tm_json_string(source, "tarball");
    const char *integrity = tm_json_string(source, "integrity");
    const char *hash = tm_json_optional_string(source, "binary_sha256");
    const char *signed_manifest = tm_json_optional_string(source, "signed_manifest_sha256");
    char *expected = tarball_url(version), decoded[TM_SHA512_TEXT_BYTES];
    if (strcmp(package, PACKAGE) || strcmp(url, expected))
        tm_die("invalid_source",
               "The source must be the exact official ARM64 musl npm package URL.");
    free(expected);
    sri_hex(integrity, decoded);
    if ((hash && !tm_hex_valid(hash, TM_SHA256_HEX_CHARS)) || (require_binary && !hash))
        tm_die("invalid_integrity", "The project pin needs a valid original-binary SHA-256.");
    if (signed_manifest && (!hash || !tm_hex_valid(signed_manifest, TM_SHA256_HEX_CHARS)))
        tm_die("invalid_integrity", "A signed release needs its manifest and executable digests.");
    json_object *out = json_object_new_object();
    add_string(out, "version", version);
    add_string(out, "package", package);
    add_string(out, "tarball", url);
    add_string(out, "integrity", integrity);
    if (hash)
        add_string(out, "binary_sha256", hash);
    if (signed_manifest) {
        add_string(out, "signed_manifest_sha256", signed_manifest);
        add_string(out, "signing_key", TM_RELEASE_KEY_FINGERPRINT);
    }
    return out;
}
/* A loader pin names one of Alpine's two official addresses for musl (see
 * tm_musl_source). Releases pin the archive of a numbered Alpine release, which
 * stays available. The package address is still read here: receipts written by
 * Termux Muscle 0.23.0 and earlier name it, and repair and rollback start from
 * those receipts. Either way the archive and the loader inside it must match
 * their recorded SHA-256. */
static json_object *musl_source(json_object *source) {
    const char *version = tm_json_string(source, "version");
    const char *url = tm_json_string(source, "url");
    const char *hash = tm_json_string(source, "sha256");
    const char *loader_hash = tm_json_string(source, "loader_sha256");
    const char *native_hash = tm_json_optional_string(source, "native_loader_sha256");
    if (native_hash && !tm_hex_valid(native_hash, TM_SHA256_HEX_CHARS))
        tm_die("invalid_source", "The configured loader digest is not a SHA-256.");
    if (!matches(version, "^[0-9]+\\.[0-9]+\\.[0-9]+-r[0-9]+$") ||
        strncmp(url, TM_ALPINE "v", strlen(TM_ALPINE) + 1))
        tm_die("invalid_source", "The loader needs an exact official Alpine musl source pin.");
    if (tm_musl_source(url, version) == TM_MUSL_SOURCE_INVALID ||
        !tm_hex_valid(hash, TM_SHA256_HEX_CHARS) || !tm_hex_valid(loader_hash, TM_SHA256_HEX_CHARS))
        tm_die("invalid_source",
               "The Alpine URL or its archive/loader hashes do not match a supported pin.");
    json_object *out = json_object_new_object();
    add_string(out, "version", version);
    add_string(out, "url", url);
    add_string(out, "sha256", hash);
    add_string(out, "loader_sha256", loader_hash);
    if (native_hash)
        add_string(out, "native_loader_sha256", native_hash);
    return out;
}
static bool source_unverified(json_object *manifest) {
    const char *status = tm_json_optional_string(manifest, "compatibility_status");
    if (status && strcmp(status, "pinned") && strcmp(status, "signed") &&
        strcmp(status, "unverified"))
        tm_die("invalid_metadata", "Unknown compatibility status in the source receipt.");
    json_object *verified;
    bool flagged = false;
    if (json_object_object_get_ex(manifest, "verified", &verified)) {
        if (!json_object_is_type(verified, json_type_boolean))
            tm_die("invalid_metadata", "The source verification label has an invalid type.");
        flagged = !json_object_get_boolean(verified);
    }
    return flagged || (status && !strcmp(status, "unverified"));
}
/* A cached source archive is named ALGORITHM-HEXDIGEST.archive; SHA-512's
 * name is the longest. */
#define CACHE_SUFFIX ".archive"
#define CACHE_KEY_BYTES (TM_SRI_PREFIX_CHARS + TM_SHA512_HEX_CHARS + sizeof CACHE_SUFFIX)
static json_object *download_entry(const char *kind, const char *url, const char *algorithm,
                                   const char *digest, uint64_t maximum) {
    json_object *entry = json_object_new_object();
    char key[CACHE_KEY_BYTES];
    snprintf(key, sizeof key, "%s-%s" CACHE_SUFFIX, algorithm, digest);
    add_string(entry, "kind", kind);
    add_string(entry, "url", url);
    add_string(entry, "algorithm", algorithm);
    add_string(entry, "digest", digest);
    add_string(entry, "cache_key", key);
    json_object_object_add(entry, "max_bytes", json_object_new_int64((int64_t)maximum));
    return entry;
}
static void add_downloads(json_object *plan) {
    json_object *claude = tm_json_field(plan, "claude", json_type_object);
    json_object *musl = tm_json_field(plan, "musl", json_type_object);
    char hex[TM_SHA512_TEXT_BYTES];
    sri_hex(tm_json_string(claude, "integrity"), hex);
    json_object *entries = json_object_new_array();
    json_object_array_add(entries, download_entry("claude", tm_json_string(claude, "tarball"),
                                                  "sha512", hex, MAX_ARCHIVE));
    json_object_array_add(entries, download_entry("musl", tm_json_string(musl, "url"), "sha256",
                                                  tm_json_string(musl, "sha256"), MAX_LOADER));
    json_object_object_add(plan, "downloads", entries);
}
static json_object *ready_plan(json_object *manifest) {
    if (json_object_get_int(tm_json_field(manifest, "schema", json_type_int)) != 1)
        tm_die("invalid_metadata", "Unsupported compatibility metadata schema.");
    const char *status = tm_json_optional_string(manifest, "status");
    if (status && strcmp(status, "ready"))
        tm_die("invalid_metadata",
               "Resolve source metadata before verifying or extracting artifacts.");
    bool unverified = source_unverified(manifest);
    const char *label = tm_json_optional_string(manifest, "compatibility_status");
    bool by_signature = label && !strcmp(label, "signed");
    json_object *out = json_object_new_object();
    const char *backend = tm_json_optional_string(manifest, "backend");
    if (!backend)
        backend = TM_BACKEND_PROOT; /* Manifests written before the field existed. */
    json_object_object_add(out, "schema", json_object_new_int(1));
    add_string(out, "status", "ready");
    add_string(out, "backend", backend);
    json_object *claude =
        claude_source(tm_json_field(manifest, "claude", json_type_object), !unverified);
    json_object_object_add(out, "claude", claude);
    json_object *musl = musl_source(tm_json_field(manifest, "musl", json_type_object));
    json_object_object_add(out, "musl", musl);
    if (tm_backend_native(backend) && !tm_json_optional_string(musl, "native_loader_sha256"))
        tm_die("native_unsupported",
               "This loader pin records no native configuration; use --backend proot.");
    if (by_signature != (tm_json_optional_string(claude, "signed_manifest_sha256") != NULL))
        tm_die("invalid_metadata",
               "A release is signed exactly when it records Anthropic's signed manifest.");
    add_string(out, "version", tm_json_string(claude, "version"));
    add_string(out, "compatibility_status",
               unverified     ? "unverified"
               : by_signature ? "signed"
                              : "pinned");
    json_object_object_add(out, "verified", json_object_new_boolean(!unverified));
    add_downloads(out);
    return out;
}
/* The release key also signs inline documents such as package indexes. A
 * detached signature starts with a signature packet (OpenPGP tag 2), bare or
 * inside "PGP SIGNATURE" armor; a signed document offered in its place does
 * not, and is refused here whatever the installed gpgv would make of it. */
static bool detached_signature(const char *path) {
    static const char armor[] = "-----BEGIN PGP SIGNATURE-----";
    size_t size;
    char *text = tm_read_file(path, MAX_SIGNATURE_BYTES, &size);
    /* Base64 encodes each 3 bytes as 4 characters: one quantum is enough to
     * read the first packet's tag. */
    enum { BASE64_QUANTUM_CHARS = 4, BASE64_QUANTUM_BYTES = 3 };
    unsigned char first = size ? (unsigned char)text[0] : 0, decoded[BASE64_QUANTUM_CHARS];
    if (size >= sizeof armor && !memcmp(text, armor, sizeof armor - 1)) {
        /* Armor headers end at the first empty line; base64 packets follow. */
        const char *body = strstr(text, "\n\n"), *wide = strstr(text, "\r\n\r\n");
        body = body && (!wide || body < wide) ? body + 2 : wide ? wide + 4 : "";
        first = strlen(body) >= BASE64_QUANTUM_CHARS &&
                        EVP_DecodeBlock(decoded, (const unsigned char *)body,
                                        BASE64_QUANTUM_CHARS) == BASE64_QUANTUM_BYTES
                    ? decoded[0]
                    : 0;
    }
    free(text);
    return first == 0x88 || first == 0x89 || first == 0x8a || first == 0xc2;
}
/* The text after PREFIX when S starts with it, or NULL. */
static char *after_prefix(char *s, const char *prefix) {
    size_t length = strlen(prefix);
    return strncmp(s, prefix, length) ? NULL : s + length;
}
/* Anthropic signs each release's manifest.json, and the manifest names the
 * SHA-256 of every platform executable. gpgv checks the detached signature
 * against the built-in release key alone, so a good signature from any other
 * key, an expired or revoked key and a damaged signature are all rejected. */
static void verify_signature(const char *manifest, const char *signature) {
    tm_regular(manifest);
    tm_regular(signature);
    if (!detached_signature(signature))
        tm_die(
            "signature_invalid",
            "The release signature is not a detached signature; the existing runtime was preserved.");
    char *home = tm_strdup(signature), *slash = strrchr(home, '/');
    if (!slash || slash == home)
        tm_die("unsafe_path", "Signature files need a private working directory.");
    *slash = 0;
    static const char key_suffix[] = ".key";
    size_t key_size = strlen(signature) + sizeof key_suffix;
    char *key = tm_alloc(key_size);
    snprintf(key, key_size, "%s%s", signature, key_suffix);
    int fd = open(key, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0)
        tm_die("unsafe_path", "Cannot stage the release key in the working directory.");
    tm_write_all(fd, tm_release_key, sizeof tm_release_key);
    if (close(fd))
        tm_die("unsafe_path", "Cannot stage the release key in the working directory.");
    int output[2];
    if (pipe2(output, O_CLOEXEC))
        tm_die("signature_failed", "Cannot start signature verification.");
    pid_t child = fork();
    if (child < 0)
        tm_die("signature_failed", "Cannot start signature verification.");
    if (!child) {
        int null = open("/dev/null", O_RDWR | O_CLOEXEC);
        if (null < 0 || dup2(null, STDIN_FILENO) < 0 || dup2(output[1], STDOUT_FILENO) < 0 ||
            dup2(null, STDERR_FILENO) < 0)
            _exit(TM_CHILD_SETUP_FAILED);
        char *arguments[] = {"gpgv",
                             "--homedir",
                             home,
                             "--keyring",
                             key,
                             "--status-fd", /* the pipe, now standard output */
                             "1",
                             (char *)signature,
                             (char *)manifest,
                             NULL};
        execvp(arguments[0], arguments);
        _exit(TM_CHILD_EXEC_FAILED);
    }
    close(output[1]);
    char status[MAX_SIGNATURE_STATUS + 1];
    size_t used = 0;
    bool rejected = false;
    for (;;) {
        ssize_t n = read(output[0], status + used, MAX_SIGNATURE_STATUS - used);
        if (n < 0 && errno == EINTR)
            continue;
        if (n <= 0)
            break;
        used += (size_t)n;
        if (used == MAX_SIGNATURE_STATUS) {
            rejected = true; /* Never judge a truncated verification report. */
            break;
        }
    }
    close(output[0]);
    int code = 0;
    while (waitpid(child, &code, 0) < 0)
        if (errno != EINTR)
            tm_die("signature_failed", "Cannot finish signature verification.");
    unlink(key);
    free(key);
    free(home);
    /* A setup failure, like any other non-zero status, leaves the signature
     * unverified. */
    if (WIFEXITED(code) && WEXITSTATUS(code) == TM_CHILD_EXEC_FAILED)
        tm_die("prerequisites", "Signature verification needs gpgv (Termux package: gpgv).");
    rejected = rejected || !WIFEXITED(code) || WEXITSTATUS(code) != 0;
    status[used] = 0;
    unsigned int good = 0, valid = 0;
    char *save = NULL;
    for (char *line = strtok_r(status, "\n", &save); line; line = strtok_r(NULL, "\n", &save)) {
        /* gpgv --status-fd lines: "[GNUPG:] KEYWORD arguments". */
        char *word = after_prefix(line, "[GNUPG:] ");
        if (!word)
            continue;
        if (after_prefix(word, "GOODSIG "))
            good++;
        else if (after_prefix(word, "VALIDSIG ")) {
            /* The last field names the primary key that owns the signing key;
             * the one before it is the signature class, 00 for a signature
             * over a binary document such as the manifest. */
            char *primary = strrchr(word, ' ');
            if (strcmp(primary + 1, TM_RELEASE_KEY_FINGERPRINT))
                rejected = true;
            *primary = 0;
            const char *class = strrchr(word, ' ');
            if (!class || strcmp(class + 1, "00"))
                rejected = true;
            valid++;
        } else {
            static const char *const refusals[] = {"BADSIG ",    "ERRSIG ",    "EXPSIG ",
                                                   "EXPKEYSIG ", "REVKEYSIG ", "NO_PUBKEY "};
            for (size_t i = 0; i < sizeof refusals / sizeof refusals[0]; i++)
                if (after_prefix(word, refusals[i]))
                    rejected = true;
        }
    }
    if (rejected || good != 1 || valid != 1)
        tm_die("signature_invalid",
               "Anthropic's release signature did not verify; the existing runtime was preserved.");
}
/* Verify a release manifest and return the executable digest it signs. The
 * manifest is compared before and after verification so the bytes parsed are
 * the bytes gpgv accepted. */
static void signed_digest(const char *manifest, const char *signature, const char *version,
                          char digest[TM_SHA256_TEXT_BYTES],
                          char manifest_hash[TM_SHA256_TEXT_BYTES]) {
    size_t size, again_size;
    char *text = tm_read_file(manifest, TM_METADATA_MAX, &size);
    verify_signature(manifest, signature);
    char *again = tm_read_file(manifest, TM_METADATA_MAX, &again_size);
    if (size != again_size || memcmp(text, again, size))
        tm_die("signature_invalid", "The release manifest changed during verification.");
    free(again);
    tm_sha256(manifest, manifest_hash);
    json_object *parsed = tm_json_parse(text, size);
    free(text);
    if (!json_object_is_type(parsed, json_type_object) ||
        strcmp(tm_json_string(parsed, "version"), version))
        tm_die("invalid_metadata",
               "The signed manifest describes a different Claude Code version.");
    json_object *platform = tm_json_field(tm_json_field(parsed, "platforms", json_type_object),
                                          PLATFORM, json_type_object);
    const char *checksum = tm_json_string(platform, "checksum");
    if (strcmp(tm_json_string(platform, "binary"), "claude") ||
        !tm_hex_valid(checksum, TM_SHA256_HEX_CHARS))
        tm_die("invalid_metadata",
               "The signed manifest has no usable Linux ARM64 musl executable digest.");
    memcpy(digest, checksum, TM_SHA256_TEXT_BYTES);
    json_object_put(parsed);
}
static json_object *make_plan(const char *path, const char *selector, const char *policy,
                              const char *metadata_path, const char *signed_manifest,
                              const char *signature) {
    bool allow = !strcmp(policy, "allow-unverified"), by_signature = !strcmp(policy, "signed");
    if (!allow && !by_signature && strcmp(policy, "pinned"))
        tm_die("invalid_policy", "Use pinned, signed or allow-unverified acquisition policy.");
    json_object *manifest = tm_json_read(path), *plan = ready_plan(manifest);
    if (source_unverified(plan) && !allow)
        tm_die("unverified_version",
               "This saved release remains unverified; explicitly allow it before repair.");
    const char *pinned = tm_json_string(plan, "version");
    if (!strcmp(selector, "pinned") || !strcmp(selector, pinned)) {
        json_object_put(manifest);
        return plan;
    }
    if (strcmp(selector, "latest") && !tm_version_valid(selector))
        tm_die("invalid_version", "Use pinned, latest, or an exact X.Y.Z version.");
    if (!allow && !by_signature)
        tm_die("unverified_version",
               "Explicitly allow an unverified release before selecting another version.");
    /* A signature covers one exact version, so a channel name is resolved first. */
    if (by_signature && !tm_version_valid(selector))
        tm_die("invalid_version", "A signed release needs an exact X.Y.Z version.");
    if (!metadata_path) {
        json_object *pending = json_object_new_object();
        /* Each URL has room for the longest version the selector check admits. */
        char metadata_url[sizeof METADATA_URL_PREFIX + TM_VERSION_MAX_CHARS],
            release_url[sizeof RELEASES + TM_VERSION_MAX_CHARS + sizeof SIGNATURE_URL_SUFFIX - 1];
        snprintf(metadata_url, sizeof metadata_url, "%s%s", METADATA_URL_PREFIX, selector);
        json_object_object_add(pending, "schema", json_object_new_int(1));
        add_string(pending, "status", "metadata_required");
        add_string(pending, "metadata_url", metadata_url);
        add_string(pending, "selector", selector);
        if (by_signature) {
            snprintf(release_url, sizeof release_url, "%s%s%s", RELEASES, selector,
                     MANIFEST_URL_SUFFIX);
            add_string(pending, "manifest_url", release_url);
            snprintf(release_url, sizeof release_url, "%s%s%s", RELEASES, selector,
                     SIGNATURE_URL_SUFFIX);
            add_string(pending, "signature_url", release_url);
        }
        json_object_put(plan);
        json_object_put(manifest);
        return pending;
    }
    json_object *metadata = tm_json_read(metadata_path);
    if (strcmp(tm_json_string(metadata, "name"), PACKAGE))
        tm_die("invalid_metadata", "The registry returned a different package.");
    exact_array(metadata, "os", "linux");
    exact_array(metadata, "cpu", "arm64");
    exact_array(metadata, "libc", "musl");
    const char *version = tm_json_string(metadata, "version");
    if (!tm_version_valid(version) || (strcmp(selector, "latest") && strcmp(selector, version)))
        tm_die("invalid_metadata", "The registry returned a different or invalid version.");
    json_object *dist = tm_json_field(metadata, "dist", json_type_object),
                *source = json_object_new_object();
    add_string(source, "version", version);
    add_string(source, "package", PACKAGE);
    add_string(source, "tarball", tm_json_string(dist, "tarball"));
    add_string(source, "integrity", tm_json_string(dist, "integrity"));
    if (by_signature) {
        if (!signed_manifest || !signature)
            tm_die("invalid_arguments", "A signed release needs its manifest and signature.");
        char digest[TM_SHA256_TEXT_BYTES], manifest_hash[TM_SHA256_TEXT_BYTES];
        signed_digest(signed_manifest, signature, version, digest, manifest_hash);
        add_string(source, "binary_sha256", digest);
        add_string(source, "signed_manifest_sha256", manifest_hash);
    }
    json_object *validated = claude_source(source, false);
    if (strcmp(version, pinned)) {
        json_object_object_add(plan, "claude", validated);
        add_string(plan, "version", version);
        add_string(plan, "compatibility_status", by_signature ? "signed" : "unverified");
        json_object_object_add(plan, "verified", json_object_new_boolean(by_signature));
        add_downloads(plan);
    } else
        json_object_put(validated); /* Keep the stronger original pin, not mutable metadata. */
    json_object_put(source);
    json_object_put(metadata);
    json_object_put(manifest);
    return plan;
}
static json_object *entry_for(json_object *plan, const char *kind) {
    int index = !strcmp(kind, "claude") ? 0 : !strcmp(kind, "musl") ? 1 : -1;
    if (index < 0)
        tm_die("invalid_arguments", "Choose the claude or musl artifact.");
    return json_object_array_get_idx(tm_json_field(plan, "downloads", json_type_array),
                                     (size_t)index);
}
static int verify_archive(json_object *plan, const char *kind, const char *path) {
    json_object *entry = entry_for(plan, kind);
    uint64_t maximum =
        (uint64_t)json_object_get_int64(tm_json_field(entry, "max_bytes", json_type_int));
    tm_regular(path);
    struct stat st;
    if (lstat(path, &st) || st.st_size < 0 || (uint64_t)st.st_size > maximum)
        tm_die("artifact_too_large", "The source archive exceeds its supported size limit.");
    int fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0 || fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_uid != getuid())
        tm_die("integrity_failed", "Cannot open the source archive safely.");
    const EVP_MD *md = EVP_get_digestbyname(tm_json_string(entry, "algorithm"));
    EVP_MD_CTX *context = EVP_MD_CTX_new();
    if (!md || !context || EVP_DigestInit_ex(context, md, NULL) != 1)
        tm_die("integrity_failed", "Cannot initialize source verification.");
    uint64_t total = 0;
    unsigned char buffer[65536], digest[EVP_MAX_MD_SIZE];
    unsigned int length;
    for (;;) {
        ssize_t n = read(fd, buffer, sizeof buffer);
        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0)
            tm_die("integrity_failed", "Cannot finish reading the source archive.");
        if (!n)
            break;
        total += (uint64_t)n;
        if (total > maximum)
            tm_die("artifact_too_large", "The source archive grew beyond its supported size.");
        if (EVP_DigestUpdate(context, buffer, (size_t)n) != 1)
            tm_die("integrity_failed", "Cannot hash the source archive.");
    }
    if (EVP_DigestFinal_ex(context, digest, &length) != 1)
        tm_die("integrity_failed", "Cannot finish source verification.");
    EVP_MD_CTX_free(context);
    /* Sources are hashed with SHA-256 or SHA-512, the longer. */
    char actual[TM_SHA512_TEXT_BYTES];
    if (length > SHA512_DIGEST_LENGTH)
        tm_die("integrity_failed", "Unexpected source digest size.");
    for (unsigned int i = 0; i < length; i++)
        snprintf(actual + i * 2, 3, "%02x", digest[i]);
    const char *expected = tm_json_string(entry, "digest");
    if (strlen(expected) != length * 2 || CRYPTO_memcmp(actual, expected, length * 2))
        tm_die("integrity_failed", "Source integrity failed; the existing runtime was preserved.");
    if (lseek(fd, 0, SEEK_SET) < 0)
        tm_die("integrity_failed", "Cannot rewind the verified source archive.");
    return fd;
}

struct decoded_reader {
    struct archive *raw;
    uint64_t total;
    unsigned char buffer[65536];
};
static la_ssize_t decoded_read(struct archive *tar, void *data, const void **buffer) {
    (void)tar;
    struct decoded_reader *reader = data;
    la_ssize_t n = archive_read_data(reader->raw, reader->buffer, sizeof reader->buffer);
    if (n < 0)
        tm_die("invalid_archive", "The gzip source is corrupt or truncated.");
    reader->total += (uint64_t)n;
    if (reader->total > MAX_DECODED)
        tm_die("archive_too_large",
               "The decoded archive exceeds its supported size, including padding.");
    *buffer = reader->buffer;
    return n;
}
static char *normalized_name(const char *raw) {
    if (!raw || !*raw || strlen(raw) >= PATH_MAX || raw[0] == '/')
        tm_die("unsafe_archive", "The archive contains an unsafe entry path.");
    for (const unsigned char *p = (const unsigned char *)raw; *p; p++)
        if (*p == '\\' || tm_ascii_control(*p))
            tm_die("unsafe_archive", "The archive contains invalid path bytes.");
    char *copy = tm_strdup(raw), *out = tm_alloc(strlen(raw) + 1), *save = NULL;
    for (char *part = strtok_r(copy, "/", &save); part; part = strtok_r(NULL, "/", &save)) {
        if (!strcmp(part, ".."))
            tm_die("unsafe_archive", "The archive contains a traversing path.");
        if (!strcmp(part, "."))
            continue;
        if (*out)
            strcat(out, "/");
        strcat(out, part);
    }
    free(copy);
    return out;
}
static int child_directory(int root, const char *name) {
    if (mkdirat(root, name, 0700) && errno != EEXIST)
        tm_die("write_failed", "Cannot create a candidate directory.");
    int fd = openat(root, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    struct stat st;
    if (fd < 0 || fstat(fd, &st) || !S_ISDIR(st.st_mode) || st.st_uid != getuid())
        tm_die("unsafe_path", "A candidate subdirectory is unsafe.");
    return fd;
}
static char *extract_files(int source_fd, int root, bool musl, int lib, int licenses) {
    struct archive *raw = archive_read_new(), *tar = archive_read_new();
    if (!raw || !tar)
        tm_die("memory", "Cannot create archive readers.");
    archive_read_support_filter_gzip(raw);
    archive_read_support_format_raw(raw);
    if (archive_read_open_fd(raw, source_fd, 65536) != ARCHIVE_OK)
        tm_die("invalid_archive", "Cannot read the gzip source archive.");
    struct archive_entry *entry;
    if (archive_read_next_header(raw, &entry) != ARCHIVE_OK ||
        archive_filter_code(raw, 0) != ARCHIVE_FILTER_GZIP)
        tm_die("invalid_archive", "Expected a gzip-compressed source archive.");
    archive_read_support_format_tar(tar);
    if (archive_read_set_format_option(tar, "tar", "read_concatenated_archives", "1") != ARCHIVE_OK)
        tm_die("archive_unsupported",
               "libarchive lacks concatenated tar support; update that package.");
    struct decoded_reader reader = {.raw = raw, .total = 0};
    if (archive_read_open(tar, &reader, NULL, decoded_read, NULL) != ARCHIVE_OK)
        tm_die("invalid_archive", "Cannot read the bounded tar source.");
    /* One bit per member taken from the archive. The npm package must hold the
     * binary and manifest, its license is optional; Alpine's archive must hold
     * the loader. */
    enum member {
        MEMBER_BINARY = 1U << 0,
        MEMBER_MANIFEST = 1U << 1,
        MEMBER_LICENSE = 1U << 2,
        MEMBER_LOADER = 1U << 3,
    };
    const unsigned int required = musl ? MEMBER_LOADER : MEMBER_BINARY | MEMBER_MANIFEST;
    unsigned int seen = 0, count = 0;
    char *manifest = NULL;
    int status;
    while ((status = archive_read_next_header(tar, &entry)) != ARCHIVE_EOF) {
        if (status != ARCHIVE_OK || ++count > MAX_ARCHIVE_ENTRIES)
            tm_die("invalid_archive", "The tar source is malformed or has too many entries.");
        char *name = normalized_name(archive_entry_pathname(entry));
        mode_t type = archive_entry_filetype(entry);
        bool linked = archive_entry_symlink(entry) || archive_entry_hardlink(entry);
        if ((!strcmp(name, "package") || !strcmp(name, "lib")) && (type != AE_IFDIR || linked))
            tm_die("unsafe_archive", "An archive parent is not a plain directory.");
        unsigned int bit = 0;
        const char *target = NULL;
        int parent = root;
        uint64_t maximum = TM_METADATA_MAX;
        if (!musl && !strcmp(name, "package/claude")) {
            bit = MEMBER_BINARY;
            target = "claude";
            maximum = MAX_BINARY;
        }
        if (!musl && !strcmp(name, "package/package.json"))
            bit = MEMBER_MANIFEST;
        if (!musl && !strcmp(name, "package/LICENSE.md")) {
            bit = MEMBER_LICENSE;
            target = "claude-LICENSE.md";
            parent = licenses;
        }
        if (musl && !strcmp(name, "lib/ld-musl-aarch64.so.1")) {
            bit = MEMBER_LOADER;
            target = "ld-musl-aarch64.so.1";
            parent = lib;
            maximum = MAX_LOADER;
        }
        free(name);
        if (!bit) {
            if (archive_read_data_skip(tar) != ARCHIVE_OK)
                tm_die("invalid_archive", "Cannot skip an unused archive member.");
            continue;
        }
        if ((seen & bit) || type != AE_IFREG || linked || archive_entry_sparse_count(entry) > 0 ||
            !archive_entry_size_is_set(entry) || archive_entry_size(entry) < 0 ||
            (uint64_t)archive_entry_size(entry) > maximum)
            tm_die("unsafe_archive",
                   "A selected archive member is duplicated, linked, sparse, or oversized.");
        seen |= bit;
        uint64_t expected = (uint64_t)archive_entry_size(entry), done = 0;
        int output = -1;
        if (target) {
            output = openat(parent, target, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                            bit == MEMBER_LICENSE ? 0600 : 0700);
            if (output < 0)
                tm_die("candidate_not_empty",
                       "Candidate output already exists or cannot be safely created.");
        } else
            manifest = tm_alloc((size_t)expected + 1);
        unsigned char buffer[65536];
        la_ssize_t n;
        while ((n = archive_read_data(tar, buffer, sizeof buffer)) > 0) {
            done += (uint64_t)n;
            if (done > expected || done > maximum)
                tm_die("invalid_archive", "An archive member exceeded its declared size.");
            if (target)
                tm_write_all(output, buffer, (size_t)n);
            else {
                if (memchr(buffer, 0, (size_t)n))
                    tm_die("invalid_metadata", "The package manifest contains NUL bytes.");
                memcpy(manifest + done - (uint64_t)n, buffer, (size_t)n);
            }
        }
        if (n < 0 || done != expected)
            tm_die("invalid_archive", "An archive member is corrupt or truncated.");
        if (output >= 0) {
            if (fsync(output) || close(output))
                tm_die("sync_failed", "Cannot durably save a candidate payload.");
        }
    }
    /* Even a tar end marker must not hide a decompression bomb after it. */
    const void *ignored;
    while (decoded_read(tar, &reader, &ignored) > 0) {
    }
    if ((seen & required) != required)
        tm_die("invalid_archive", "The official archive is missing a required file.");
    archive_read_free(tar);
    archive_read_free(raw);
    return manifest;
}
/* The largest dynamic string table read into memory: 16 MiB. */
#define MAX_DYNAMIC_STRINGS (16ULL * TM_METADATA_MAX)
static void read_at(int fd, uint64_t size, uint64_t offset, void *buffer, size_t count) {
    if (offset > size || count > size - offset)
        tm_die("invalid_elf", "An ELF structure points outside its source file.");
    size_t done = 0;
    while (done < count) {
        ssize_t n = pread(fd, (char *)buffer + done, count - done, (off_t)(offset + done));
        if (n < 0 && errno == EINTR)
            continue;
        if (n <= 0)
            tm_die("invalid_elf", "The ELF source was truncated while checking it.");
        done += (size_t)n;
    }
}
static json_object *inspect_elf(const char *path, bool loader) {
    tm_regular(path);
    int fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    struct stat st;
    if (fd < 0 || fstat(fd, &st) || st.st_size < 0 ||
        (uint64_t)st.st_size > (loader ? MAX_LOADER : MAX_BINARY))
        tm_die("invalid_elf", "The ELF source is missing or exceeds its supported size.");
    uint64_t size = (uint64_t)st.st_size;
    Elf64_Ehdr header;
    read_at(fd, size, 0, &header, sizeof header);
#if __BYTE_ORDER__ != __ORDER_LITTLE_ENDIAN__
    tm_die("invalid_elf", "This verifier currently requires a little-endian build host.");
#endif
    if (memcmp(header.e_ident, ELFMAG, SELFMAG) || header.e_ident[EI_CLASS] != ELFCLASS64 ||
        header.e_ident[EI_DATA] != ELFDATA2LSB || header.e_ident[EI_VERSION] != EV_CURRENT ||
        header.e_version != EV_CURRENT || header.e_machine != EM_AARCH64 ||
        (header.e_type != ET_EXEC && header.e_type != ET_DYN) || header.e_ehsize != sizeof header ||
        header.e_phentsize != sizeof(Elf64_Phdr) || !header.e_phnum ||
        header.e_phnum > TM_ELF_MAX_PROGRAM_HEADERS)
        tm_die("invalid_elf", "Expected a supported little-endian ARM64 ELF payload.");
    Elf64_Phdr program[TM_ELF_MAX_PROGRAM_HEADERS];
    read_at(fd, size, header.e_phoff, program, header.e_phnum * sizeof program[0]);
    unsigned int interpreters = 0, dynamics = 0, loads = 0;
    Elf64_Phdr dynamic = {0};
    for (unsigned int i = 0; i < header.e_phnum; i++) {
        Elf64_Phdr p = program[i];
        if (p.p_offset > size || p.p_filesz > size - p.p_offset ||
            p.p_vaddr > UINT64_MAX - p.p_filesz)
            tm_die("invalid_elf", "An ELF segment is out of bounds.");
        if (p.p_type == PT_LOAD) {
            loads++;
            if (p.p_filesz > p.p_memsz || p.p_vaddr > UINT64_MAX - p.p_memsz)
                tm_die("invalid_elf", "An ELF load segment has an inconsistent memory range.");
        }
        if (p.p_type == PT_INTERP) {
            interpreters++;
            char interpreter[sizeof INTERPRETER];
            if (p.p_filesz != sizeof INTERPRETER)
                tm_die("invalid_elf", "The ELF interpreter is unsupported.");
            read_at(fd, size, p.p_offset, interpreter, sizeof interpreter);
            if (memcmp(interpreter, INTERPRETER, sizeof interpreter))
                tm_die("invalid_elf", "The ELF interpreter is unsupported.");
        }
        if (p.p_type == PT_DYNAMIC) {
            dynamics++;
            dynamic = p;
        }
    }
    if (!loads || interpreters != (loader ? 0U : 1U) || dynamics > 1 || (!loader && !dynamics))
        tm_die("invalid_elf", "The ELF interpreter or dynamic-linking layout is unsupported.");
    /* DT_NEEDED, DT_RPATH and DT_RUNPATH entries, each naming a string. */
    struct dynamic_string {
        uint64_t index;
        Elf64_Sxword tag;
    } strings_used[32];
    const unsigned int strings_max = sizeof strings_used / sizeof strings_used[0];
    uint64_t strings_address = 0, strings_size = 0;
    unsigned int count = 0, needed = 0, addresses = 0, lengths = 0;
    if (dynamics) {
        if (dynamic.p_filesz > TM_METADATA_MAX || dynamic.p_filesz % sizeof(Elf64_Dyn))
            tm_die("invalid_elf", "The ELF dynamic table is invalid.");
        bool terminated = false;
        for (uint64_t offset = 0; offset < dynamic.p_filesz; offset += sizeof(Elf64_Dyn)) {
            Elf64_Dyn value;
            read_at(fd, size, dynamic.p_offset + offset, &value, sizeof value);
            if (value.d_tag == DT_NULL) {
                terminated = true;
                break;
            }
            if (value.d_tag == DT_STRTAB) {
                strings_address = value.d_un.d_ptr;
                addresses++;
            }
            if (value.d_tag == DT_STRSZ) {
                strings_size = value.d_un.d_val;
                lengths++;
            }
            if (value.d_tag == DT_NEEDED || value.d_tag == DT_RPATH || value.d_tag == DT_RUNPATH) {
                if (count == strings_max)
                    tm_die("invalid_elf", "The ELF has too many dynamic dependencies.");
                if (value.d_tag == DT_NEEDED)
                    needed++;
                strings_used[count++] =
                    (struct dynamic_string){.index = value.d_un.d_val, .tag = value.d_tag};
            }
        }
        if (!terminated)
            tm_die("invalid_elf", "The ELF dynamic table has no terminator.");
    }
    if (needed != (loader ? 0U : 1U))
        tm_die("invalid_elf", "The ELF requires unsupported shared libraries.");
    if (count) {
        if (addresses != 1 || lengths != 1 || !strings_size || strings_size > MAX_DYNAMIC_STRINGS ||
            strings_address > UINT64_MAX - strings_size)
            tm_die("invalid_elf", "The ELF string table is invalid.");
        uint64_t offset = 0;
        unsigned int mappings = 0;
        for (unsigned int i = 0; i < header.e_phnum; i++) {
            Elf64_Phdr p = program[i];
            if (p.p_type == PT_LOAD && p.p_vaddr <= strings_address &&
                strings_address + strings_size <= p.p_vaddr + p.p_filesz) {
                offset = p.p_offset + strings_address - p.p_vaddr;
                mappings++;
            }
        }
        if (mappings != 1)
            tm_die("invalid_elf", "The ELF string table has no unique file mapping.");
        char *strings = tm_alloc((size_t)strings_size);
        read_at(fd, size, offset, strings, (size_t)strings_size);
        for (unsigned int i = 0; i < count; i++) {
            uint64_t index = strings_used[i].index;
            if (index >= strings_size ||
                !memchr(strings + index, 0, (size_t)(strings_size - index)))
                tm_die("invalid_elf", "An ELF dependency name is invalid.");
            if ((strings_used[i].tag == DT_NEEDED && strcmp(strings + index, LIBC)) ||
                (strings_used[i].tag != DT_NEEDED && strings[index]))
                tm_die("invalid_elf",
                       "The ELF requires an unsupported dependency or library search path.");
        }
        free(strings);
    }
    close(fd);
    json_object *out = json_object_new_object(), *libraries = json_object_new_array();
    json_object_object_add(out, "class", json_object_new_int(64));
    add_string(out, "endianness", "little");
    add_string(out, "machine", "aarch64");
    json_object_object_add(out, "interpreter", loader ? NULL : json_object_new_string(INTERPRETER));
    if (!loader)
        json_object_array_add(libraries, json_object_new_string(LIBC));
    json_object_object_add(out, "needed", libraries);
    return out;
}
static void extract_payload(json_object *plan, const char *npm, const char *loader_archive,
                            const char *release) {
    int npm_fd = verify_archive(plan, "claude", npm),
        loader_fd = verify_archive(plan, "musl", loader_archive);
    tm_directory(release, false);
    int root = open(release, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (root < 0)
        tm_die("unsafe_path", "The candidate directory is unavailable.");
    struct stat existing;
    if (!fstatat(root, "payload.json", &existing, AT_SYMLINK_NOFOLLOW) || errno != ENOENT)
        tm_die("candidate_not_empty", "The candidate already contains payload metadata.");
    int lib = child_directory(root, "lib"), licenses = child_directory(root, "licenses");
    char *manifest_text = extract_files(npm_fd, root, false, lib, licenses);
    json_object *manifest = tm_json_parse(manifest_text, strlen(manifest_text));
    json_object *claude = tm_json_field(plan, "claude", json_type_object),
                *musl = tm_json_field(plan, "musl", json_type_object);
    if (strcmp(tm_json_string(manifest, "name"), PACKAGE) ||
        strcmp(tm_json_string(manifest, "version"), tm_json_string(claude, "version")))
        tm_die("invalid_metadata",
               "The npm archive manifest does not match the selected package/version.");
    exact_array(manifest, "os", "linux");
    exact_array(manifest, "cpu", "arm64");
    exact_array(manifest, "libc", "musl");
    free(manifest_text);
    json_object_put(manifest);
    /* From the loader archive, an Alpine release's whole root file system or
     * its musl package, only the loader itself is taken. */
    free(extract_files(loader_fd, root, true, lib, licenses));
    close(npm_fd);
    close(loader_fd);
    char *binary = tm_path(release, "claude"),
         *loader = tm_path(release, "lib/ld-musl-aarch64.so.1"), hash[TM_SHA256_TEXT_BYTES];
    tm_sha256(binary, hash);
    const char *expected = tm_json_optional_string(claude, "binary_sha256");
    if (expected && strcmp(expected, hash))
        tm_die("integrity_failed", "The original Claude binary differs from its recorded SHA-256.");
    add_string(claude, "binary_sha256", hash);
    tm_sha256(loader, hash);
    if (strcmp(tm_json_string(musl, "loader_sha256"), hash))
        tm_die("integrity_failed", "The extracted musl loader differs from its recorded SHA-256.");
    json_object_object_add(claude, "elf", inspect_elf(binary, false));
    json_object_object_add(musl, "elf", inspect_elf(loader, true));
    /* Only now, with both originals verified byte for byte, is the release
     * prepared to run without PRoot. */
    if (tm_backend_native(tm_json_string(plan, "backend")))
        json_object_object_add(
            plan, "native",
            tm_native_install(release, tm_json_string(musl, "native_loader_sha256")));
    if (fsync(lib) || fsync(licenses) || fsync(root))
        tm_die("sync_failed", "Cannot durably save the candidate directories.");
    close(lib);
    close(licenses);
    close(root);
    json_object_object_del(plan, "downloads");
    json_object_object_del(plan, "status");
    char *receipt = tm_path(release, "payload.json");
    tm_json_write(receipt, plan);
    tm_json_print(plan);
    free(receipt);
    free(binary);
    free(loader);
}
static void print_field(const char *path, const char *field) {
    json_object *input = tm_json_read(path);
    const char *status = tm_json_optional_string(input, "status");
    if (status && !strcmp(status, "metadata_required")) {
        if (json_object_get_int(tm_json_field(input, "schema", json_type_int)) != 1)
            tm_die("invalid_metadata", "Unsupported source-plan schema.");
        const char *selector = tm_json_string(input, "selector");
        if (strcmp(selector, "latest") && !tm_version_valid(selector))
            tm_die("invalid_metadata", "Invalid metadata selector.");
        if (!strcmp(field, "status"))
            puts("metadata_required");
        else if (!strcmp(field, "metadata-url"))
            printf("%s%s\n", METADATA_URL_PREFIX, selector);
        else if (!strcmp(field, "manifest-url") && tm_version_valid(selector))
            printf("%s%s%s\n", RELEASES, selector, MANIFEST_URL_SUFFIX);
        else if (!strcmp(field, "signature-url") && tm_version_valid(selector))
            printf("%s%s%s\n", RELEASES, selector, SIGNATURE_URL_SUFFIX);
        else
            tm_die("invalid_arguments", "A version must be resolved before reading source fields.");
    } else {
        json_object *plan = ready_plan(input);
        if (!strcmp(field, "status"))
            puts("ready");
        else if (!strcmp(field, "version"))
            puts(tm_json_string(plan, "version"));
        else {
            const char *dash = strchr(field, '-');
            if (!dash || (strncmp(field, "claude-", 7) && strncmp(field, "musl-", 5)))
                tm_die("invalid_arguments", "Unknown acquisition scalar field.");
            json_object *entry = entry_for(plan, field[0] == 'c' ? "claude" : "musl");
            const char *key = dash + 1;
            if (!strcmp(key, "url"))
                puts(tm_json_string(entry, "url"));
            else if (!strcmp(key, "cache"))
                puts(tm_json_string(entry, "cache_key"));
            else if (!strcmp(key, "max"))
                printf("%" PRId64 "\n",
                       json_object_get_int64(tm_json_field(entry, "max_bytes", json_type_int)));
            else
                tm_die("invalid_arguments", "Unknown acquisition scalar field.");
        }
        json_object_put(plan);
    }
    json_object_put(input);
}
#define MAX_REGISTRY_DOCUMENT (16U * 1024U * 1024U)
struct available {
    const char *version;
    char released[TM_UTC_DATE_CHARS + 1];
    json_object *tags;
    /* The pin_history entry for a formerly pinned version, or NULL. */
    json_object *formerly;
    /* An installed copy that was admitted with --allow-unverified. */
    bool pinned, active, retained, deprecated, in_registry, unchecked;
};
static int compare_versions(const char *left, const char *right) {
    for (int part = 0; part < 3; part++) {
        size_t a = strcspn(left, "."), b = strcspn(right, ".");
        if (a != b)
            return a > b ? 1 : -1;
        int difference = memcmp(left, right, a);
        if (difference)
            return difference;
        left += a + (left[a] != 0);
        right += b + (right[b] != 0);
    }
    return 0;
}
static int newest_first(const void *left, const void *right) {
    return compare_versions(((const struct available *)right)->version,
                            ((const struct available *)left)->version);
}
/* Registry text reaches the JSON listing, so only plain npm dist-tag names are
 * kept there; the text view names just the latest and stable channels. */
#define MAX_TAG_NAME 32
/* The largest explicit --limit for the available listing. */
#define MAX_LISTING_LIMIT 10000UL
static bool tag_name_valid(const char *name) {
    size_t length = strlen(name);
    if (!length || length > MAX_TAG_NAME)
        return false;
    for (const char *p = name; *p; p++)
        if (!islower((unsigned char)*p) && !isdigit((unsigned char)*p) && !strchr("._-", *p))
            return false;
    return true;
}
static struct available *find_available(struct available *list, size_t count, const char *version) {
    for (size_t i = 0; i < count; i++)
        if (!strcmp(list[i].version, version))
            return &list[i];
    return NULL;
}
static struct available *add_local(struct available **list, size_t *count, size_t *capacity,
                                   const char *version) {
    struct available *entry = find_available(*list, *count, version);
    if (entry)
        return entry;
    if (*count == *capacity) {
        *capacity = *capacity ? *capacity * 2 : 16;
        *list = realloc(*list, *capacity * sizeof **list);
        if (!*list)
            tm_die("out_of_memory", "Cannot list available releases.");
    }
    entry = &(*list)[(*count)++];
    memset(entry, 0, sizeof *entry);
    entry->version = version;
    entry->tags = json_object_new_array();
    return entry;
}
/* Release identifiers start with the exact Claude Code version. */
static char *release_version(const char *id) {
    size_t length = strcspn(id, "-");
    char *version = tm_alloc(length + 1);
    memcpy(version, id, length);
    version[length] = 0;
    if (!tm_version_valid(version))
        tm_die("invalid_state", "A release identifier has no valid version.");
    return version;
}
static void list_available(const char *manifest_path, const char *metadata_path, const char *root,
                           const char *limit_text, const char *format) {
    size_t limit = SIZE_MAX;
    if (strcmp(limit_text, "all")) {
        char *end;
        errno = 0;
        unsigned long value = strtoul(limit_text, &end, 10);
        if (errno || !*limit_text || *end || !value || value > MAX_LISTING_LIMIT)
            tm_die("invalid_arguments", "Use a positive listing limit or all.");
        limit = value;
    }
    bool json = !strcmp(format, "json");
    if (!json && strcmp(format, "text"))
        tm_die("invalid_arguments", "Choose text or json listing output.");
    json_object *manifest = tm_json_read(manifest_path);
    json_object *claude = tm_json_field(manifest, "claude", json_type_object);
    if (strcmp(tm_json_string(claude, "package"), PACKAGE))
        tm_die("invalid_metadata", "Only the official ARM64 musl package is supported.");
    const char *pinned = tm_json_string(claude, "version");
    if (!tm_version_valid(pinned))
        tm_die("invalid_metadata", "The project pin is not an exact version.");
    size_t size;
    char *text = tm_read_file(metadata_path, MAX_REGISTRY_DOCUMENT, &size);
    json_object *metadata = tm_json_parse(text, size);
    free(text);
    if (strcmp(tm_json_string(metadata, "name"), PACKAGE))
        tm_die("invalid_metadata", "The registry returned a different package.");
    json_object *versions = tm_json_field(metadata, "versions", json_type_object), *tags = NULL,
                *times = NULL;
    if (json_object_object_get_ex(metadata, "dist-tags", &tags) &&
        !json_object_is_type(tags, json_type_object))
        tags = NULL;
    if (json_object_object_get_ex(metadata, "time", &times) &&
        !json_object_is_type(times, json_type_object))
        times = NULL;

    struct available *list = NULL;
    size_t count = 0, capacity = 0;
    json_object_object_foreach(versions, key, value) {
        if (!tm_version_valid(key) || !json_object_is_type(value, json_type_object))
            continue;
        struct available *entry = add_local(&list, &count, &capacity, key);
        entry->in_registry = true;
        json_object *field;
        entry->deprecated = json_object_object_get_ex(value, "deprecated", &field) &&
                            json_object_is_type(field, json_type_string) &&
                            json_object_get_string_len(field) > 0;
        const char *stamp = times ? tm_json_optional_string(times, key) : NULL;
        if (stamp && matches(stamp, "^[0-9]{4}-[0-9]{2}-[0-9]{2}T"))
            memcpy(entry->released, stamp, TM_UTC_DATE_CHARS);
    }
    size_t registry_count = count;
    add_local(&list, &count, &capacity, pinned)->pinned = true;
    /* Formerly pinned versions carry the project releases that accepted them.
     * Older manifests have no history; the release gate validates the field. */
    json_object *history = NULL;
    if (json_object_object_get_ex(manifest, "pin_history", &history) &&
        json_object_is_type(history, json_type_array)) {
        for (size_t i = 0; i < json_object_array_length(history); i++) {
            json_object *entry = json_object_array_get_idx(history, i);
            const char *version = json_object_is_type(entry, json_type_object)
                                      ? tm_json_optional_string(entry, "version")
                                      : NULL;
            if (!version || !tm_version_valid(version) || !strcmp(version, pinned))
                continue;
            struct available *item = add_local(&list, &count, &capacity, version);
            if (!item->formerly)
                item->formerly = entry;
        }
    } else
        history = NULL;
    const char *active = NULL;
    char *active_policy = NULL;
    json_object *state = NULL, *owned = json_object_new_array();
    char *state_path = tm_path(root, "state.json");
    if (!access(state_path, F_OK)) {
        state = tm_store_state(root);
        const char *current = tm_json_optional_string(state, "current");
        json_object *history = tm_json_field(state, "history", json_type_array);
        for (size_t i = 0; i < json_object_array_length(history); i++) {
            const char *id = json_object_get_string(json_object_array_get_idx(history, i));
            /* The owned array keeps each parsed version alive for the listing. */
            char *parsed = release_version(id);
            json_object_array_add(owned, json_object_new_string(parsed));
            free(parsed);
            const char *version = json_object_get_string(
                json_object_array_get_idx(owned, json_object_array_length(owned) - 1));
            struct available *entry = add_local(&list, &count, &capacity, version);
            if (current && !strcmp(id, current)) {
                entry->active = true;
                active = entry->version;
            }
            entry->retained = true;
            /* Only a release installed past the signature check earns a warning. */
            char *release = tm_store_release(root, id), *receipt = tm_path(release, "payload.json");
            if (!access(receipt, F_OK)) {
                json_object *payload = tm_json_read(receipt);
                const char *policy = tm_json_optional_string(payload, "compatibility_status");
                entry->unchecked |= policy && !strcmp(policy, "unverified");
                if (current && !strcmp(id, current) && policy && !active_policy)
                    active_policy = tm_strdup(policy);
                json_object_put(payload);
            }
            free(receipt);
            free(release);
        }
        /* Another copy of the active version is not a separate retained release. */
        for (size_t i = 0; i < count; i++)
            list[i].retained &= !list[i].active;
    }
    free(state_path);
    if (tags) {
        json_object_object_foreach(tags, name, target) {
            struct available *entry;
            if (tag_name_valid(name) && json_object_is_type(target, json_type_string) &&
                (entry = find_available(list, count, json_object_get_string(target))))
                json_object_array_add(entry->tags, json_object_new_string(name));
        }
    }
    qsort(list, count, sizeof *list, newest_first);

    size_t shown = 0;
    json_object *releases = json_object_new_array();
    if (!json) {
        /* The health line compares the active release with Anthropic's latest
         * channel; a release ahead of the channel is up to date too. */
        json_object *tag = NULL;
        const char *latest = tags && json_object_object_get_ex(tags, "latest", &tag) &&
                                     json_object_is_type(tag, json_type_string)
                                 ? json_object_get_string(tag)
                                 : NULL;
        char status[64] = "";
        if (active && latest && tm_version_valid(latest)) {
            if (compare_versions(active, latest) >= 0)
                snprintf(status, sizeof status, "Up to date");
            else
                snprintf(status, sizeof status, "Update available: %s", latest);
        }
        tm_print_active_summary(status[0] ? status : NULL, active, active_policy);
        puts("\nClaude Code releases for Termux (linux-arm64-musl), newest first:\n");
        printf("%-10s %-11s %-18s %s\n", "VERSION", "RELEASED", "ON THIS DEVICE", "NOTES");
    }
    for (size_t i = 0, rank = 0; i < count; i++) {
        struct available *entry = &list[i];
        /* The pin and installed releases are always listed. The text view leaves
         * pin history to --all; JSON keeps it, as its consumers expect. */
        bool local = entry->pinned || entry->active || entry->retained || (json && entry->formerly);
        bool recent = entry->in_registry && ++rank <= limit;
        if (!recent && !local)
            continue;
        if (entry->in_registry)
            shown++;
        if (json) {
            json_object *item = json_object_new_object();
            add_string(item, "version", entry->version);
            json_object_object_add(item, "released",
                                   entry->released[0] ? json_object_new_string(entry->released)
                                                      : NULL);
            json_object_object_add(item, "pinned", json_object_new_boolean(entry->pinned));
            json_object_object_add(item, "formerly_pinned",
                                   entry->formerly ? json_object_get(entry->formerly) : NULL);
            json_object_object_add(item, "active", json_object_new_boolean(entry->active));
            json_object_object_add(item, "retained", json_object_new_boolean(entry->retained));
            json_object_object_add(item, "tags", json_object_get(entry->tags));
            json_object_object_add(item, "deprecated", json_object_new_boolean(entry->deprecated));
            json_object_object_add(item, "in_registry",
                                   json_object_new_boolean(entry->in_registry));
            json_object_array_add(releases, item);
            continue;
        }
        char notes[512] = "", tested[160] = "";
        size_t used = 0;
        /* The two channels a user can select, then the device-tested, unchecked,
         * deprecated and unpublished notes. Other tags, such as next, stay in
         * the JSON listing only. */
        static const char *const channels[] = {"latest", "stable"};
        enum { CHANNEL_NOTES = sizeof channels / sizeof *channels, OTHER_NOTES = 4 };
        const char *parts[CHANNEL_NOTES + OTHER_NOTES];
        size_t n = 0;
        if (entry->pinned) /* U+00B7 MIDDLE DOT, in UTF-8. */
            snprintf(tested, sizeof tested, "pinned \xc2\xb7 tested on the project's phone");
        else if (entry->formerly) {
            json_object *range = NULL;
            const char *first = NULL, *last = NULL;
            if (json_object_object_get_ex(entry->formerly, "project_versions", &range) &&
                json_object_is_type(range, json_type_object)) {
                first = tm_json_optional_string(range, "first");
                last = tm_json_optional_string(range, "last");
            }
            if (first && last && tm_version_valid(first) && tm_version_valid(last) &&
                strcmp(first, last))
                snprintf(tested, sizeof tested, "device-tested with Termux Muscle %s to %s", first,
                         last);
            else if (first && last && tm_version_valid(first) && tm_version_valid(last))
                snprintf(tested, sizeof tested, "device-tested with Termux Muscle %s", first);
            else
                snprintf(tested, sizeof tested, "device-tested with an earlier Termux Muscle");
        }
        for (size_t c = 0; c < CHANNEL_NOTES; c++)
            for (size_t k = 0; k < json_object_array_length(entry->tags); k++)
                if (!strcmp(json_object_get_string(json_object_array_get_idx(entry->tags, k)),
                            channels[c])) {
                    parts[n++] = channels[c];
                    break;
                }
        if (tested[0])
            parts[n++] = tested;
        if (entry->unchecked)
            parts[n++] = "installed without the signature check";
        if (entry->deprecated)
            parts[n++] = "deprecated by Anthropic";
        if (!entry->in_registry)
            parts[n++] = "no longer published";
        for (size_t k = 0; k < n && used < sizeof notes; k++)
            used += (size_t)snprintf(notes + used, sizeof notes - used, "%s%s", k ? ", " : "",
                                     parts[k]);
        const char *device = entry->active ? "active" : entry->retained ? "kept for rollback" : "";
        if (notes[0])
            printf("%-10s %-11s %-18s %s\n", entry->version,
                   entry->released[0] ? entry->released : "-", device, notes);
        else if (device[0])
            printf("%-10s %-11s %s\n", entry->version, entry->released[0] ? entry->released : "-",
                   device);
        else
            printf("%-10s %s\n", entry->version, entry->released[0] ? entry->released : "-");
    }
    if (json) {
        json_object *result = json_object_new_object();
        add_string(result, "schema", "termux-muscle.available.v1");
        add_string(result, "package", PACKAGE);
        add_string(result, "pinned", pinned);
        json_object_object_add(result, "active", active ? json_object_new_string(active) : NULL);
        json_object_object_add(result, "pin_history",
                               history ? json_object_get(history) : json_object_new_array());
        json_object_object_add(result, "total", json_object_new_int64((int64_t)registry_count));
        json_object_object_add(result, "complete",
                               json_object_new_boolean(shown == registry_count));
        json_object_object_add(result, "releases", releases);
        tm_json_print(result);
        json_object_put(result);
    } else {
        json_object_put(releases);
        if (shown < registry_count)
            printf("\nShowing %zu of %zu releases; add --all to list every one.\n", shown,
                   registry_count);
        /* Two lines; versions --help explains the checks, channels and pins. */
        puts("\ntermux-muscle update installs the newest; --claude-version X.Y.Z picks one.\n"
             "Every release is checked before use; see termux-muscle versions --help.");
    }
    for (size_t i = 0; i < count; i++)
        json_object_put(list[i].tags);
    free(list);
    if (state)
        json_object_put(state);
    free(active_policy);
    json_object_put(owned);
    json_object_put(metadata);
    json_object_put(manifest);
}
/* The cache names each source archive by its digest, so a receipt's recorded
 * digests say which archives can rebuild that release offline. Returns false
 * when a receipt does not record them; the caller then removes nothing. */
static bool keep_sources(json_object *keep, const char *path) {
    json_object *receipt = tm_json_read(path), *claude, *musl;
    bool known = false;
    if (json_object_object_get_ex(receipt, "claude", &claude) &&
        json_object_is_type(claude, json_type_object) &&
        json_object_object_get_ex(receipt, "musl", &musl) &&
        json_object_is_type(musl, json_type_object)) {
        const char *integrity = tm_json_optional_string(claude, "integrity"),
                   *archive = tm_json_optional_string(musl, "sha256");
        unsigned char bytes[TM_SHA512_BASE64_DECODED_BYTES];
        /* 86 base64 characters and two of padding: TM_SHA512_BASE64_CHARS. */
        _Static_assert(TM_SHA512_BASE64_CHARS - TM_SHA512_BASE64_PADDING == 86,
                       "the retention pattern spells out the SHA-512 base64 length");
        if (integrity && matches(integrity, "^sha512-[A-Za-z0-9+/]{86}==$") && archive &&
            tm_hex_valid(archive, TM_SHA256_HEX_CHARS) &&
            EVP_DecodeBlock(bytes, (const unsigned char *)integrity + TM_SRI_PREFIX_CHARS,
                            TM_SHA512_BASE64_CHARS) == TM_SHA512_BASE64_DECODED_BYTES) {
            char key[CACHE_KEY_BYTES] = TM_SRI_SHA512_PREFIX;
            for (size_t i = 0; i < SHA512_DIGEST_LENGTH; i++)
                snprintf(key + TM_SRI_PREFIX_CHARS + i * 2, 3, "%02x", bytes[i]);
            strcat(key, CACHE_SUFFIX);
            json_object_object_add(keep, key, json_object_new_boolean(true));
            snprintf(key, sizeof key, "sha256-%s" CACHE_SUFFIX, archive);
            json_object_object_add(keep, key, json_object_new_boolean(true));
            known = true;
        }
    }
    json_object_put(receipt);
    return known;
}
/* Every installed version once left its source archive in the cache for good.
 * Keep the archives of the project pin and of each retained release, so those
 * still rebuild offline, and remove the rest. Links, foreign files and
 * anything not named like a cache entry are never touched. */
static void prune_cache(const char *root_argument, const char *manifest, bool dry_run) {
    char *root = tm_store_root(root_argument);
    tm_store_require_lock(root);
    json_object *keep = json_object_new_object(), *state = tm_store_state(root),
                *removed = json_object_new_array();
    bool complete = keep_sources(keep, manifest);
    json_object *history = tm_json_field(state, "history", json_type_array);
    for (size_t i = 0; complete && i < json_object_array_length(history); i++) {
        char *release = tm_store_release(
                 root, json_object_get_string(json_object_array_get_idx(history, i))),
             *receipt = tm_path(release, "payload.json");
        complete = keep_sources(keep, receipt);
        free(receipt);
        free(release);
    }
    char *cache = tm_path(root, "cache");
    int fd = complete ? open(cache, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) : -1;
    DIR *dir = fd >= 0 ? fdopendir(fd) : NULL;
    int64_t bytes = 0;
    struct dirent *entry;
    while (dir && (entry = readdir(dir))) {
        struct stat st;
        if (!matches(entry->d_name, "^sha(256|512)-[0-9a-f]+\\.archive$") ||
            json_object_object_get_ex(keep, entry->d_name, NULL) ||
            fstatat(fd, entry->d_name, &st, AT_SYMLINK_NOFOLLOW) || !S_ISREG(st.st_mode) ||
            st.st_uid != getuid())
            continue;
        if (!dry_run && unlinkat(fd, entry->d_name, 0))
            tm_die("cleanup_failed", "Cannot remove an unused source archive.");
        json_object_array_add(removed, json_object_new_string(entry->d_name));
        bytes += (int64_t)st.st_size;
    }
    if (dir)
        closedir(dir);
    else if (fd >= 0)
        close(fd);
    if (json_object_array_length(removed))
        fprintf(stderr, "%s %zu unused source archive(s), %lld MiB.\n",
                dry_run ? "Would remove" : "Removed", json_object_array_length(removed),
                (long long)(bytes / (1024 * 1024)));
    json_object *result = json_object_new_object();
    json_object_object_add(result, "complete", json_object_new_boolean(complete));
    json_object_object_add(result, "count",
                           json_object_new_int64((int64_t)json_object_array_length(removed)));
    json_object_object_add(result, "bytes", json_object_new_int64(bytes));
    json_object_object_add(result, "removed", removed);
    tm_json_print(result);
    json_object_put(result);
    json_object_put(keep);
    json_object_put(state);
    free(cache);
    free(root);
}
/* acquire-plan MANIFEST SELECTOR POLICY [METADATA [SIGNED_MANIFEST SIGNATURE]]:
 * the plan alone, with registry metadata, or with Anthropic's signature too. */
enum plan_argument {
    PLAN_MANIFEST = 1,
    PLAN_SELECTOR,
    PLAN_POLICY,
    PLAN_METADATA,
    PLAN_SIGNED_MANIFEST,
    PLAN_SIGNATURE,
    PLAN_WITHOUT_METADATA = PLAN_METADATA,
    PLAN_WITH_METADATA = PLAN_SIGNED_MANIFEST,
    PLAN_WITH_SIGNATURE = PLAN_SIGNATURE + 1
};
int tm_acquire_main(int argc, char **argv) {
    if (!strcmp(argv[0], "acquire-plan") &&
        (argc == PLAN_WITHOUT_METADATA || argc == PLAN_WITH_METADATA ||
         argc == PLAN_WITH_SIGNATURE)) {
        bool metadata = argc >= PLAN_WITH_METADATA, signature = argc == PLAN_WITH_SIGNATURE;
        json_object *plan = make_plan(argv[PLAN_MANIFEST], argv[PLAN_SELECTOR], argv[PLAN_POLICY],
                                      metadata ? argv[PLAN_METADATA] : NULL,
                                      signature ? argv[PLAN_SIGNED_MANIFEST] : NULL,
                                      signature ? argv[PLAN_SIGNATURE] : NULL);
        tm_json_print(plan);
        json_object_put(plan);
        return 0;
    }
    /* The channel pointer only names a version. Nothing is installed on its
     * word alone: the named version still needs Anthropic's signature. */
    if (!strcmp(argv[0], "acquire-channel") && argc == 2) {
        if (strcmp(argv[1], "latest") && strcmp(argv[1], "stable"))
            tm_die("invalid_channel", "Choose the latest or stable release channel.");
        printf(RELEASES "%s\n", argv[1]);
        return 0;
    }
    /* Choose how a planned release will run. The plan otherwise keeps the
     * backend of the manifest or receipt it was made from. */
    if (!strcmp(argv[0], "acquire-backend") && argc == 3) {
        const char *backend = !strcmp(argv[2], "native")  ? TM_BACKEND_NATIVE
                              : !strcmp(argv[2], "proot") ? TM_BACKEND_PROOT
                                                          : NULL;
        if (!backend)
            tm_die("invalid_backend", "Unknown runtime backend; choose native or proot.");
        json_object *input = tm_json_read(argv[1]);
        json_object_object_add(input, "backend", json_object_new_string(backend));
        json_object *plan = ready_plan(input);
        tm_json_print(plan);
        json_object_put(plan);
        json_object_put(input);
        return 0;
    }
    if (!strcmp(argv[0], "acquire-prune") && (argc == 3 || argc == 4)) {
        if (argc == 4 && strcmp(argv[3], "--dry-run"))
            tm_die("invalid_arguments", "Unknown cache cleanup argument.");
        prune_cache(argv[1], argv[2], argc == 4);
        return 0;
    }
    if (!strcmp(argv[0], "acquire-available") && argc == 6) {
        list_available(argv[1], argv[2], argv[3], argv[4], argv[5]);
        return 0;
    }
    if (!strcmp(argv[0], "acquire-field") && argc == 3) {
        print_field(argv[1], argv[2]);
        return 0;
    }
    if (!strcmp(argv[0], "acquire-elf") && argc == 3) {
        if (strcmp(argv[2], "binary") && strcmp(argv[2], "loader"))
            tm_die("invalid_arguments", "Choose binary or loader ELF validation.");
        json_object *elf = inspect_elf(argv[1], !strcmp(argv[2], "loader"));
        tm_json_print(elf);
        json_object_put(elf);
        return 0;
    }
    if (!strcmp(argv[0], "acquire-verify") && argc == 4) {
        json_object *input = tm_json_read(argv[1]), *plan = ready_plan(input);
        close(verify_archive(plan, argv[2], argv[3]));
        json_object_put(plan);
        json_object_put(input);
        return 0;
    }
    if (!strcmp(argv[0], "acquire-extract") && argc == 5) {
        json_object *input = tm_json_read(argv[1]), *plan = ready_plan(input);
        extract_payload(plan, argv[2], argv[3], argv[4]);
        json_object_put(plan);
        json_object_put(input);
        return 0;
    }
    tm_die("invalid_arguments", "Invalid acquisition helper command or argument count.");
}
