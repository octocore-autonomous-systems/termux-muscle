#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Check that the downloads a published release depends on are still served unchanged.

A release's compatibility.json pins the Claude Code package from npm (its SHA-512
integrity, and the SHA-256 of the `claude` executable inside it) and the Alpine
archive musl comes from (its SHA-256). A phone that already has them cached never
downloads them again, so nothing else notices when a source disappears or changes.

    check_release_sources.py MANIFEST [--musl-url URL] [--report FILE]

Each source is downloaded and its digest compared with the manifest. The report says
what was checked and what failed. The exit status is 0 when every source matches, 1
when one does not, and 2 for a usage or manifest error. Only HTTPS is fetched. It
reads only: no release, pin or installation changes, and no model request is made.
--musl-url replaces the musl address, keeping its pinned digest, to test the alert.
"""

import argparse
import base64
import hashlib
import io
import json
import pathlib
import sys
import tarfile
import urllib.error
import urllib.request

# Limits for one download: the package is about 160 MB and the Alpine archive about
# 4 MB today (2026-12-15); 512 MiB leaves room for growth without filling a runner's disk.
DOWNLOAD_MAX_BYTES = 512 * 1024 * 1024
CONNECT_AND_READ_TIMEOUT_SECONDS = 60
CHUNK_BYTES = 1024 * 1024
PACKAGE_EXECUTABLE = 'package/claude'
USER_AGENT = 'termux-muscle-release-source-check'


class SourceError(Exception):
    """A source that could not be downloaded or did not match."""


def fetch(url, opener=urllib.request.urlopen):
    if not url.startswith('https://'):
        raise SourceError(f'not an HTTPS address: {url}')
    request = urllib.request.Request(url, headers={'User-Agent': USER_AGENT})
    try:
        with opener(request, timeout=CONNECT_AND_READ_TIMEOUT_SECONDS) as response:
            data = bytearray()
            while chunk := response.read(CHUNK_BYTES):
                data += chunk
                if len(data) > DOWNLOAD_MAX_BYTES:
                    raise SourceError(f'larger than {DOWNLOAD_MAX_BYTES} bytes')
            return bytes(data)
    except urllib.error.HTTPError as error:
        error.close()
        raise SourceError(f'HTTP {error.code} {error.reason}') from None
    except (urllib.error.URLError, OSError) as error:
        raise SourceError(f'download failed: {getattr(error, "reason", error)}') from None


def sri_sha512(data):
    return 'sha512-' + base64.b64encode(hashlib.sha512(data).digest()).decode()


def package_executable_sha256(data):
    try:
        with tarfile.open(fileobj=io.BytesIO(data), mode='r:gz') as archive:
            member = archive.getmember(PACKAGE_EXECUTABLE)
            handle = archive.extractfile(member) if member.isfile() else None
            if handle is None:
                raise SourceError(f'{PACKAGE_EXECUTABLE} is not a regular file')
            return hashlib.sha256(handle.read()).hexdigest()
    except KeyError:
        raise SourceError(f'the package has no {PACKAGE_EXECUTABLE}') from None
    except (tarfile.TarError, OSError, EOFError) as error:
        raise SourceError(f'the package is not a readable archive: {error}') from None


def sources(manifest, musl_url=None):
    try:
        claude, musl = manifest['claude'], manifest['musl']
        package = (f"Claude Code {claude['version']} package", claude['tarball'],
                   claude['integrity'], claude['binary_sha256'])
        archive = ('musl ' + musl['version'] + ' source', musl_url or musl['url'], musl['sha256'])
    except (KeyError, TypeError) as error:
        raise ValueError(f'the manifest lacks {error}') from None
    return package, archive


def check(manifest, musl_url=None, opener=urllib.request.urlopen):
    """Return (ok, report lines)."""
    (name, url, integrity, executable), (musl_name, musl_address, musl_sha256) = \
        sources(manifest, musl_url)
    lines, ok = [], True
    try:
        data = fetch(url, opener)
        got = sri_sha512(data)
        if got != integrity:
            raise SourceError(f'integrity {got}, pinned {integrity}')
        got = package_executable_sha256(data)
        if got != executable:
            raise SourceError(f'{PACKAGE_EXECUTABLE} SHA-256 {got}, pinned {executable}')
        lines.append(f'- PASS {name}: {url} ({len(data)} bytes, integrity and executable match)')
    except SourceError as error:
        ok = False
        lines.append(f'- FAIL {name}: {url}: {error}')
    try:
        data = fetch(musl_address, opener)
        got = hashlib.sha256(data).hexdigest()
        if got != musl_sha256:
            raise SourceError(f'SHA-256 {got}, pinned {musl_sha256}')
        lines.append(f'- PASS {musl_name}: {musl_address} ({len(data)} bytes, SHA-256 matches)')
    except SourceError as error:
        ok = False
        lines.append(f'- FAIL {musl_name}: {musl_address}: {error}')
    return ok, lines


def main(argv=None, opener=urllib.request.urlopen):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('manifest', type=pathlib.Path, help="a release's compatibility.json")
    parser.add_argument('--musl-url', help='check this musl address instead (tests the alert)')
    parser.add_argument('--report', type=pathlib.Path, help='also write the report here')
    args = parser.parse_args(argv)
    try:
        manifest = json.loads(args.manifest.read_text())
        ok, lines = check(manifest, args.musl_url, opener)
    except (OSError, ValueError) as error:
        print(f'check_release_sources: {error}', file=sys.stderr)
        return 2
    version = manifest.get('project_version', 'unknown')
    head = (f'Termux Muscle {version}: every pinned download matches.' if ok else
            f'Termux Muscle {version}: a pinned download is missing or changed.')
    if args.musl_url:
        head += ' (Test run: the musl address was replaced with --musl-url.)'
    text = '\n'.join([head, '', *lines]) + '\n'
    sys.stdout.write(text)
    if args.report:
        args.report.write_text(text)
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
