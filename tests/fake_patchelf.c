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

int main(int argc, char **argv) {
    if (argc != ARGUMENT_COUNT || strcmp(argv[OPERATION], "--set-interpreter"))
        return BAD_USAGE;
    const char *interpreter = argv[INTERPRETER];
    const char *target = argv[TARGET];
    FILE *file = fopen(target, "r+b");
    Elf64_Ehdr header;
    if (!file || fread(&header, sizeof header, 1, file) != 1 ||
        memcmp(header.e_ident, ELFMAG, SELFMAG))
        return BAD_INPUT;
    if (fseek(file, 0, SEEK_END))
        return APPEND_FAILED;
    long end = ftell(file);
    size_t length = strlen(interpreter) + 1;
    if (end < 0 || fwrite(interpreter, length, 1, file) != 1)
        return APPEND_FAILED;
    for (unsigned int i = 0; i < header.e_phnum; i++) {
        long position = (long)(header.e_phoff + i * sizeof(Elf64_Phdr));
        Elf64_Phdr program;
        if (fseek(file, position, SEEK_SET) || fread(&program, sizeof program, 1, file) != 1)
            return PROGRAM_HEADER_IO;
        if (program.p_type != PT_INTERP)
            continue;
        program.p_offset = (Elf64_Off)end;
        program.p_filesz = program.p_memsz = length;
        if (fseek(file, position, SEEK_SET) || fwrite(&program, sizeof program, 1, file) != 1)
            return PROGRAM_HEADER_IO;
        return fclose(file) ? CLOSE_FAILED : 0;
    }
    return NO_INTERPRETER;
}
