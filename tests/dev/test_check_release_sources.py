# SPDX-License-Identifier: MPL-2.0
"""Regression tests for scripts/check_release_sources.py, with no network."""

import base64
import contextlib
import hashlib
import importlib.util
import io
import json
import pathlib
import tarfile
import tempfile
import unittest
import urllib.error

ROOT = pathlib.Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location('check_release_sources',
                                              ROOT / 'scripts/check_release_sources.py')
checker = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(checker)

PACKAGE_URL = 'https://registry.npmjs.org/@anthropic-ai/claude-code-linux-arm64-musl/-/fixture.tgz'
MUSL_URL = 'https://dl-cdn.alpinelinux.org/alpine/v3.24/releases/aarch64/fixture.tar.gz'
REMOVED_MUSL_URL = 'https://dl-cdn.alpinelinux.org/alpine/v3.24/main/aarch64/musl-1.2.6-r2.apk'


def package(executable=b'fixture executable', name='package/claude'):
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode='w:gz') as archive:
        info = tarfile.TarInfo(name)
        info.size = len(executable)
        archive.addfile(info, io.BytesIO(executable))
    return buffer.getvalue()


class Response(io.BytesIO):
    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()


def opener(served):
    """Serve the given bytes for each URL; anything else is a 404, as Alpine returns."""
    def open_url(request, timeout):
        assert timeout == checker.CONNECT_AND_READ_TIMEOUT_SECONDS
        url = request.full_url
        if url not in served:
            raise urllib.error.HTTPError(url, 404, 'Not Found', {}, io.BytesIO())
        return Response(served[url])
    return open_url


def manifest(tarball, musl):
    return {
        'project_version': '9.9.9',
        'claude': {
            'version': '2.1.999', 'tarball': PACKAGE_URL,
            'integrity': 'sha512-' + base64.b64encode(hashlib.sha512(tarball).digest()).decode(),
            'binary_sha256': hashlib.sha256(b'fixture executable').hexdigest(),
        },
        'musl': {'version': '1.2.6-r3', 'url': MUSL_URL, 'sha256': hashlib.sha256(musl).hexdigest()},
    }


class SourceCheckTest(unittest.TestCase):
    def setUp(self):
        self.tarball, self.musl = package(), b'fixture musl archive'
        self.served = {PACKAGE_URL: self.tarball, MUSL_URL: self.musl}

    def run_main(self, data, *extra):
        with tempfile.TemporaryDirectory() as work:
            path = pathlib.Path(work, 'compatibility.json')
            path.write_text(json.dumps(data))
            report = pathlib.Path(work, 'report.md')
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                status = checker.main([str(path), '--report', str(report), *extra], opener(self.served))
            if status != 2:
                self.assertEqual(out.getvalue(), report.read_text())
            return status, out.getvalue()

    def test_healthy_sources_pass(self):
        status, text = self.run_main(manifest(self.tarball, self.musl))
        self.assertEqual(status, 0)
        self.assertTrue(text.startswith('Termux Muscle 9.9.9: every pinned download matches.'))
        self.assertEqual(text.count('- PASS '), 2)

    def test_removed_musl_address_fails(self):
        status, text = self.run_main(manifest(self.tarball, self.musl), '--musl-url', REMOVED_MUSL_URL)
        self.assertEqual(status, 1)
        self.assertIn(f'- FAIL musl 1.2.6-r3 source: {REMOVED_MUSL_URL}: HTTP 404 Not Found', text)
        self.assertIn('Test run: the musl address was replaced', text)
        self.assertIn('- PASS Claude Code 2.1.999 package', text)

    def test_changed_files_fail(self):
        self.served[MUSL_URL] = b'rebuilt archive'
        self.served[PACKAGE_URL] = package(b'another executable')
        status, text = self.run_main(manifest(self.tarball, self.musl))
        self.assertEqual(status, 1)
        self.assertIn('FAIL Claude Code 2.1.999 package', text)
        self.assertIn('integrity sha512-', text)
        self.assertIn('FAIL musl 1.2.6-r3 source', text)

    def test_package_executable_is_checked(self):
        # Same integrity (the manifest pins this tarball) but the wrong executable digest.
        data = manifest(self.tarball, self.musl)
        data['claude']['binary_sha256'] = '0' * 64
        status, text = self.run_main(data)
        self.assertEqual(status, 1)
        self.assertIn('package/claude SHA-256', text)
        self.served[PACKAGE_URL] = package(name='package/other')
        status, text = self.run_main(manifest(self.served[PACKAGE_URL], self.musl))
        self.assertEqual(status, 1)
        self.assertIn('the package has no package/claude', text)

    def test_only_https_and_bounded(self):
        data = manifest(self.tarball, self.musl)
        data['musl']['url'] = 'http://dl-cdn.alpinelinux.org/plain'
        status, text = self.run_main(data)
        self.assertEqual(status, 1)
        self.assertIn('not an HTTPS address', text)
        self.assertEqual(checker.DOWNLOAD_MAX_BYTES, 512 * 1024 * 1024)

    def test_bad_manifest_is_a_usage_error(self):
        status, _ = self.run_main({'claude': {}})
        self.assertEqual(status, 2)


if __name__ == '__main__':
    unittest.main()
