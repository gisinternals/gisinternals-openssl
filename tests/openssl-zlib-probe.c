#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdio.h>
#include <string.h>
#include <openssl/comp.h>

#if !defined(_MT) || !defined(_DLL) || !defined(NDEBUG) || defined(_DEBUG)
#error The OpenSSL consumer requires Release /MD.
#endif
#if (PROBE_BITS == 32 && !defined(_M_IX86)) || (PROBE_BITS == 64 && !defined(_M_X64))
#error Initialize the MSVC tools for the requested target.
#endif

/* Emit one UTF-8 line per loaded module, independent of the console code page. */
static int print_module(const wchar_t *name)
{
    static wchar_t path[32768];
    static char utf8[3 * ARRAYSIZE(path)];
    HMODULE module = GetModuleHandleW(name);
    DWORD length = module ? GetModuleFileNameW(module, path, ARRAYSIZE(path)) : 0;
    int bytes;

    if (!length || length >= ARRAYSIZE(path))
        return 0;
    bytes = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, path, (int)length,
                                utf8, (int)sizeof(utf8), NULL, NULL);
    return bytes > 0 && fwrite(utf8, 1, (size_t)bytes, stdout) == (size_t)bytes &&
           putchar('\n') != EOF;
}

int wmain(int argc, wchar_t **argv)
{
    unsigned char input[] = "GISInternals OpenSSL compression\0with binary data";
    unsigned char compressed[256];
    unsigned char restored[sizeof(input)];
    COMP_METHOD *method = COMP_zlib_oneshot();
    COMP_CTX *ctx = method ? COMP_CTX_new(method) : NULL;
    int size, length;

    if (!ctx) {
        fputs("OpenSSL zlib one-shot compression is unavailable.\n", stderr);
        return 1;
    }
    size = COMP_compress_block(ctx, compressed, (int)sizeof(compressed), input, (int)sizeof(input));
    length = size > 0 && size <= (int)sizeof(compressed)
        ? COMP_expand_block(ctx, restored, (int)sizeof(restored), compressed, size) : -1;
    COMP_CTX_free(ctx);
    if (length != (int)sizeof(input) || memcmp(input, restored, sizeof(input)) != 0) {
        fputs("OpenSSL compression round trip failed.\n", stderr);
        return 1;
    }
    if (argc != 2 || !print_module(argv[1]) || !print_module(L"libz.dll")) {
        fputs("Could not identify the loaded libcrypto and zlib modules.\n", stderr);
        return 1;
    }
    return 0;
}
