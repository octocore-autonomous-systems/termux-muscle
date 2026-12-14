/* SPDX-License-Identifier: MPL-2.0 */
/* Stand-in for `patchelf --set-interpreter PATH FILE` in offline tests.
 * The archive fixtures are 768-byte synthetic ELF files that real patchelf
 * cannot rewrite. Like patchelf, this appends the new loader path and points
 * the PT_INTERP program header at it; nothing else in the file changes.
 * Real patchelf runs against the real executable in device acceptance. */
#define _GNU_SOURCE 1
#include <elf.h>
#include <stdio.h>
#include <string.h>

enum argument { OPERATION = 1, INTERPRETER, TARGET, ARGUMENT_COUNT };

enum failure {
    BAD_USAGE = 64,
    BAD_INPUT = 65,
    APPEND_FAILED = 66,
    PROGRAM_HEADER_IO = 67,
    CLOSE_FAILED = 68,
    NO_INTERPRETER = 69,
};

static int fail(enum failure status, const char *message) {
    fprintf(stderr, "fake patchelf: %s\n", message);
    return status;
}

int main(int argc, char **argv) {
    if (argc != ARGUMENT_COUNT || strcmp(argv[OPERATION], "--set-interpreter"))
        return fail(BAD_USAGE, "expected --set-interpreter PATH FILE");
    const char *interpreter = argv[INTERPRETER];
    const char *target = argv[TARGET];
    FILE *file = fopen(target, "r+b");
    Elf64_Ehdr header;
    if (!file)
        return fail(BAD_INPUT, "cannot open target");
    if (fread(&header, sizeof header, 1, file) != 1)
        return fail(BAD_INPUT, ferror(file) ? "cannot read ELF header" : "truncated ELF header");
    if (memcmp(header.e_ident, ELFMAG, SELFMAG))
        return fail(BAD_INPUT, "invalid ELF magic");
    if (fseek(file, 0, SEEK_END))
        return fail(APPEND_FAILED, "cannot seek to end of target");
    long end = ftell(file);
    size_t length = strlen(interpreter) + 1;
    if (end < 0 || fwrite(interpreter, length, 1, file) != 1)
        return fail(APPEND_FAILED, "cannot append interpreter");
    for (unsigned int i = 0; i < header.e_phnum; i++) {
        long position = (long)(header.e_phoff + i * sizeof(Elf64_Phdr));
        Elf64_Phdr program;
        if (fseek(file, position, SEEK_SET))
            return fail(PROGRAM_HEADER_IO, "cannot seek to program header");
        if (fread(&program, sizeof program, 1, file) != 1)
            return fail(PROGRAM_HEADER_IO,
                        ferror(file) ? "cannot read program header" : "truncated program header");
        if (program.p_type != PT_INTERP)
            continue;
        program.p_offset = (Elf64_Off)end;
        program.p_filesz = program.p_memsz = length;
        if (fseek(file, position, SEEK_SET) || fwrite(&program, sizeof program, 1, file) != 1)
            return fail(PROGRAM_HEADER_IO, "cannot update program header");
        return fclose(file) ? fail(CLOSE_FAILED, "cannot close target") : 0;
    }
    return fail(NO_INTERPRETER, "missing PT_INTERP");
}
