#ifndef _WIN32
#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif
#endif

#include "moonbit.h"
#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <fcntl.h>
#include <io.h>
#include <process.h>
#include <windows.h>
#include <sddl.h>
#ifdef _MSC_VER
#pragma comment(lib, "advapi32.lib")
#endif
#else
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#ifndef O_CLOEXEC
#define O_CLOEXEC 0
#endif
#ifndef O_NOFOLLOW
#define O_NOFOLLOW 0
#endif
#endif

#define MOONCUE_TAG_OK 0
#define MOONCUE_TAG_NOT_FOUND 1
#define MOONCUE_TAG_TOO_LARGE 2
#define MOONCUE_TAG_IO_FAILURE 3

#define MOONCUE_CHUNK_SIZE 8192

static moonbit_bytes_t make_tagged_bytes(uint8_t tag, const void *payload,
                                         size_t len) {
  if (len > (size_t)(INT32_MAX - 1)) {
    const char *msg = "payload exceeds maximum byte array size";
    size_t mlen = strlen(msg);
    moonbit_bytes_t err = moonbit_make_bytes_raw((int32_t)(1 + mlen));
    err[0] = MOONCUE_TAG_IO_FAILURE;
    memcpy(err + 1, msg, mlen);
    return err;
  }
  moonbit_bytes_t out = moonbit_make_bytes_raw((int32_t)(1 + len));
  out[0] = tag;
  if (len > 0 && payload != NULL) {
    memcpy(out + 1, payload, len);
  }
  return out;
}

static moonbit_bytes_t make_tagged_str(uint8_t tag, const char *msg) {
  return make_tagged_bytes(tag, msg, strlen(msg));
}

static moonbit_bytes_t make_errno_error(uint8_t tag, int errnum) {
  char buf[256];
#ifdef _WIN32
  if (strerror_s(buf, sizeof(buf), errnum) != 0) {
    return make_tagged_str(tag, "OS I/O error");
  }
  return make_tagged_str(tag, buf);
#else
  const char *s = strerror(errnum);
  if (s == NULL) {
    return make_tagged_str(tag, "OS I/O error");
  }
  snprintf(buf, sizeof(buf), "%s", s);
  return make_tagged_str(tag, buf);
#endif
}

#ifdef _WIN32
static wchar_t *utf8_to_wide(const uint8_t *src, int32_t len) {
  if (len <= 0) {
    return NULL;
  }
  int wlen = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                 (const char *)src, len, NULL, 0);
  if (wlen <= 0) {
    return NULL;
  }
  wchar_t *wbuf = (wchar_t *)malloc(((size_t)wlen + 1) * sizeof(wchar_t));
  if (wbuf == NULL) {
    return NULL;
  }
  if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)src, len,
                          wbuf, wlen) != wlen) {
    free(wbuf);
    return NULL;
  }
  wbuf[wlen] = L'\0';
  return wbuf;
}

static char *wide_to_utf8(const wchar_t *wsrc) {
  if (wsrc == NULL) {
    return NULL;
  }
  int ulen = WideCharToMultiByte(CP_UTF8, 0, wsrc, -1, NULL, 0, NULL, NULL);
  if (ulen <= 0) {
    return NULL;
  }
  char *buf = (char *)malloc((size_t)ulen);
  if (buf == NULL) {
    return NULL;
  }
  if (WideCharToMultiByte(CP_UTF8, 0, wsrc, -1, buf, ulen, NULL, NULL) !=
      ulen) {
    free(buf);
    return NULL;
  }
  return buf;
}

static int mooncue_win_recover_replace_failure(const wchar_t *wfull,
                                               const wchar_t *wbak,
                                               DWORD replace_err,
                                               int *backup_preserved) {
  if (backup_preserved != NULL) {
    *backup_preserved = 0;
  }
  if (wbak == NULL) {
    return 0;
  }
  DWORD bak_attr = GetFileAttributesW(wbak);
  if (bak_attr == INVALID_FILE_ATTRIBUTES) {
    DWORD bak_err = GetLastError();
    if (bak_err == ERROR_FILE_NOT_FOUND || bak_err == ERROR_PATH_NOT_FOUND) {
      return 0;
    }
    /* Backup status is unknown (e.g. ERROR_ACCESS_DENIED): do not treat as
     * absent — preserve it and report the possible recovery path.
     */
    if (backup_preserved != NULL) {
      *backup_preserved = 1;
    }
    return -1;
  }
  if (wfull == NULL) {
    if (backup_preserved != NULL) {
      *backup_preserved = 1;
    }
    return -1;
  }

  DWORD full_attr = GetFileAttributesW(wfull);
  DWORD full_err =
      (full_attr == INVALID_FILE_ATTRIBUTES) ? GetLastError() : ERROR_SUCCESS;
  int need_rollback =
      (replace_err == ERROR_UNABLE_TO_MOVE_REPLACEMENT ||
       replace_err == ERROR_UNABLE_TO_MOVE_REPLACEMENT_2 ||
       (full_attr == INVALID_FILE_ATTRIBUTES &&
        full_err == ERROR_FILE_NOT_FOUND));

  if (need_rollback) {
    if (MoveFileExW(wbak, wfull, MOVEFILE_WRITE_THROUGH)) {
      if (backup_preserved != NULL) {
        *backup_preserved = 0;
      }
      return 0;
    }
    /* Rollback failed (e.g. concurrent recreate of wfull or access denied):
     * NEVER unlink wbak so the original content remains recoverable.
     */
    if (backup_preserved != NULL) {
      *backup_preserved = 1;
    }
    return -1;
  }

  if (full_attr != INVALID_FILE_ATTRIBUTES) {
    /* ReplaceFileW failed while wfull remained in place (e.g.
     * ERROR_SHARING_VIOLATION). Do NOT unlink wbak because it was not
     * confirmed to be owned by this replacement and may belong to another
     * process.
     */
    if (backup_preserved != NULL) {
      *backup_preserved = 0;
    }
    return 0;
  }

  if (backup_preserved != NULL) {
    *backup_preserved = 1;
  }
  return -1;
}

static char *format_win_replace_error_utf8(const wchar_t *wbak,
                                           int backup_preserved) {
  const char *base = "failed to replace target file atomically";
  if (backup_preserved && wbak != NULL) {
    char *bak_utf8 = wide_to_utf8(wbak);
    if (bak_utf8 != NULL) {
      const char *prefix =
          "failed to replace target file atomically; original file preserved at ";
      size_t plen = strlen(prefix);
      size_t blen = strlen(bak_utf8);
      char *msg = (char *)malloc(plen + blen + 1);
      if (msg != NULL) {
        memcpy(msg, prefix, plen);
        memcpy(msg + plen, bak_utf8, blen);
        msg[plen + blen] = '\0';
        free(bak_utf8);
        return msg;
      }
      free(bak_utf8);
    }
    const char *fallback =
        "failed to replace target file atomically; original file preserved in backup";
    size_t flen = strlen(fallback);
    char *msg = (char *)malloc(flen + 1);
    if (msg != NULL) {
      memcpy(msg, fallback, flen + 1);
    }
    return msg;
  }
  size_t blen = strlen(base);
  char *msg = (char *)malloc(blen + 1);
  if (msg != NULL) {
    memcpy(msg, base, blen + 1);
  }
  return msg;
}

static moonbit_bytes_t make_win_replace_error(const wchar_t *wbak,
                                              int backup_preserved) {
  char *msg = format_win_replace_error_utf8(wbak, backup_preserved);
  if (msg == NULL) {
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE,
                           "failed to replace target file atomically");
  }
  moonbit_bytes_t res = make_tagged_str(MOONCUE_TAG_IO_FAILURE, msg);
  free(msg);
  return res;
}
#else
static char *utf8_to_cstr(const uint8_t *src, int32_t len) {
  if (len <= 0) {
    return NULL;
  }
  char *buf = (char *)malloc((size_t)len + 1);
  if (buf == NULL) {
    return NULL;
  }
  memcpy(buf, src, (size_t)len);
  buf[len] = '\0';
  return buf;
}
#endif

static moonbit_bytes_t read_stream_bounded(FILE *f, int32_t max_bytes) {
  if (max_bytes < 0) {
    return make_tagged_bytes(MOONCUE_TAG_TOO_LARGE, NULL, 0);
  }
  size_t max_sz = (size_t)max_bytes;
  size_t limit = max_sz + 1;
  size_t cap = 0;
  size_t total = 0;
  uint8_t *buf = NULL;
  uint8_t chunk[MOONCUE_CHUNK_SIZE];

  while (total < limit) {
    size_t want = limit - total;
    if (want > sizeof(chunk)) {
      want = sizeof(chunk);
    }
    size_t n = fread(chunk, 1, want, f);
    if (n > 0) {
      if (total + n > max_sz) {
        free(buf);
        return make_tagged_bytes(MOONCUE_TAG_TOO_LARGE, NULL, 0);
      }
      if (total + n > cap) {
        size_t new_cap = cap == 0 ? MOONCUE_CHUNK_SIZE : cap * 2;
        while (new_cap < total + n) {
          if (new_cap > max_sz / 2) {
            new_cap = max_sz;
            break;
          }
          new_cap *= 2;
        }
        if (new_cap > max_sz) {
          new_cap = max_sz;
        }
        uint8_t *nbuf = (uint8_t *)realloc(buf, new_cap);
        if (nbuf == NULL) {
          free(buf);
          return make_tagged_str(MOONCUE_TAG_IO_FAILURE, "out of memory");
        }
        buf = nbuf;
        cap = new_cap;
      }
      memcpy(buf + total, chunk, n);
      total += n;
    }
    if (n < want) {
      if (ferror(f)) {
        int err = errno;
        free(buf);
        return err != 0 ? make_errno_error(MOONCUE_TAG_IO_FAILURE, err)
                        : make_tagged_str(MOONCUE_TAG_IO_FAILURE,
                                          "stream read error");
      }
      break;
    }
  }

  moonbit_bytes_t res = make_tagged_bytes(MOONCUE_TAG_OK, buf, total);
  free(buf);
  return res;
}

void mooncue_init_stdio(void) {
#ifdef _WIN32
  (void)_setmode(_fileno(stdin), _O_BINARY);
  (void)_setmode(_fileno(stdout), _O_BINARY);
  (void)_setmode(_fileno(stderr), _O_BINARY);
#endif
}

moonbit_bytes_t mooncue_read_file(moonbit_bytes_t path_utf8,
                                  int32_t max_bytes) {
  int32_t path_len = Moonbit_array_length(path_utf8);
  if (path_len <= 0) {
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE, "empty file path");
  }
  if (memchr(path_utf8, 0, (size_t)path_len) != NULL) {
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE,
                           "path contains embedded NUL byte");
  }
  if (max_bytes < 0) {
    return make_tagged_bytes(MOONCUE_TAG_TOO_LARGE, NULL, 0);
  }

#ifdef _WIN32
  wchar_t *wpath = utf8_to_wide(path_utf8, path_len);
  if (wpath == NULL) {
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE, "invalid UTF-8 path");
  }
  DWORD attr = GetFileAttributesW(wpath);
  if (attr == INVALID_FILE_ATTRIBUTES) {
    DWORD werr = GetLastError();
    free(wpath);
    if (werr == ERROR_FILE_NOT_FOUND || werr == ERROR_PATH_NOT_FOUND) {
      return make_tagged_str(MOONCUE_TAG_NOT_FOUND, "no such file");
    }
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE, "failed to stat file");
  }
  if ((attr & FILE_ATTRIBUTE_DIRECTORY) != 0) {
    free(wpath);
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE, "path is a directory");
  }
  FILE *f = _wfopen(wpath, L"rb");
  int open_err = errno;
  free(wpath);
  if (f == NULL) {
    if (open_err == ENOENT) {
      return make_tagged_str(MOONCUE_TAG_NOT_FOUND, "no such file");
    }
    return make_errno_error(MOONCUE_TAG_IO_FAILURE, open_err);
  }
  moonbit_bytes_t res = read_stream_bounded(f, max_bytes);
  fclose(f);
  return res;
#else
  char *cpath = utf8_to_cstr(path_utf8, path_len);
  if (cpath == NULL) {
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE, "out of memory");
  }
  struct stat st;
  if (stat(cpath, &st) != 0) {
    int err = errno;
    free(cpath);
    if (err == ENOENT || err == ENOTDIR) {
      return make_tagged_str(MOONCUE_TAG_NOT_FOUND, "no such file");
    }
    return make_errno_error(MOONCUE_TAG_IO_FAILURE, err);
  }
  if (S_ISDIR(st.st_mode)) {
    free(cpath);
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE, "path is a directory");
  }
  FILE *f = fopen(cpath, "rb");
  int open_err = errno;
  free(cpath);
  if (f == NULL) {
    if (open_err == ENOENT) {
      return make_tagged_str(MOONCUE_TAG_NOT_FOUND, "no such file");
    }
    return make_errno_error(MOONCUE_TAG_IO_FAILURE, open_err);
  }
  moonbit_bytes_t res = read_stream_bounded(f, max_bytes);
  fclose(f);
  return res;
#endif
}

moonbit_bytes_t mooncue_read_stdin(int32_t max_bytes) {
  return read_stream_bounded(stdin, max_bytes);
}

static uint32_t mooncue_tmp_counter = 0;

moonbit_bytes_t mooncue_write_file_atomic(moonbit_bytes_t path_utf8,
                                          moonbit_bytes_t data) {
  int32_t path_len = Moonbit_array_length(path_utf8);
  int32_t data_len = Moonbit_array_length(data);
  if (path_len <= 0 || memchr(path_utf8, 0, (size_t)path_len) != NULL) {
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE, "invalid file path");
  }

#ifdef _WIN32
  wchar_t *wpath = utf8_to_wide(path_utf8, path_len);
  if (wpath == NULL) {
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE, "invalid file path");
  }
  DWORD full_len = GetFullPathNameW(wpath, 0, NULL, NULL);
  if (full_len == 0) {
    free(wpath);
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE, "invalid file path");
  }
  wchar_t *wfull = (wchar_t *)malloc(((size_t)full_len + 1) * sizeof(wchar_t));
  if (wfull == NULL) {
    free(wpath);
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE, "atomic file write failed");
  }
  DWORD written_full = GetFullPathNameW(wpath, full_len, wfull, NULL);
  free(wpath);
  if (written_full == 0 || written_full >= full_len) {
    free(wfull);
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE, "invalid file path");
  }

  DWORD attr = GetFileAttributesW(wfull);
  int target_exists = 0;
  if (attr != INVALID_FILE_ATTRIBUTES) {
    if ((attr & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
      free(wfull);
      return make_tagged_str(MOONCUE_TAG_IO_FAILURE,
                             "refusing to overwrite symlink");
    }
    if ((attr & FILE_ATTRIBUTE_DIRECTORY) != 0) {
      free(wfull);
      return make_tagged_str(MOONCUE_TAG_IO_FAILURE, "path is a directory");
    }
    target_exists = 1;
  } else {
    DWORD werr = GetLastError();
    if (werr != ERROR_FILE_NOT_FOUND && werr != ERROR_PATH_NOT_FOUND) {
      free(wfull);
      return make_tagged_str(MOONCUE_TAG_IO_FAILURE,
                             "atomic file write failed");
    }
  }

  size_t wlen = wcslen(wfull);
  size_t dir_len = 0;
  for (size_t i = wlen; i > 0; i--) {
    if (wfull[i - 1] == L'\\' || wfull[i - 1] == L'/') {
      dir_len = i;
      break;
    }
  }

  size_t tmp_cap = dir_len + 64;
  wchar_t *wtmp = (wchar_t *)malloc(tmp_cap * sizeof(wchar_t));
  if (wtmp == NULL) {
    free(wfull);
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE, "atomic file write failed");
  }

  PSECURITY_DESCRIPTOR heap_sd = NULL;
  PSECURITY_DESCRIPTOR sddl_sd = NULL;
  SECURITY_ATTRIBUTES sa;
  SECURITY_ATTRIBUTES *psa = NULL;
  if (target_exists) {
    DWORD sd_needed = 0;
    BOOL ok_sz = GetFileSecurityW(wfull, DACL_SECURITY_INFORMATION, NULL, 0,
                                  &sd_needed);
    if (ok_sz || GetLastError() != ERROR_INSUFFICIENT_BUFFER ||
        sd_needed == 0) {
      free(wtmp);
      free(wfull);
      return make_tagged_str(MOONCUE_TAG_IO_FAILURE,
                             "failed to create temporary file");
    }
    heap_sd = (PSECURITY_DESCRIPTOR)malloc((size_t)sd_needed);
    if (heap_sd == NULL) {
      free(wtmp);
      free(wfull);
      return make_tagged_str(MOONCUE_TAG_IO_FAILURE,
                             "atomic file write failed");
    }
    if (!GetFileSecurityW(wfull, DACL_SECURITY_INFORMATION, heap_sd, sd_needed,
                          &sd_needed)) {
      free(heap_sd);
      free(wtmp);
      free(wfull);
      return make_tagged_str(MOONCUE_TAG_IO_FAILURE,
                             "failed to create temporary file");
    }
    sa.nLength = sizeof(SECURITY_ATTRIBUTES);
    sa.lpSecurityDescriptor = heap_sd;
    sa.bInheritHandle = FALSE;
    psa = &sa;
  } else {
    if (ConvertStringSecurityDescriptorToSecurityDescriptorW(
            L"D:P(A;;FA;;;OW)", SDDL_REVISION_1, &sddl_sd, NULL)) {
      sa.nLength = sizeof(SECURITY_ATTRIBUTES);
      sa.lpSecurityDescriptor = sddl_sd;
      sa.bInheritHandle = FALSE;
      psa = &sa;
    } else {
      free(wtmp);
      free(wfull);
      return make_tagged_str(MOONCUE_TAG_IO_FAILURE,
                             "failed to create temporary file");
    }
  }

  HANDLE h = INVALID_HANDLE_VALUE;
  DWORD pid = GetCurrentProcessId();
  for (int attempt = 0; attempt < 64; attempt++) {
    uint32_t seq = ++mooncue_tmp_counter;
    if (dir_len > 0) {
      memcpy(wtmp, wfull, dir_len * sizeof(wchar_t));
    }
    swprintf(wtmp + dir_len, tmp_cap - dir_len, L".mooncue_tmp_%lu_%u",
             (unsigned long)pid, (unsigned int)seq);
    h = CreateFileW(wtmp, GENERIC_WRITE, 0, psa, CREATE_NEW,
                    FILE_ATTRIBUTE_NORMAL, NULL);
    if (h != INVALID_HANDLE_VALUE) {
      break;
    }
    if (GetLastError() != ERROR_FILE_EXISTS) {
      break;
    }
  }
  if (heap_sd != NULL) {
    free(heap_sd);
  }
  if (sddl_sd != NULL) {
    LocalFree(sddl_sd);
  }
  if (h == INVALID_HANDLE_VALUE) {
    free(wtmp);
    free(wfull);
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE,
                           "failed to create temporary file");
  }

  size_t written_total = 0;
  size_t to_write = data_len > 0 ? (size_t)data_len : 0;
  int write_ok = 1;
  while (written_total < to_write) {
    size_t rem = to_write - written_total;
    DWORD chunk = rem > (size_t)0x40000000u ? (DWORD)0x40000000u : (DWORD)rem;
    DWORD written = 0;
    if (!WriteFile(h, data + written_total, chunk, &written, NULL) ||
        written == 0) {
      write_ok = 0;
      break;
    }
    written_total += (size_t)written;
  }
  if (write_ok && !FlushFileBuffers(h)) {
    write_ok = 0;
  }
  if (!CloseHandle(h)) {
    write_ok = 0;
  }
  if (!write_ok) {
    (void)_wunlink(wtmp);
    free(wtmp);
    free(wfull);
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE,
                           "failed to write temporary file");
  }

  wchar_t *wbak = NULL;
  if (target_exists) {
    size_t bak_cap = dir_len + 64;
    wbak = (wchar_t *)malloc(bak_cap * sizeof(wchar_t));
    if (wbak == NULL) {
      (void)_wunlink(wtmp);
      free(wtmp);
      free(wfull);
      return make_tagged_str(MOONCUE_TAG_IO_FAILURE,
                             "atomic file write failed");
    }
    int bak_found = 0;
    for (int attempt = 0; attempt < 64; attempt++) {
      uint32_t seq = ++mooncue_tmp_counter;
      if (dir_len > 0) {
        memcpy(wbak, wfull, dir_len * sizeof(wchar_t));
      }
      swprintf(wbak + dir_len, bak_cap - dir_len, L".mooncue_bak_%lu_%u",
               (unsigned long)pid, (unsigned int)seq);
      DWORD bak_attr = GetFileAttributesW(wbak);
      if (bak_attr == INVALID_FILE_ATTRIBUTES &&
          GetLastError() == ERROR_FILE_NOT_FOUND) {
        bak_found = 1;
        break;
      }
    }
    if (!bak_found) {
      (void)_wunlink(wtmp);
      free(wbak);
      free(wtmp);
      free(wfull);
      return make_tagged_str(MOONCUE_TAG_IO_FAILURE,
                             "failed to replace target file atomically");
    }
  }

  BOOL replaced = FALSE;
  if (target_exists) {
    replaced = ReplaceFileW(wfull, wtmp, wbak, 0, NULL, NULL);
  } else {
    replaced = MoveFileExW(wtmp, wfull, MOVEFILE_WRITE_THROUGH);
  }
  if (!replaced) {
    DWORD err = GetLastError();
    int backup_preserved = 0;
    (void)mooncue_win_recover_replace_failure(wfull, wbak, err,
                                              &backup_preserved);
    if (GetFileAttributesW(wtmp) != INVALID_FILE_ATTRIBUTES) {
      (void)_wunlink(wtmp);
    }
    moonbit_bytes_t res = make_win_replace_error(wbak, backup_preserved);
    free(wbak);
    free(wtmp);
    free(wfull);
    return res;
  }

  if (wbak != NULL) {
    (void)_wunlink(wbak);
    free(wbak);
  }
  free(wtmp);
  free(wfull);
  return make_tagged_bytes(MOONCUE_TAG_OK, NULL, 0);
#else
  char *cpath = utf8_to_cstr(path_utf8, path_len);
  if (cpath == NULL) {
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE, "atomic file write failed");
  }

  size_t clen = strlen(cpath);
  char *dir_alloc = NULL;
  const char *dir = ".";
  const char *base = cpath;
  size_t slash_pos = (size_t)-1;
  for (size_t i = clen; i > 0; i--) {
    if (cpath[i - 1] == '/') {
      slash_pos = i - 1;
      break;
    }
  }
  if (slash_pos != (size_t)-1) {
    base = cpath + slash_pos + 1;
    if (slash_pos == 0) {
      dir = "/";
    } else {
      dir_alloc = (char *)malloc(slash_pos + 1);
      if (dir_alloc == NULL) {
        free(cpath);
        return make_tagged_str(MOONCUE_TAG_IO_FAILURE,
                               "atomic file write failed");
      }
      memcpy(dir_alloc, cpath, slash_pos);
      dir_alloc[slash_pos] = '\0';
      dir = dir_alloc;
    }
  }
  if (base[0] == '\0' || strcmp(base, ".") == 0 || strcmp(base, "..") == 0) {
    free(dir_alloc);
    free(cpath);
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE, "path is a directory");
  }

  int dirfd = open(dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
  if (dirfd < 0) {
    free(dir_alloc);
    free(cpath);
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE, "atomic file write failed");
  }

  struct stat st;
  int had_orig = 0;
  mode_t orig_mode = 0644;
  if (fstatat(dirfd, base, &st, AT_SYMLINK_NOFOLLOW) == 0) {
    if (S_ISLNK(st.st_mode)) {
      close(dirfd);
      free(dir_alloc);
      free(cpath);
      return make_tagged_str(MOONCUE_TAG_IO_FAILURE,
                             "refusing to overwrite symlink");
    }
    if (S_ISDIR(st.st_mode)) {
      close(dirfd);
      free(dir_alloc);
      free(cpath);
      return make_tagged_str(MOONCUE_TAG_IO_FAILURE, "path is a directory");
    }
    had_orig = 1;
    orig_mode = st.st_mode & 07777;
  } else if (errno != ENOENT) {
    close(dirfd);
    free(dir_alloc);
    free(cpath);
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE, "atomic file write failed");
  }

  char tmpbase[64];
  int fd = -1;
  unsigned long pid = (unsigned long)getpid();
  for (int attempt = 0; attempt < 64; attempt++) {
    uint32_t seq = ++mooncue_tmp_counter;
    snprintf(tmpbase, sizeof(tmpbase), ".mooncue_tmp_%lu_%u", pid,
             (unsigned int)seq);
    fd = openat(dirfd, tmpbase,
                O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd >= 0) {
      break;
    }
    if (errno != EEXIST) {
      break;
    }
  }
  if (fd < 0) {
    close(dirfd);
    free(dir_alloc);
    free(cpath);
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE,
                           "failed to create temporary file");
  }

  size_t written_total = 0;
  size_t to_write = data_len > 0 ? (size_t)data_len : 0;
  int write_ok = 1;
  while (written_total < to_write) {
    ssize_t n = write(fd, data + written_total, to_write - written_total);
    if (n < 0) {
      if (errno == EINTR) {
        continue;
      }
      write_ok = 0;
      break;
    }
    if (n == 0) {
      write_ok = 0;
      break;
    }
    written_total += (size_t)n;
  }
  if (write_ok && had_orig) {
    if (fchmod(fd, orig_mode) != 0) {
      write_ok = 0;
    }
  }
  if (close(fd) != 0) {
    write_ok = 0;
  }
  if (!write_ok) {
    (void)unlinkat(dirfd, tmpbase, 0);
    close(dirfd);
    free(dir_alloc);
    free(cpath);
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE,
                           "failed to write temporary file");
  }

  if (renameat(dirfd, tmpbase, dirfd, base) != 0) {
    (void)unlinkat(dirfd, tmpbase, 0);
    close(dirfd);
    free(dir_alloc);
    free(cpath);
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE,
                           "failed to replace target file atomically");
  }

  close(dirfd);
  free(dir_alloc);
  free(cpath);
  return make_tagged_bytes(MOONCUE_TAG_OK, NULL, 0);
#endif
}

static int32_t write_all_stream(FILE *f, moonbit_bytes_t data) {
  int32_t len = Moonbit_array_length(data);
  size_t total = len > 0 ? (size_t)len : 0;
  size_t written = 0;
  while (written < total) {
    size_t n = fwrite(data + written, 1, total - written, f);
    if (n == 0) {
      return -1;
    }
    written += n;
  }
  if (fflush(f) != 0 || ferror(f) != 0) {
    return -1;
  }
  return 0;
}

int32_t mooncue_write_stdout(moonbit_bytes_t data) {
  return write_all_stream(stdout, data);
}

int32_t mooncue_write_stderr(moonbit_bytes_t data) {
  return write_all_stream(stderr, data);
}

void mooncue_exit(int32_t code) {
  (void)fflush(stdout);
  (void)fflush(stderr);
  exit((int)code);
}

#ifdef _WIN32
static int win_test_write_file(const wchar_t *path, const char *content) {
  HANDLE h = CreateFileW(path, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS,
                         FILE_ATTRIBUTE_NORMAL, NULL);
  if (h == INVALID_HANDLE_VALUE) {
    return 0;
  }
  size_t len = strlen(content);
  size_t total = 0;
  int ok = 1;
  while (total < len) {
    DWORD written = 0;
    if (!WriteFile(h, content + total, (DWORD)(len - total), &written, NULL) ||
        written == 0) {
      ok = 0;
      break;
    }
    total += (size_t)written;
  }
  if (!CloseHandle(h)) {
    ok = 0;
  }
  return ok;
}

static int win_test_file_equals(const wchar_t *path, const char *expected) {
  HANDLE h = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, NULL,
                         OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
  if (h == INVALID_HANDLE_VALUE) {
    return 0;
  }
  size_t exp_len = strlen(expected);
  char buf[256];
  if (exp_len >= sizeof(buf)) {
    CloseHandle(h);
    return 0;
  }
  DWORD nread = 0;
  BOOL ok = ReadFile(h, buf, (DWORD)sizeof(buf), &nread, NULL);
  CloseHandle(h);
  if (!ok || (size_t)nread != exp_len) {
    return 0;
  }
  return memcmp(buf, expected, exp_len) == 0;
}
#endif

moonbit_bytes_t mooncue_test_win_replace_recovery(void) {
#ifndef _WIN32
  return make_tagged_str(MOONCUE_TAG_OK, "skipped on non-Windows");
#else
  wchar_t temp_root[MAX_PATH + 2];
  DWORD tlen = GetTempPathW(MAX_PATH, temp_root);
  if (tlen == 0 || tlen >= MAX_PATH) {
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE,
                           "GetTempPathW failed in recovery test");
  }
  if (temp_root[tlen - 1] != L'\\' && temp_root[tlen - 1] != L'/') {
    temp_root[tlen] = L'\\';
    temp_root[tlen + 1] = L'\0';
  }

  wchar_t test_dir[MAX_PATH + 128];
  DWORD pid = GetCurrentProcessId();
  int dir_created = 0;
  for (int attempt = 0; attempt < 64; attempt++) {
    uint32_t seq = ++mooncue_tmp_counter;
    swprintf(test_dir, sizeof(test_dir) / sizeof(test_dir[0]),
             L"%lsmooncue_win_rec_%lu_%u", temp_root, (unsigned long)pid,
             (unsigned int)seq);
    if (CreateDirectoryW(test_dir, NULL)) {
      dir_created = 1;
      break;
    }
    if (GetLastError() != ERROR_ALREADY_EXISTS) {
      break;
    }
  }
  if (!dir_created) {
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE,
                           "CreateDirectoryW failed in recovery test");
  }

  wchar_t wfull[MAX_PATH + 256];
  wchar_t wbak[MAX_PATH + 256];
  swprintf(wfull, sizeof(wfull) / sizeof(wfull[0]), L"%ls\\target.cue",
           test_dir);
  swprintf(wbak, sizeof(wbak) / sizeof(wbak[0]), L"%ls\\.mooncue_bak_test_%lu",
           test_dir, (unsigned long)pid);

  const char *fail_msg = NULL;
  char *err_b_utf8 = NULL;
  char *bak_utf8 = NULL;

  /* Case (a): ERROR_UNABLE_TO_MOVE_REPLACEMENT_2 with wfull absent and wbak
   * holding "original-v1" -> restores wfull, removes wbak, backup_preserved==0.
   */
  (void)_wunlink(wfull);
  if (!win_test_write_file(wbak, "original-v1")) {
    fail_msg = "case (a): failed to create wbak";
    goto cleanup;
  }
  {
    int backup_preserved = -1;
    int rc = mooncue_win_recover_replace_failure(
        wfull, wbak, ERROR_UNABLE_TO_MOVE_REPLACEMENT_2, &backup_preserved);
    if (rc != 0 || backup_preserved != 0) {
      fail_msg = "case (a): expected rc==0 and backup_preserved==0";
      goto cleanup;
    }
    if (GetFileAttributesW(wbak) != INVALID_FILE_ATTRIBUTES ||
        GetLastError() != ERROR_FILE_NOT_FOUND) {
      fail_msg = "case (a): expected wbak to be removed after restore";
      goto cleanup;
    }
    if (!win_test_file_equals(wfull, "original-v1")) {
      fail_msg = "case (a): expected wfull to be restored with original-v1";
      goto cleanup;
    }
    char *err_a = format_win_replace_error_utf8(wbak, backup_preserved);
    if (err_a == NULL ||
        strcmp(err_a, "failed to replace target file atomically") != 0) {
      free(err_a);
      fail_msg = "case (a): unexpected error message when backup_preserved==0";
      goto cleanup;
    }
    free(err_a);
  }
  (void)_wunlink(wfull);
  (void)_wunlink(wbak);

  /* Case (b): ERROR_UNABLE_TO_MOVE_REPLACEMENT_2 when another process
   * concurrently recreated wfull with "concurrent-v2" while wbak has
   * "original-v1" -> rollback fails, wbak is PRESERVED with "original-v1",
   * wfull stays "concurrent-v2", backup_preserved==1, and error message
   * contains wbak path.
   */
  if (!win_test_write_file(wfull, "concurrent-v2")) {
    fail_msg = "case (b): failed to create concurrent wfull";
    goto cleanup;
  }
  if (!win_test_write_file(wbak, "original-v1")) {
    fail_msg = "case (b): failed to create wbak";
    goto cleanup;
  }
  {
    int backup_preserved = -1;
    int rc = mooncue_win_recover_replace_failure(
        wfull, wbak, ERROR_UNABLE_TO_MOVE_REPLACEMENT_2, &backup_preserved);
    if (rc == 0 || backup_preserved != 1) {
      fail_msg = "case (b): expected rollback failure and backup_preserved==1";
      goto cleanup;
    }
    if (GetFileAttributesW(wbak) == INVALID_FILE_ATTRIBUTES) {
      fail_msg = "case (b): wbak was unlinked instead of preserved";
      goto cleanup;
    }
    if (!win_test_file_equals(wbak, "original-v1")) {
      fail_msg = "case (b): wbak content does not match original-v1";
      goto cleanup;
    }
    if (!win_test_file_equals(wfull, "concurrent-v2")) {
      fail_msg =
          "case (b): wfull was overwritten instead of keeping concurrent-v2";
      goto cleanup;
    }
    err_b_utf8 = format_win_replace_error_utf8(wbak, backup_preserved);
    bak_utf8 = wide_to_utf8(wbak);
    if (err_b_utf8 == NULL || bak_utf8 == NULL ||
        strstr(err_b_utf8, "original file preserved at ") == NULL ||
        strstr(err_b_utf8, bak_utf8) == NULL) {
      fail_msg = "case (b): error message missing preserved wbak path";
      goto cleanup;
    }
  }
  (void)_wunlink(wfull);
  (void)_wunlink(wbak);

  /* Case (c): Non-rollback error (ERROR_SHARING_VIOLATION) when wfull exists
   * and another process concurrently created a file at wbak -> MUST NOT delete
   * wbak; both wfull and foreign wbak stay untouched, backup_preserved==0.
   */
  if (!win_test_write_file(wfull, "original-v3") ||
      !win_test_write_file(wbak, "foreign-process-data")) {
    fail_msg = "case (c): failed to create test files";
    goto cleanup;
  }
  {
    int backup_preserved = -1;
    int rc = mooncue_win_recover_replace_failure(
        wfull, wbak, ERROR_SHARING_VIOLATION, &backup_preserved);
    if (rc != 0 || backup_preserved != 0) {
      fail_msg = "case (c): expected rc==0 and backup_preserved==0";
      goto cleanup;
    }
    if (GetFileAttributesW(wbak) == INVALID_FILE_ATTRIBUTES) {
      fail_msg = "case (c): concurrently created foreign wbak was deleted";
      goto cleanup;
    }
    if (!win_test_file_equals(wbak, "foreign-process-data")) {
      fail_msg = "case (c): foreign wbak content was modified";
      goto cleanup;
    }
    if (!win_test_file_equals(wfull, "original-v3")) {
      fail_msg = "case (c): expected wfull to stay original-v3";
      goto cleanup;
    }
  }

cleanup:
  (void)_wunlink(wfull);
  (void)_wunlink(wbak);
  (void)RemoveDirectoryW(test_dir);
  free(bak_utf8);
  if (fail_msg != NULL) {
    free(err_b_utf8);
    return make_tagged_str(MOONCUE_TAG_IO_FAILURE, fail_msg);
  }
  moonbit_bytes_t ok_res =
      make_tagged_str(MOONCUE_TAG_OK, err_b_utf8 != NULL ? err_b_utf8 : "ok");
  free(err_b_utf8);
  return ok_res;
#endif
}
