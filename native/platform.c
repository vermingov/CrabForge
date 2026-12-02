/* What Goose's os module does not offer yet: file size and modification
   time, directory listings in the file system's own order, subprocesses. */

#include <stdint.h>
#include <string.h>
#if defined(__SSE2__) || defined(_M_X64) || defined(_M_AMD64)
#include <emmintrin.h>
#define CF_SSE2 1
#endif
#include "goose.h"

#ifdef _WIN32
#include <windows.h>

int32_t cf_stat(const uint8_t *path, int64_t *size, int64_t *mtime_ns)
{
    wchar_t wide[4096];
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)path, -1, wide, 4096))
        return 0;
    WIN32_FILE_ATTRIBUTE_DATA a;
    if (!GetFileAttributesExW(wide, GetFileExInfoStandard, &a))
        return 0;
    *size = ((int64_t)a.nFileSizeHigh << 32) | a.nFileSizeLow;
    int64_t ticks = ((int64_t)a.ftLastWriteTime.dwHighDateTime << 32) | a.ftLastWriteTime.dwLowDateTime;
    *mtime_ns = (ticks - 116444736000000000LL) * 100;   /* 100 ns ticks since 1601 -> ns since 1970 */
    return 1;
}
#else
#include <sys/stat.h>

int32_t cf_stat(const uint8_t *path, int64_t *size, int64_t *mtime_ns)
{
    struct stat st;
    if (stat((const char *)path, &st) != 0 || !S_ISREG(st.st_mode))
        return 0;
    *size = (int64_t)st.st_size;
    *mtime_ns = (int64_t)st.st_mtim.tv_sec * 1000000000LL + st.st_mtim.tv_nsec;
    return 1;
}
#endif

/* One directory's entries in the order the file system gives them, the order
   .NET's Directory.EnumerateFiles walks: "d<name>\n" for a directory (or a
   link to one), "f<name>\n" for anything else. Hidden entries are left out,
   as .NET's default EnumerationOptions skips them: the hidden and system
   attributes on Windows, names starting with '.' elsewhere. A name that
   cannot be one line of UTF-8 is left out too. 0 when the directory cannot
   be read. */
#ifdef _WIN32
int32_t cf_list_dir_raw(const uint8_t *path, gs_rref out)
{
    wchar_t wide[4100];
    int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)path, -1, wide, 4096);
    if (n <= 1)
        return 0;
    n--;
    if (wide[n - 1] != L'\\' && wide[n - 1] != L'/')
        wide[n++] = L'\\';
    wide[n++] = L'*';
    wide[n] = 0;
    WIN32_FIND_DATAW e;
    HANDLE h = FindFirstFileExW(wide, FindExInfoBasic, &e, FindExSearchNameMatch, NULL, 0);
    if (h == INVALID_HANDLE_VALUE)
        return GetLastError() == ERROR_FILE_NOT_FOUND;
    do {
        const wchar_t *w = e.cFileName;
        if (w[0] == L'.' && (!w[1] || (w[1] == L'.' && !w[2])))
            continue;
        if (e.dwFileAttributes & (FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_SYSTEM))
            continue;
        char name[1024];
        int k = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, w, -1, name, sizeof name, NULL, NULL);
        if (k <= 1 || memchr(name, '\n', (size_t)k - 1))
            continue;
        gs_bld_append(out, (e.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) ? "d" : "f", 1);
        gs_bld_append(out, name, k - 1);
        gs_bld_append(out, "\n", 1);
    } while (FindNextFileW(h, &e));
    FindClose(h);
    return 1;
}
#else
#include <dirent.h>

int32_t cf_list_dir_raw(const uint8_t *path, gs_rref out)
{
    DIR *d = opendir((const char *)path);
    if (!d)
        return 0;
    size_t plen = strlen((const char *)path);
    char full[4096];
    struct dirent *e;
    while ((e = readdir(d)) != NULL) {
        const char *name = e->d_name;
        size_t nlen = strlen(name);
        if (name[0] == '.' || memchr(name, '\n', nlen))
            continue;
        int dir = e->d_type == DT_DIR;
        if (e->d_type == DT_LNK || e->d_type == DT_UNKNOWN) {
            if (plen + 1 + nlen + 1 > sizeof full)
                continue;
            memcpy(full, path, plen);
            full[plen] = '/';
            memcpy(full + plen + 1, name, nlen + 1);
            struct stat st;
            dir = stat(full, &st) == 0 && S_ISDIR(st.st_mode);
        }
        gs_bld_append(out, dir ? "d" : "f", 1);
        gs_bld_append(out, name, (int64_t)nlen);
        gs_bld_append(out, "\n", 1);
    }
    closedir(d);
    return 1;
}
#endif

int32_t cf_is_windows(void)
{
#ifdef _WIN32
    return 1;
#else
    return 0;
#endif
}

/* The user's accent colour and its shades (Settings > Personalization >
   Colors), which Avalonia's Fluent theme draws with on Windows: the seven
   0xRRGGBB entries of AccentPalette, lightest first, the accent itself 4th.
   advapi32 is loaded here, so no program has to link it. 0 when there is
   none (and off Windows). */
int32_t cf_accent_palette(uint32_t *out)
{
#ifdef _WIN32
#ifndef RRF_RT_REG_BINARY
#define RRF_RT_REG_BINARY 0x00000008
#endif
    typedef LONG (WINAPI *reg_get_value)(HKEY, LPCWSTR, LPCWSTR, DWORD, LPDWORD, PVOID, LPDWORD);
    HMODULE lib = LoadLibraryW(L"advapi32.dll");
    if (!lib)
        return 0;
    reg_get_value get = (reg_get_value)(void *)GetProcAddress(lib, "RegGetValueW");
    uint8_t p[32];
    DWORD n = sizeof p;
    int32_t ok = get && get(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Accent",
                            L"AccentPalette", RRF_RT_REG_BINARY, NULL, p, &n) == ERROR_SUCCESS && n >= 28;
    if (ok)
        for (int i = 0; i < 7; i++)
            out[i] = ((uint32_t)p[4 * i] << 16) | ((uint32_t)p[4 * i + 1] << 8) | p[4 * i + 2];
    FreeLibrary(lib);
    return ok;
#else
    (void)out;
    return 0;
#endif
}

/* Subprocesses: argv arrives as NUL-separated strings (count of them in argc),
   stdout/stderr go to out_path when given (NUL-terminated, may be empty). */

#ifdef _WIN32
static void cf_quote(wchar_t *dst, size_t cap, size_t *n, const wchar_t *arg)
{
    /* CommandLineToArgvW quoting rules. */
    size_t i = *n;
    if (i + 1 < cap) dst[i++] = L'"';
    for (const wchar_t *p = arg; *p && i + 4 < cap; p++) {
        size_t slashes = 0;
        while (*p == L'\\') { slashes++; p++; }
        if (*p == 0) { while (slashes-- && i + 2 < cap) { dst[i++] = L'\\'; dst[i++] = L'\\'; } break; }
        if (*p == L'"') { while (slashes-- && i + 2 < cap) { dst[i++] = L'\\'; dst[i++] = L'\\'; } dst[i++] = L'\\'; }
        else while (slashes-- && i + 1 < cap) dst[i++] = L'\\';
        dst[i++] = *p;
    }
    if (i + 1 < cap) dst[i++] = L'"';
    if (i + 1 < cap) dst[i++] = L' ';
    *n = i;
}

int64_t cf_spawn(const uint8_t *argv, int64_t argc, const uint8_t *out_path, int32_t hidden)
{
    static wchar_t cmd[32768];
    wchar_t arg[8192];
    size_t n = 0;
    const char *p = (const char *)argv;
    for (int64_t k = 0; k < argc; k++) {
        if (!MultiByteToWideChar(CP_UTF8, 0, p, -1, arg, 8192)) return -1;
        cf_quote(cmd, 32768, &n, arg);
        p += strlen(p) + 1;
    }
    if (n == 0) return -1;
    cmd[n - 1] = 0;
    STARTUPINFOW si = { sizeof si };
    PROCESS_INFORMATION pi;
    HANDLE out = INVALID_HANDLE_VALUE;
    if (out_path && out_path[0]) {
        wchar_t wpath[4096];
        if (!MultiByteToWideChar(CP_UTF8, 0, (const char *)out_path, -1, wpath, 4096)) return -1;
        SECURITY_ATTRIBUTES sa = { sizeof sa, NULL, TRUE };
        out = CreateFileW(wpath, GENERIC_WRITE, FILE_SHARE_READ, &sa, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
        if (out == INVALID_HANDLE_VALUE) return -1;
        si.dwFlags |= STARTF_USESTDHANDLES;
        si.hStdOutput = out;
        si.hStdError = out;
        si.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
    }
    BOOL ok = CreateProcessW(NULL, cmd, NULL, NULL, out != INVALID_HANDLE_VALUE, hidden ? CREATE_NO_WINDOW : 0, NULL, NULL, &si, &pi);
    if (out != INVALID_HANDLE_VALUE) CloseHandle(out);
    if (!ok) return -1;
    CloseHandle(pi.hThread);
    return (int64_t)(intptr_t)pi.hProcess;
}

/* Exit code; -1 while running (when not blocking); -2 on error. */
int32_t cf_wait(int64_t handle, int32_t block)
{
    HANDLE h = (HANDLE)(intptr_t)handle;
    if (WaitForSingleObject(h, block ? INFINITE : 0) == WAIT_TIMEOUT) return -1;
    DWORD code;
    if (!GetExitCodeProcess(h, &code)) return -2;
    CloseHandle(h);
    return (int32_t)code;
}

void cf_kill(int64_t handle) { TerminateProcess((HANDLE)(intptr_t)handle, 1); }

int32_t cf_exe_path(uint8_t *out, int64_t cap)
{
    wchar_t w[4096];
    DWORD n = GetModuleFileNameW(NULL, w, 4096);
    if (n == 0 || n >= 4096) return 0;
    return WideCharToMultiByte(CP_UTF8, 0, w, (int)n, (char *)out, (int)cap, NULL, NULL);
}
#else
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

int64_t cf_spawn(const uint8_t *argv, int64_t argc, const uint8_t *out_path, int32_t hidden)
{
    (void)hidden;
    char *args[256];
    if (argc <= 0 || argc > 255) return -1;
    const char *p = (const char *)argv;
    for (int64_t k = 0; k < argc; k++) { args[k] = (char *)p; p += strlen(p) + 1; }
    args[argc] = 0;
    posix_spawn_file_actions_t fa;
    posix_spawn_file_actions_init(&fa);
    if (out_path && out_path[0]) {
        posix_spawn_file_actions_addopen(&fa, 1, (const char *)out_path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
        posix_spawn_file_actions_adddup2(&fa, 1, 2);
    }
    pid_t pid;
    int rc = posix_spawnp(&pid, args[0], &fa, NULL, args, environ);
    posix_spawn_file_actions_destroy(&fa);
    return rc == 0 ? (int64_t)pid : -1;
}

int32_t cf_wait(int64_t handle, int32_t block)
{
    int status;
    pid_t r = waitpid((pid_t)handle, &status, block ? 0 : WNOHANG);
    if (r == 0) return -1;
    if (r < 0) return -2;
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    return 128 + (WIFSIGNALED(status) ? WTERMSIG(status) : 0);
}

void cf_kill(int64_t handle) { kill((pid_t)handle, SIGTERM); }

int32_t cf_exe_path(uint8_t *out, int64_t cap)
{
    ssize_t n = readlink("/proc/self/exe", (char *)out, (size_t)cap);
    return n > 0 && n < cap ? (int32_t)n : 0;
}
#endif

/* Adler-32 of n bytes at p, continuing from `adler` (1 for a new sum).
   Per 16-byte block: a gains the block's byte sum; b gains 16 a + the
   bytes weighted 16..1. With SSE2 the sums are _mm_sad_epu8 and the
   weighted sum _mm_madd_epi16; every 5552 bytes both are reduced, as zlib's
   NMAX keeps them in 32 bits there. */
uint32_t cf_adler32(uint32_t adler, const uint8_t *p, int64_t n)
{
    uint64_t a = adler & 0xffff, b = adler >> 16;
    while (n > 0) {
        int64_t chunk = n < 5552 ? n : 5552;
        n -= chunk;
#ifdef CF_SSE2
        int64_t blocks = chunk / 16;
        if (blocks > 0) {
            const __m128i zero = _mm_setzero_si128();
            const __m128i w_lo = _mm_setr_epi16(16, 15, 14, 13, 12, 11, 10, 9);
            const __m128i w_hi = _mm_setr_epi16(8, 7, 6, 5, 4, 3, 2, 1);
            __m128i vs1 = zero, vps = zero, vs2 = zero;
            for (int64_t k = 0; k < blocks; k++) {
                __m128i v = _mm_loadu_si128((const __m128i *)(p + 16 * k));
                vps = _mm_add_epi64(vps, vs1);
                vs1 = _mm_add_epi64(vs1, _mm_sad_epu8(v, zero));
                __m128i lo = _mm_unpacklo_epi8(v, zero), hi = _mm_unpackhi_epi8(v, zero);
                vs2 = _mm_add_epi32(vs2, _mm_add_epi32(_mm_madd_epi16(lo, w_lo), _mm_madd_epi16(hi, w_hi)));
            }
            uint64_t s1[2], ps[2];
            uint32_t s2[4];
            _mm_storeu_si128((__m128i *)s1, vs1);
            _mm_storeu_si128((__m128i *)ps, vps);
            _mm_storeu_si128((__m128i *)s2, vs2);
            b += 16 * (uint64_t)blocks * a + 16 * (ps[0] + ps[1]) + (uint64_t)s2[0] + s2[1] + s2[2] + s2[3];
            a += s1[0] + s1[1];
            p += 16 * blocks;
            chunk -= 16 * blocks;
        }
#endif
        while (chunk-- > 0) { a += *p++; b += a; }
        a %= 65521;
        b %= 65521;
    }
    return (uint32_t)(b << 16 | a);
}

/* The machine's physical memory in bytes; 0 when it cannot be told. */
#ifdef _WIN32
int64_t cf_physical_memory(void)
{
    MEMORYSTATUSEX s;
    s.dwLength = sizeof s;
    return GlobalMemoryStatusEx(&s) ? (int64_t)s.ullTotalPhys : 0;
}
#else
#include <unistd.h>
int64_t cf_physical_memory(void)
{
    long pages = sysconf(_SC_PHYS_PAGES);
    long size = sysconf(_SC_PAGESIZE);
    return pages > 0 && size > 0 ? (int64_t)pages * size : 0;
}
#endif
