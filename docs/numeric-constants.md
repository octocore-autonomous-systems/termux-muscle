# Numeric constants

When reviewing a number, ask what it measures, who relies on it and what must
change with it. Name a policy limit, a unit conversion that needs explanation,
a protocol field or an otherwise opaque result. Keep the name close to the
code that owns the decision. Share a definition only where the contract is
shared. Equal values can have entirely different reasons to change.

## Choosing a representation

- Prefer existing symbols such as `PT_INTERP` or [`STDOUT_FILENO`](../src/report.c).
  Use `sizeof object` for byte sizes and `sizeof array / sizeof array[0]` for
  item counts where the actual array is visible. A pointer parameter has
  already lost that extent.
- Use a local enum for related statuses or argument positions. In
  [fake patchelf](../tests/fake_patchelf.c), `OPERATION` starts at index 1.
  `ARGUMENT_COUNT` follows `TARGET`, so the count includes the program name.
  Check it before reading any operand. The helper's `APPEND_FAILED` means 66
  only in this protocol. Other fixtures may use 66 for another failure.
- Use a macro when a size must be an integer constant expression, including
  a derived array bound at file scope. For a local runtime comparison, a
  typed constant such as `const size_t max_bytes` can express the unit and
  avoid a signedness mismatch. In C11 a const object alone does not supply
  an integer constant expression.
- In scripts, use a variable with the unit in its name for a policy such as
  a download timeout. Derive dependent limits in one place. When a literal
  comes from an external format, cite that contract beside it.

## Examples to review

**ELF program headers.** [Acquisition](../src/acquire.c) bounds `e_phnum`
at 256 and allocates space for 256 program headers. The [native reader](../src/native.c)
enforces the same ceiling. A refactor should give both checks and the array
one internal definition. A URL buffer of the same size is unrelated.

**SHA-256.** [tm_sha256](../src/common.c) checks the digest length against
32 and writes two hex digits per byte into the [declared output](../src/tm.h).
That gives 64 characters and 65 bytes with the terminator. A possible
definition using OpenSSL's digest size from `<openssl/sha.h>` is

```c
#define SHA256_HEX_CHARS (2 * SHA256_DIGEST_LENGTH)
#define SHA256_TEXT_BYTES (SHA256_HEX_CHARS + 1)
```

Use the character count for text validation and the storage size for buffers.
Keep generic digest scratch space and timestamp storage independent.

**Readability and tests.** Leave ordinary checks like `result == 0`,
one-object reads like `fread(&header, sizeof header, 1, file) != 1` and
`strlen(interpreter) + 1` for the terminating NUL readable. Names like
`ZERO` and `ONE` obscure these idioms. Keep independent expectations in
[acquisition tests](../tests/test_acquire.sh), such as exit 69 for a loader
without PT_INTERP. Explain the contract in the assertion or a nearby comment.
A boundary test should still fail if someone changes the production limit
without reviewing the contract.

## Advisory check

Run from the repository root with Git and Python 3, after staging any new C files.

```sh
python3 -B scripts/check_numeric_literals.py --base origin/main
python3 -B scripts/check_numeric_literals.py
python3 -B tests/dev/test_numeric_literals.py
```

The first command compares tracked working files with a local Git revision.
It prints a group if its occurrence count increased for that file, rule
and value. A second use can expose a previously isolated bound. The second
command prints the full inventory of hints. The third runs developer tests.
Findings go to stdout and leave a successful exit status. Tool or Git errors
can still fail. This check is optional and never runs during installation,
`make check` or release validation.

The check targets two patterns seen in review, including child exit 127
and the ELF guard and array at 256. It looks in tracked C and header files
for simple decimal returns and exit calls above 1 and repeated decimal
bounds of at least 4. A bound group requires a simple array declaration
and another declaration or comparison in the same file. It skips comparisons
on argc lines. For each hint, read all listed lines. Name a status or
derive a bound if the uses share a contract. Leave justified literals alone.
For instance, the 256-byte URL buffer in acquisition has nothing to do with
the ELF ceiling. To explain an intentional fixture result on the same line,
write `return 69; /* numeric-ok: simulate missing PT_INTERP */`. This excludes
the whole line. Keep unrelated expressions on their own lines.

This is a line-based heuristic. It cannot establish that equal values have
the same meaning. It can miss split expressions, later declarators, macros,
nondecimal values, related but different sizes, cross-file dependencies and
replacements that keep the same count. It does not scan scripts or embedded
helpers. Review those manually using the same standard.
