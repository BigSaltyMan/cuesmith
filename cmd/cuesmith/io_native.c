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
#include <dirent.h>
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

#define CUESMITH_TAG_OK 0
#define CUESMITH_TAG_NOT_FOUND 1
#define CUESMITH_TAG_TOO_LARGE 2
#define CUESMITH_TAG_IO_FAILURE 3

#define CUESMITH_CHUNK_SIZE 8192

static moonbit_bytes_t make_tagged_bytes(uint8_t tag, const void *payload,
                                         size_t len) {
  if (len > (size_t)(INT32_MAX - 1)) {
    const char *msg = "payload exceeds maximum byte array size";
    size_t mlen = strlen(msg);
    moonbit_bytes_t err = moonbit_make_bytes_raw((int32_t)(1 + mlen));
    err[0] = CUESMITH_TAG_IO_FAILURE;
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

static char *wide_to_utf8_strict(const wchar_t *wsrc, size_t *out_len) {
  if (wsrc == NULL) {
    return NULL;
  }
  int ulen = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, wsrc, -1, NULL,
                                 0, NULL, NULL);
  if (ulen <= 0) {
    return NULL;
  }
  char *buf = (char *)malloc((size_t)ulen);
  if (buf == NULL) {
    return NULL;
  }
  if (WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, wsrc, -1, buf, ulen,
                          NULL, NULL) != ulen) {
    free(buf);
    return NULL;
  }
  if (out_len != NULL) {
    *out_len = (size_t)(ulen - 1);
  }
  return buf;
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

#define CUESMITH_BACKUP_NONE 0
#define CUESMITH_BACKUP_CONFIRMED 1
#define CUESMITH_BACKUP_UNKNOWN 2

static int cuesmith_win_get_file_id(const wchar_t *path, DWORD *vol,
                                   DWORD *idx_hi, DWORD *idx_lo,
                                   DWORD *err_out) {
  HANDLE h = CreateFileW(
      path, FILE_READ_ATTRIBUTES,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
      OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, NULL);
  if (h == INVALID_HANDLE_VALUE) {
    if (err_out != NULL) {
      *err_out = GetLastError();
    }
    return 0;
  }
  BY_HANDLE_FILE_INFORMATION fi;
  BOOL ok = GetFileInformationByHandle(h, &fi);
  DWORD info_err = ok ? ERROR_SUCCESS : GetLastError();
  CloseHandle(h);
  if (!ok) {
    if (err_out != NULL) {
      *err_out = info_err;
    }
    return 0;
  }
  if (vol != NULL) {
    *vol = fi.dwVolumeSerialNumber;
  }
  if (idx_hi != NULL) {
    *idx_hi = fi.nFileIndexHigh;
  }
  if (idx_lo != NULL) {
    *idx_lo = fi.nFileIndexLow;
  }
  if (err_out != NULL) {
    *err_out = ERROR_SUCCESS;
  }
  return 1;
}

#define CUESMITH_BAK_OPEN_NOT_FOUND 0
#define CUESMITH_BAK_OPEN_VERIFIED 1
#define CUESMITH_BAK_OPEN_FOREIGN 2
#define CUESMITH_BAK_OPEN_UNKNOWN 3

static int cuesmith_win_open_verified_backup(const wchar_t *wbak,
                                            int has_orig_id, DWORD orig_vol,
                                            DWORD orig_idx_hi,
                                            DWORD orig_idx_lo,
                                            HANDLE *out_handle) {
  if (out_handle != NULL) {
    *out_handle = INVALID_HANDLE_VALUE;
  }
  if (wbak == NULL) {
    return CUESMITH_BAK_OPEN_NOT_FOUND;
  }
  if (!has_orig_id) {
    DWORD attr = GetFileAttributesW(wbak);
    if (attr == INVALID_FILE_ATTRIBUTES) {
      DWORD err = GetLastError();
      if (err == ERROR_FILE_NOT_FOUND || err == ERROR_PATH_NOT_FOUND) {
        return CUESMITH_BAK_OPEN_NOT_FOUND;
      }
    }
    return CUESMITH_BAK_OPEN_UNKNOWN;
  }

  HANDLE h = CreateFileW(
      wbak, DELETE | FILE_READ_ATTRIBUTES,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
      OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, NULL);
  if (h == INVALID_HANDLE_VALUE) {
    DWORD err = GetLastError();
    if (err == ERROR_FILE_NOT_FOUND || err == ERROR_PATH_NOT_FOUND) {
      return CUESMITH_BAK_OPEN_NOT_FOUND;
    }
    return CUESMITH_BAK_OPEN_UNKNOWN;
  }

  BY_HANDLE_FILE_INFORMATION fi;
  if (!GetFileInformationByHandle(h, &fi)) {
    CloseHandle(h);
    return CUESMITH_BAK_OPEN_UNKNOWN;
  }

  if ((fi.dwFileAttributes &
       (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY)) != 0 ||
      fi.dwVolumeSerialNumber != orig_vol ||
      fi.nFileIndexHigh != orig_idx_hi || fi.nFileIndexLow != orig_idx_lo) {
    CloseHandle(h);
    return CUESMITH_BAK_OPEN_FOREIGN;
  }

  if (out_handle != NULL) {
    *out_handle = h;
  } else {
    CloseHandle(h);
  }
  return CUESMITH_BAK_OPEN_VERIFIED;
}

static int cuesmith_win_rename_handle(HANDLE h, const wchar_t *wtarget) {
  if (h == INVALID_HANDLE_VALUE || wtarget == NULL) {
    return 0;
  }
  size_t name_len = wcslen(wtarget);
  if (name_len == 0 || name_len > 32767) {
    return 0;
  }
  size_t name_bytes = name_len * sizeof(wchar_t);
  size_t ri_size = sizeof(FILE_RENAME_INFO) + (name_len + 1) * sizeof(wchar_t);
  FILE_RENAME_INFO *ri = (FILE_RENAME_INFO *)calloc(1, ri_size);
  if (ri == NULL) {
    return 0;
  }
  ri->ReplaceIfExists = FALSE;
  ri->RootDirectory = NULL;
  ri->FileNameLength = (DWORD)name_bytes;
  memcpy(ri->FileName, wtarget, (name_len + 1) * sizeof(wchar_t));
  BOOL ok = SetFileInformationByHandle(h, FileRenameInfo, ri, (DWORD)ri_size);
  free(ri);
  return ok ? 1 : 0;
}

static int cuesmith_win_rename_handle_for_test(HANDLE h,
                                              const wchar_t *wtarget) {
  return cuesmith_win_rename_handle(h, wtarget);
}

static int cuesmith_win_delete_handle(HANDLE h) {
  if (h == INVALID_HANDLE_VALUE) {
    return 0;
  }
  FILE_DISPOSITION_INFO disp;
  memset(&disp, 0, sizeof(disp));
  disp.DeleteFile = TRUE;
  BOOL ok = SetFileInformationByHandle(h, FileDispositionInfo, &disp,
                                       (DWORD)sizeof(disp));
  return ok ? 1 : 0;
}

static int cuesmith_win_delete_verified_backup(const wchar_t *wbak,
                                              int has_orig_id, DWORD orig_vol,
                                              DWORD orig_idx_hi,
                                              DWORD orig_idx_lo) {
  HANDLE h_bak = INVALID_HANDLE_VALUE;
  int st = cuesmith_win_open_verified_backup(wbak, has_orig_id, orig_vol,
                                            orig_idx_hi, orig_idx_lo, &h_bak);
  if (st != CUESMITH_BAK_OPEN_VERIFIED || h_bak == INVALID_HANDLE_VALUE) {
    return 0;
  }
  int ok = cuesmith_win_delete_handle(h_bak);
  CloseHandle(h_bak);
  return ok;
}

static int cuesmith_win_path_matches_verified_file(const wchar_t *wbak,
                                                  DWORD orig_vol,
                                                  DWORD orig_idx_hi,
                                                  DWORD orig_idx_lo) {
  if (wbak == NULL) {
    return 0;
  }
  HANDLE h = CreateFileW(
      wbak, FILE_READ_ATTRIBUTES,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
      OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, NULL);
  if (h == INVALID_HANDLE_VALUE) {
    return 0;
  }
  BY_HANDLE_FILE_INFORMATION fi;
  BOOL ok = GetFileInformationByHandle(h, &fi);
  CloseHandle(h);
  if (!ok) {
    return 0;
  }
  if ((fi.dwFileAttributes &
       (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY)) != 0) {
    return 0;
  }
  return (fi.dwVolumeSerialNumber == orig_vol &&
          fi.nFileIndexHigh == orig_idx_hi &&
          fi.nFileIndexLow == orig_idx_lo)
             ? 1
             : 0;
}

static int cuesmith_win_recover_with_verified_handle(
    HANDLE h_bak, const wchar_t *wfull, const wchar_t *wbak, DWORD replace_err,
    DWORD orig_vol, DWORD orig_idx_hi, DWORD orig_idx_lo, int *backup_status) {
  /* h_bak is an OPEN, File-ID-VERIFIED handle to the original target file.
   * Ownership of h_bak is transferred here (always closed before returning).
   * Keep h_bak open while re-verifying wbak so the original File ID cannot be
   * recycled by the filesystem during the re-check.
   */
  if (wfull == NULL) {
    int still_at_wbak = cuesmith_win_path_matches_verified_file(
        wbak, orig_vol, orig_idx_hi, orig_idx_lo);
    CloseHandle(h_bak);
    if (backup_status != NULL) {
      *backup_status =
          still_at_wbak ? CUESMITH_BACKUP_CONFIRMED : CUESMITH_BACKUP_UNKNOWN;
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
    int renamed = cuesmith_win_rename_handle(h_bak, wfull);
    if (renamed) {
      CloseHandle(h_bak);
      if (backup_status != NULL) {
        *backup_status = CUESMITH_BACKUP_NONE;
      }
      return 0;
    }
    /* Handle-based rollback failed (e.g. concurrent recreate of wfull or
     * access denied): NEVER delete wbak so the original content remains
     * recoverable, and re-verify that wbak STILL resolves to our verified
     * File ID (non-reparse, non-directory) before reporting CONFIRMED.
     * Another process could have moved the verified backup away and/or
     * occupied wbak with a foreign file while h_bak was open.
     */
    int still_at_wbak = cuesmith_win_path_matches_verified_file(
        wbak, orig_vol, orig_idx_hi, orig_idx_lo);
    CloseHandle(h_bak);
    if (backup_status != NULL) {
      *backup_status =
          still_at_wbak ? CUESMITH_BACKUP_CONFIRMED : CUESMITH_BACKUP_UNKNOWN;
    }
    return -1;
  }

  if (full_attr != INVALID_FILE_ATTRIBUTES) {
    DWORD cur_vol = 0;
    DWORD cur_idx_hi = 0;
    DWORD cur_idx_lo = 0;
    if (cuesmith_win_get_file_id(wfull, &cur_vol, &cur_idx_hi, &cur_idx_lo,
                                NULL) &&
        cur_vol == orig_vol && cur_idx_hi == orig_idx_hi &&
        cur_idx_lo == orig_idx_lo) {
      CloseHandle(h_bak);
      if (backup_status != NULL) {
        *backup_status = CUESMITH_BACKUP_NONE;
      }
      return 0;
    }
  }
  int still_at_wbak = cuesmith_win_path_matches_verified_file(
      wbak, orig_vol, orig_idx_hi, orig_idx_lo);
  CloseHandle(h_bak);
  if (backup_status != NULL) {
    *backup_status =
        still_at_wbak ? CUESMITH_BACKUP_CONFIRMED : CUESMITH_BACKUP_UNKNOWN;
  }
  return -1;
}

static int cuesmith_win_recover_replace_failure(
    const wchar_t *wfull, const wchar_t *wbak, DWORD replace_err,
    int has_orig_id, DWORD orig_vol, DWORD orig_idx_hi, DWORD orig_idx_lo,
    int *backup_status) {
  if (backup_status != NULL) {
    *backup_status = CUESMITH_BACKUP_NONE;
  }
  if (wbak == NULL) {
    return 0;
  }

  HANDLE h_bak = INVALID_HANDLE_VALUE;
  int open_st = cuesmith_win_open_verified_backup(
      wbak, has_orig_id, orig_vol, orig_idx_hi, orig_idx_lo, &h_bak);
  if (open_st == CUESMITH_BAK_OPEN_NOT_FOUND) {
    return 0;
  }
  if (open_st == CUESMITH_BAK_OPEN_FOREIGN) {
    /* wbak is a foreign file created by another process! NEVER move it to
     * wfull, NEVER delete it, and NEVER mark CONFIRMED.
     */
    if (backup_status != NULL) {
      *backup_status = CUESMITH_BACKUP_NONE;
    }
    return -1;
  }
  if (open_st != CUESMITH_BAK_OPEN_VERIFIED || h_bak == INVALID_HANDLE_VALUE) {
    /* Backup status/ownership is unknown (has_orig_id == 0, access denied, or
     * query failure): NEVER move or delete wbak, and report UNKNOWN.
     */
    if (backup_status != NULL) {
      *backup_status = CUESMITH_BACKUP_UNKNOWN;
    }
    return -1;
  }

  return cuesmith_win_recover_with_verified_handle(
      h_bak, wfull, wbak, replace_err, orig_vol, orig_idx_hi, orig_idx_lo,
      backup_status);
}

static char *format_win_replace_error_utf8(const wchar_t *wbak,
                                           int backup_status) {
  const char *base = "failed to replace target file atomically";
  const char *prefix = NULL;
  const char *fallback = NULL;
  if (backup_status == CUESMITH_BACKUP_CONFIRMED) {
    prefix =
        "failed to replace target file atomically; original file preserved at ";
    fallback =
        "failed to replace target file atomically; original file preserved in backup";
  } else if (backup_status == CUESMITH_BACKUP_UNKNOWN) {
    prefix =
        "failed to replace target file atomically; original file may be located at ";
    fallback =
        "failed to replace target file atomically; original file may be located in backup";
  }
  if (prefix != NULL) {
    if (wbak != NULL) {
      char *bak_utf8 = wide_to_utf8(wbak);
      if (bak_utf8 != NULL) {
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
    }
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
                                              int backup_status) {
  char *msg = format_win_replace_error_utf8(wbak, backup_status);
  if (msg == NULL) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                           "failed to replace target file atomically");
  }
  moonbit_bytes_t res = make_tagged_str(CUESMITH_TAG_IO_FAILURE, msg);
  free(msg);
  return res;
}
#else
static int is_valid_utf8(const uint8_t *src, int32_t len) {
  if (src == NULL || len < 0) {
    return 0;
  }
  int32_t i = 0;
  while (i < len) {
    uint8_t b0 = src[i];
    if (b0 < 0x80) {
      i += 1;
    } else if (b0 >= 0xC2 && b0 <= 0xDF) {
      if (i + 1 >= len) {
        return 0;
      }
      uint8_t b1 = src[i + 1];
      if ((b1 & 0xC0) != 0x80) {
        return 0;
      }
      i += 2;
    } else if (b0 >= 0xE0 && b0 <= 0xEF) {
      if (i + 2 >= len) {
        return 0;
      }
      uint8_t b1 = src[i + 1];
      uint8_t b2 = src[i + 2];
      if ((b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80) {
        return 0;
      }
      if (b0 == 0xE0 && b1 < 0xA0) {
        return 0;
      }
      if (b0 == 0xED && b1 >= 0xA0) {
        return 0;
      }
      i += 3;
    } else if (b0 >= 0xF0 && b0 <= 0xF4) {
      if (i + 3 >= len) {
        return 0;
      }
      uint8_t b1 = src[i + 1];
      uint8_t b2 = src[i + 2];
      uint8_t b3 = src[i + 3];
      if ((b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 ||
          (b3 & 0xC0) != 0x80) {
        return 0;
      }
      if (b0 == 0xF0 && b1 < 0x90) {
        return 0;
      }
      if (b0 == 0xF4 && b1 > 0x8F) {
        return 0;
      }
      i += 4;
    } else {
      return 0;
    }
  }
  return 1;
}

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
    return make_tagged_bytes(CUESMITH_TAG_TOO_LARGE, NULL, 0);
  }
  size_t max_sz = (size_t)max_bytes;
  size_t limit = max_sz + 1;
  size_t cap = 0;
  size_t total = 0;
  uint8_t *buf = NULL;
  uint8_t chunk[CUESMITH_CHUNK_SIZE];

  while (total < limit) {
    size_t want = limit - total;
    if (want > sizeof(chunk)) {
      want = sizeof(chunk);
    }
    size_t n = fread(chunk, 1, want, f);
    if (n > 0) {
      if (total + n > max_sz) {
        free(buf);
        return make_tagged_bytes(CUESMITH_TAG_TOO_LARGE, NULL, 0);
      }
      if (total + n > cap) {
        size_t new_cap = cap == 0 ? CUESMITH_CHUNK_SIZE : cap * 2;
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
          return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "out of memory");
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
        return err != 0 ? make_errno_error(CUESMITH_TAG_IO_FAILURE, err)
                        : make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                                          "stream read error");
      }
      break;
    }
  }

  moonbit_bytes_t res = make_tagged_bytes(CUESMITH_TAG_OK, buf, total);
  free(buf);
  return res;
}

void cuesmith_init_stdio(void) {
#ifdef _WIN32
  (void)_setmode(_fileno(stdin), _O_BINARY);
  (void)_setmode(_fileno(stdout), _O_BINARY);
  (void)_setmode(_fileno(stderr), _O_BINARY);
#endif
}

moonbit_bytes_t cuesmith_read_file(moonbit_bytes_t path_utf8,
                                  int32_t max_bytes) {
  int32_t path_len = Moonbit_array_length(path_utf8);
  if (path_len <= 0) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "empty file path");
  }
  if (memchr(path_utf8, 0, (size_t)path_len) != NULL) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                           "path contains embedded NUL byte");
  }
  if (max_bytes < 0) {
    return make_tagged_bytes(CUESMITH_TAG_TOO_LARGE, NULL, 0);
  }

#ifdef _WIN32
  wchar_t *wpath = utf8_to_wide(path_utf8, path_len);
  if (wpath == NULL) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "invalid UTF-8 path");
  }
  DWORD attr = GetFileAttributesW(wpath);
  if (attr == INVALID_FILE_ATTRIBUTES) {
    DWORD werr = GetLastError();
    free(wpath);
    if (werr == ERROR_FILE_NOT_FOUND || werr == ERROR_PATH_NOT_FOUND) {
      return make_tagged_str(CUESMITH_TAG_NOT_FOUND, "no such file");
    }
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "failed to stat file");
  }
  if ((attr & FILE_ATTRIBUTE_DIRECTORY) != 0) {
    free(wpath);
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "path is a directory");
  }
  FILE *f = _wfopen(wpath, L"rb");
  int open_err = errno;
  free(wpath);
  if (f == NULL) {
    if (open_err == ENOENT) {
      return make_tagged_str(CUESMITH_TAG_NOT_FOUND, "no such file");
    }
    return make_errno_error(CUESMITH_TAG_IO_FAILURE, open_err);
  }
  moonbit_bytes_t res = read_stream_bounded(f, max_bytes);
  fclose(f);
  return res;
#else
  char *cpath = utf8_to_cstr(path_utf8, path_len);
  if (cpath == NULL) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "out of memory");
  }
  struct stat st;
  if (stat(cpath, &st) != 0) {
    int err = errno;
    free(cpath);
    if (err == ENOENT || err == ENOTDIR) {
      return make_tagged_str(CUESMITH_TAG_NOT_FOUND, "no such file");
    }
    return make_errno_error(CUESMITH_TAG_IO_FAILURE, err);
  }
  if (S_ISDIR(st.st_mode)) {
    free(cpath);
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "path is a directory");
  }
  FILE *f = fopen(cpath, "rb");
  int open_err = errno;
  free(cpath);
  if (f == NULL) {
    if (open_err == ENOENT) {
      return make_tagged_str(CUESMITH_TAG_NOT_FOUND, "no such file");
    }
    return make_errno_error(CUESMITH_TAG_IO_FAILURE, open_err);
  }
  moonbit_bytes_t res = read_stream_bounded(f, max_bytes);
  fclose(f);
  return res;
#endif
}

moonbit_bytes_t cuesmith_read_stdin(int32_t max_bytes) {
  return read_stream_bounded(stdin, max_bytes);
}

moonbit_bytes_t cuesmith_read_stdin_chunk(int32_t max_bytes) {
  if (max_bytes <= 0) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "invalid max_bytes");
  }
  size_t want = (size_t)max_bytes;
  if (want > 65536u) {
    want = 65536u;
  }
  uint8_t *buf = (uint8_t *)malloc(want);
  if (buf == NULL) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "out of memory");
  }
#ifdef _WIN32
  HANDLE h = GetStdHandle(STD_INPUT_HANDLE);
  if (h == NULL || h == INVALID_HANDLE_VALUE) {
    free(buf);
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "stdin handle unavailable");
  }
  DWORD nread = 0;
  BOOL ok = ReadFile(h, buf, (DWORD)want, &nread, NULL);
  if (!ok) {
    DWORD err = GetLastError();
    free(buf);
    if (err == ERROR_BROKEN_PIPE || err == ERROR_HANDLE_EOF) {
      return make_tagged_bytes(CUESMITH_TAG_OK, NULL, 0);
    }
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "stdin read error");
  }
  moonbit_bytes_t res = make_tagged_bytes(CUESMITH_TAG_OK, buf, (size_t)nread);
  free(buf);
  return res;
#else
  ssize_t n;
  do {
    n = read(STDIN_FILENO, buf, want);
  } while (n < 0 && errno == EINTR);
  if (n < 0) {
    int err = errno;
    free(buf);
    return make_errno_error(CUESMITH_TAG_IO_FAILURE, err);
  }
  if (n == 0) {
    free(buf);
    return make_tagged_bytes(CUESMITH_TAG_OK, NULL, 0);
  }
  moonbit_bytes_t res = make_tagged_bytes(CUESMITH_TAG_OK, buf, (size_t)n);
  free(buf);
  return res;
#endif
}

static uint32_t cuesmith_tmp_counter = 0;

moonbit_bytes_t cuesmith_write_file_atomic(moonbit_bytes_t path_utf8,
                                          moonbit_bytes_t data) {
  int32_t path_len = Moonbit_array_length(path_utf8);
  int32_t data_len = Moonbit_array_length(data);
  if (path_len <= 0 || memchr(path_utf8, 0, (size_t)path_len) != NULL) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "invalid file path");
  }

#ifdef _WIN32
  wchar_t *wpath = utf8_to_wide(path_utf8, path_len);
  if (wpath == NULL) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "invalid file path");
  }
  DWORD full_len = GetFullPathNameW(wpath, 0, NULL, NULL);
  if (full_len == 0) {
    free(wpath);
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "invalid file path");
  }
  wchar_t *wfull = (wchar_t *)malloc(((size_t)full_len + 1) * sizeof(wchar_t));
  if (wfull == NULL) {
    free(wpath);
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "atomic file write failed");
  }
  DWORD written_full = GetFullPathNameW(wpath, full_len, wfull, NULL);
  free(wpath);
  if (written_full == 0 || written_full >= full_len) {
    free(wfull);
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "invalid file path");
  }

  DWORD attr = GetFileAttributesW(wfull);
  int target_exists = 0;
  if (attr != INVALID_FILE_ATTRIBUTES) {
    if ((attr & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
      free(wfull);
      return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                             "refusing to overwrite symlink");
    }
    if ((attr & FILE_ATTRIBUTE_DIRECTORY) != 0) {
      free(wfull);
      return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "path is a directory");
    }
    target_exists = 1;
  } else {
    DWORD werr = GetLastError();
    if (werr != ERROR_FILE_NOT_FOUND && werr != ERROR_PATH_NOT_FOUND) {
      free(wfull);
      return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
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
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "atomic file write failed");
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
      return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                             "failed to create temporary file");
    }
    heap_sd = (PSECURITY_DESCRIPTOR)malloc((size_t)sd_needed);
    if (heap_sd == NULL) {
      free(wtmp);
      free(wfull);
      return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                             "atomic file write failed");
    }
    if (!GetFileSecurityW(wfull, DACL_SECURITY_INFORMATION, heap_sd, sd_needed,
                          &sd_needed)) {
      free(heap_sd);
      free(wtmp);
      free(wfull);
      return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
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
      return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                             "failed to create temporary file");
    }
  }

  HANDLE h = INVALID_HANDLE_VALUE;
  DWORD pid = GetCurrentProcessId();
  for (int attempt = 0; attempt < 64; attempt++) {
    uint32_t seq = ++cuesmith_tmp_counter;
    if (dir_len > 0) {
      memcpy(wtmp, wfull, dir_len * sizeof(wchar_t));
    }
    swprintf(wtmp + dir_len, tmp_cap - dir_len, L".cuesmith_tmp_%lu_%u",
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
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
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
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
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
      return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                             "atomic file write failed");
    }
    int bak_found = 0;
    for (int attempt = 0; attempt < 64; attempt++) {
      uint32_t seq = ++cuesmith_tmp_counter;
      if (dir_len > 0) {
        memcpy(wbak, wfull, dir_len * sizeof(wchar_t));
      }
      swprintf(wbak + dir_len, bak_cap - dir_len, L".cuesmith_bak_%lu_%u",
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
      return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                             "failed to replace target file atomically");
    }
  }

  int has_orig_id = 0;
  DWORD orig_vol = 0;
  DWORD orig_idx_hi = 0;
  DWORD orig_idx_lo = 0;
  if (target_exists) {
    has_orig_id = cuesmith_win_get_file_id(wfull, &orig_vol, &orig_idx_hi,
                                          &orig_idx_lo, NULL);
  }

  BOOL replaced = FALSE;
  if (target_exists) {
    replaced = ReplaceFileW(wfull, wtmp, wbak, 0, NULL, NULL);
  } else {
    replaced = MoveFileExW(wtmp, wfull, MOVEFILE_WRITE_THROUGH);
  }
  if (!replaced) {
    DWORD err = GetLastError();
    int backup_status = CUESMITH_BACKUP_NONE;
    (void)cuesmith_win_recover_replace_failure(wfull, wbak, err, has_orig_id,
                                              orig_vol, orig_idx_hi,
                                              orig_idx_lo, &backup_status);
    if (GetFileAttributesW(wtmp) != INVALID_FILE_ATTRIBUTES) {
      (void)_wunlink(wtmp);
    }
    moonbit_bytes_t res = make_win_replace_error(wbak, backup_status);
    free(wbak);
    free(wtmp);
    free(wfull);
    return res;
  }

  if (wbak != NULL) {
    (void)cuesmith_win_delete_verified_backup(wbak, has_orig_id, orig_vol,
                                             orig_idx_hi, orig_idx_lo);
    free(wbak);
  }
  free(wtmp);
  free(wfull);
  return make_tagged_bytes(CUESMITH_TAG_OK, NULL, 0);
#else
  char *cpath = utf8_to_cstr(path_utf8, path_len);
  if (cpath == NULL) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "atomic file write failed");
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
        return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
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
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "path is a directory");
  }

  int dirfd = open(dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
  if (dirfd < 0) {
    free(dir_alloc);
    free(cpath);
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "atomic file write failed");
  }

  struct stat st;
  int had_orig = 0;
  mode_t orig_mode = 0644;
  if (fstatat(dirfd, base, &st, AT_SYMLINK_NOFOLLOW) == 0) {
    if (S_ISLNK(st.st_mode)) {
      close(dirfd);
      free(dir_alloc);
      free(cpath);
      return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                             "refusing to overwrite symlink");
    }
    if (S_ISDIR(st.st_mode)) {
      close(dirfd);
      free(dir_alloc);
      free(cpath);
      return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "path is a directory");
    }
    if (!S_ISREG(st.st_mode)) {
      close(dirfd);
      free(dir_alloc);
      free(cpath);
      return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                             "refusing to overwrite non-regular file");
    }
    had_orig = 1;
    orig_mode = st.st_mode & 07777;
  } else if (errno != ENOENT) {
    close(dirfd);
    free(dir_alloc);
    free(cpath);
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "atomic file write failed");
  }

  char tmpbase[64];
  int fd = -1;
  unsigned long pid = (unsigned long)getpid();
  for (int attempt = 0; attempt < 64; attempt++) {
    uint32_t seq = ++cuesmith_tmp_counter;
    snprintf(tmpbase, sizeof(tmpbase), ".cuesmith_tmp_%lu_%u", pid,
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
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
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
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                           "failed to write temporary file");
  }

  if (renameat(dirfd, tmpbase, dirfd, base) != 0) {
    (void)unlinkat(dirfd, tmpbase, 0);
    close(dirfd);
    free(dir_alloc);
    free(cpath);
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                           "failed to replace target file atomically");
  }

  close(dirfd);
  free(dir_alloc);
  free(cpath);
  return make_tagged_bytes(CUESMITH_TAG_OK, NULL, 0);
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

int32_t cuesmith_write_stdout(moonbit_bytes_t data) {
  return write_all_stream(stdout, data);
}

int32_t cuesmith_write_stderr(moonbit_bytes_t data) {
  return write_all_stream(stderr, data);
}

void cuesmith_exit(int32_t code) {
  (void)fflush(stdout);
  (void)fflush(stderr);
  exit((int)code);
}

#define CUESMITH_MAX_DIR_BYTES (4u * 1024u * 1024u)

static int append_dir_entry(uint8_t **buf, size_t *total, size_t *cap,
                            int32_t *count, int32_t max_entries,
                            const char *name, size_t name_len) {
  if (*count >= max_entries) {
    return CUESMITH_TAG_TOO_LARGE;
  }
  size_t sep = (*count > 0) ? 1u : 0u;
  if (name_len > CUESMITH_MAX_DIR_BYTES ||
      sep + name_len > CUESMITH_MAX_DIR_BYTES - *total) {
    return CUESMITH_TAG_TOO_LARGE;
  }
  size_t need = *total + sep + name_len;
  if (need > *cap) {
    size_t new_cap = (*cap == 0) ? 1024u : *cap;
    while (new_cap < need) {
      if (new_cap >= CUESMITH_MAX_DIR_BYTES / 2u) {
        new_cap = CUESMITH_MAX_DIR_BYTES;
        break;
      }
      new_cap *= 2u;
    }
    if (new_cap < need) {
      new_cap = need;
    }
    uint8_t *nbuf = (uint8_t *)realloc(*buf, new_cap);
    if (nbuf == NULL) {
      return CUESMITH_TAG_IO_FAILURE;
    }
    *buf = nbuf;
    *cap = new_cap;
  }
  if (sep != 0u) {
    (*buf)[(*total)++] = 0;
  }
  if (name_len > 0) {
    memcpy(*buf + *total, name, name_len);
    *total += name_len;
  }
  (*count)++;
  return CUESMITH_TAG_OK;
}

#ifdef _WIN32
static moonbit_bytes_t read_win_handle_bounded(HANDLE h, int32_t max_bytes,
                                               int *read_ok_out) {
  if (read_ok_out != NULL) {
    *read_ok_out = 0;
  }
  if (max_bytes < 0) {
    return make_tagged_bytes(CUESMITH_TAG_TOO_LARGE, NULL, 0);
  }
  size_t max_sz = (size_t)max_bytes;
  size_t limit = max_sz + 1;
  size_t cap = 0;
  size_t total = 0;
  uint8_t *buf = NULL;
  uint8_t chunk[CUESMITH_CHUNK_SIZE];

  while (total < limit) {
    size_t want = limit - total;
    if (want > sizeof(chunk)) {
      want = sizeof(chunk);
    }
    DWORD nread = 0;
    if (!ReadFile(h, chunk, (DWORD)want, &nread, NULL)) {
      DWORD rerr = GetLastError();
      if (rerr == ERROR_BROKEN_PIPE) {
        break;
      }
      free(buf);
      return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "file read error");
    }
    if (nread == 0) {
      break;
    }
    if (total + (size_t)nread > max_sz) {
      free(buf);
      return make_tagged_bytes(CUESMITH_TAG_TOO_LARGE, NULL, 0);
    }
    if (total + (size_t)nread > cap) {
      size_t new_cap = cap == 0 ? CUESMITH_CHUNK_SIZE : cap * 2;
      while (new_cap < total + (size_t)nread) {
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
        return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "out of memory");
      }
      buf = nbuf;
      cap = new_cap;
    }
    memcpy(buf + total, chunk, (size_t)nread);
    total += (size_t)nread;
  }

  moonbit_bytes_t res = make_tagged_bytes(CUESMITH_TAG_OK, buf, total);
  free(buf);
  if (read_ok_out != NULL) {
    *read_ok_out = 1;
  }
  return res;
}
#endif

int32_t cuesmith_path_kind(moonbit_bytes_t path) {
  int32_t path_len = Moonbit_array_length(path);
  if (path_len <= 0 || memchr(path, 0, (size_t)path_len) != NULL) {
    return 4;
  }
#ifdef _WIN32
  wchar_t *wpath = utf8_to_wide(path, path_len);
  if (wpath == NULL) {
    return 4;
  }
  DWORD attr = GetFileAttributesW(wpath);
  DWORD werr = (attr == INVALID_FILE_ATTRIBUTES) ? GetLastError() : ERROR_SUCCESS;
  free(wpath);
  if (attr == INVALID_FILE_ATTRIBUTES) {
    if (werr == ERROR_FILE_NOT_FOUND || werr == ERROR_PATH_NOT_FOUND) {
      return 0;
    }
    return 4;
  }
  if ((attr & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DEVICE)) != 0) {
    return 3;
  }
  if ((attr & FILE_ATTRIBUTE_DIRECTORY) != 0) {
    return 2;
  }
  return 1;
#else
  if (!is_valid_utf8(path, path_len)) {
    return 4;
  }
  char *cpath = utf8_to_cstr(path, path_len);
  if (cpath == NULL) {
    return 4;
  }
  struct stat st;
  int rc = lstat(cpath, &st);
  int err = errno;
  free(cpath);
  if (rc != 0) {
    if (err == ENOENT || err == ENOTDIR) {
      return 0;
    }
    return 4;
  }
  if (S_ISLNK(st.st_mode)) {
    return 3;
  }
  if (S_ISDIR(st.st_mode)) {
    return 2;
  }
  if (S_ISREG(st.st_mode)) {
    return 1;
  }
  return 3;
#endif
}

moonbit_bytes_t cuesmith_list_dir(moonbit_bytes_t path, int32_t max_entries) {
  int32_t path_len = Moonbit_array_length(path);
  if (path_len <= 0) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "empty directory path");
  }
  if (memchr(path, 0, (size_t)path_len) != NULL) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                           "path contains embedded NUL byte");
  }
  if (max_entries <= 0) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "invalid max_entries");
  }

#ifdef _WIN32
  wchar_t *wpath = utf8_to_wide(path, path_len);
  if (wpath == NULL) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "invalid UTF-8 path");
  }
  DWORD attr = GetFileAttributesW(wpath);
  if (attr == INVALID_FILE_ATTRIBUTES) {
    DWORD werr = GetLastError();
    free(wpath);
    if (werr == ERROR_FILE_NOT_FOUND || werr == ERROR_PATH_NOT_FOUND) {
      return make_tagged_str(CUESMITH_TAG_NOT_FOUND, "no such directory");
    }
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "failed to stat directory");
  }
  if ((attr & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
    free(wpath);
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "symlink not allowed");
  }
  if ((attr & FILE_ATTRIBUTE_DIRECTORY) == 0 ||
      (attr & FILE_ATTRIBUTE_DEVICE) != 0) {
    free(wpath);
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "path is not a directory");
  }

  size_t wlen = wcslen(wpath);
  int has_sep = (wlen > 0 && (wpath[wlen - 1] == L'\\' || wpath[wlen - 1] == L'/'));
  size_t pat_len = wlen + (has_sep ? 1u : 2u);
  wchar_t *wpat = (wchar_t *)malloc((pat_len + 1u) * sizeof(wchar_t));
  if (wpat == NULL) {
    free(wpath);
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "out of memory");
  }
  memcpy(wpat, wpath, wlen * sizeof(wchar_t));
  if (has_sep) {
    wpat[wlen] = L'*';
    wpat[wlen + 1u] = L'\0';
  } else {
    wpat[wlen] = L'\\';
    wpat[wlen + 1u] = L'*';
    wpat[wlen + 2u] = L'\0';
  }
  free(wpath);

  WIN32_FIND_DATAW ffd;
  HANDLE h_find = FindFirstFileW(wpat, &ffd);
  free(wpat);
  if (h_find == INVALID_HANDLE_VALUE) {
    DWORD ferr = GetLastError();
    if (ferr == ERROR_FILE_NOT_FOUND) {
      return make_tagged_bytes(CUESMITH_TAG_OK, NULL, 0);
    }
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "failed to list directory");
  }

  uint8_t *buf = NULL;
  size_t total = 0;
  size_t cap = 0;
  int32_t count = 0;
  moonbit_bytes_t early_err = NULL;

  do {
    if (wcscmp(ffd.cFileName, L".") == 0 || wcscmp(ffd.cFileName, L"..") == 0) {
      continue;
    }
    size_t name_len = 0;
    char *utf8_name = wide_to_utf8_strict(ffd.cFileName, &name_len);
    if (utf8_name == NULL) {
      early_err = make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                                  "invalid UTF-8 directory entry");
      break;
    }
    int status = append_dir_entry(&buf, &total, &cap, &count, max_entries,
                                  utf8_name, name_len);
    free(utf8_name);
    if (status == CUESMITH_TAG_TOO_LARGE) {
      early_err = make_tagged_bytes(CUESMITH_TAG_TOO_LARGE, NULL, 0);
      break;
    }
    if (status != CUESMITH_TAG_OK) {
      early_err = make_tagged_str(CUESMITH_TAG_IO_FAILURE, "out of memory");
      break;
    }
  } while (FindNextFileW(h_find, &ffd));

  DWORD next_err = (early_err == NULL) ? GetLastError() : ERROR_NO_MORE_FILES;
  BOOL closed = FindClose(h_find);

  if (early_err != NULL) {
    free(buf);
    return early_err;
  }
  if (next_err != ERROR_NO_MORE_FILES) {
    free(buf);
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                           "failed to read directory entry");
  }
  if (!closed) {
    free(buf);
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                           "failed to close directory handle");
  }
  moonbit_bytes_t res = make_tagged_bytes(CUESMITH_TAG_OK, buf, total);
  free(buf);
  return res;
#else
  if (!is_valid_utf8(path, path_len)) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "invalid UTF-8 path");
  }
  char *cpath = utf8_to_cstr(path, path_len);
  if (cpath == NULL) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "out of memory");
  }
  int fd = open(cpath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
  int open_err = errno;
  if (fd < 0) {
    if (open_err == ELOOP) {
      free(cpath);
      return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "symlink not allowed");
    }
    if (open_err == ENOTDIR) {
      struct stat st;
      int lrc = lstat(cpath, &st);
      free(cpath);
      if (lrc == 0 && !S_ISDIR(st.st_mode)) {
        return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                               "path is not a directory");
      }
      return make_tagged_str(CUESMITH_TAG_NOT_FOUND, "no such directory");
    }
    free(cpath);
    if (open_err == ENOENT) {
      return make_tagged_str(CUESMITH_TAG_NOT_FOUND, "no such directory");
    }
    return make_errno_error(CUESMITH_TAG_IO_FAILURE, open_err);
  }
  free(cpath);

  DIR *dir = fdopendir(fd);
  if (dir == NULL) {
    int err = errno;
    close(fd);
    return make_errno_error(CUESMITH_TAG_IO_FAILURE, err);
  }

  uint8_t *buf = NULL;
  size_t total = 0;
  size_t cap = 0;
  int32_t count = 0;
  moonbit_bytes_t early_err = NULL;

  for (;;) {
    errno = 0;
    struct dirent *ent = readdir(dir);
    if (ent == NULL) {
      int rerr = errno;
      if (rerr != 0) {
        early_err = make_errno_error(CUESMITH_TAG_IO_FAILURE, rerr);
      }
      break;
    }
    if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) {
      continue;
    }
    size_t name_len = strlen(ent->d_name);
    if (name_len > (size_t)INT32_MAX ||
        !is_valid_utf8((const uint8_t *)ent->d_name, (int32_t)name_len)) {
      early_err = make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                                  "invalid UTF-8 directory entry");
      break;
    }
    int status = append_dir_entry(&buf, &total, &cap, &count, max_entries,
                                  ent->d_name, name_len);
    if (status == CUESMITH_TAG_TOO_LARGE) {
      early_err = make_tagged_bytes(CUESMITH_TAG_TOO_LARGE, NULL, 0);
      break;
    }
    if (status != CUESMITH_TAG_OK) {
      early_err = make_tagged_str(CUESMITH_TAG_IO_FAILURE, "out of memory");
      break;
    }
  }

  if (closedir(dir) != 0 && early_err == NULL) {
    int cerr = errno;
    free(buf);
    return make_errno_error(CUESMITH_TAG_IO_FAILURE, cerr);
  }
  if (early_err != NULL) {
    free(buf);
    return early_err;
  }
  moonbit_bytes_t res = make_tagged_bytes(CUESMITH_TAG_OK, buf, total);
  free(buf);
  return res;
#endif
}

moonbit_bytes_t cuesmith_getcwd(void) {
#ifdef _WIN32
  DWORD cap = GetCurrentDirectoryW(0, NULL);
  if (cap == 0) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                           "failed to get current directory");
  }
  wchar_t *wbuf = NULL;
  for (int attempt = 0; attempt < 4; attempt++) {
    wchar_t *nbuf = (wchar_t *)realloc(wbuf, (size_t)cap * sizeof(wchar_t));
    if (nbuf == NULL) {
      free(wbuf);
      return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "out of memory");
    }
    wbuf = nbuf;
    DWORD got = GetCurrentDirectoryW(cap, wbuf);
    if (got == 0) {
      free(wbuf);
      return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                             "failed to get current directory");
    }
    if (got < cap) {
      size_t ulen = 0;
      char *utf8 = wide_to_utf8_strict(wbuf, &ulen);
      free(wbuf);
      if (utf8 == NULL) {
        return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                               "invalid UTF-8 current directory");
      }
      moonbit_bytes_t res = make_tagged_bytes(CUESMITH_TAG_OK, utf8, ulen);
      free(utf8);
      return res;
    }
    cap = got;
  }
  free(wbuf);
  return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                         "failed to get current directory");
#else
  size_t cap = 4096;
  char *buf = NULL;
  while (cap <= 65536) {
    char *nbuf = (char *)realloc(buf, cap);
    if (nbuf == NULL) {
      free(buf);
      return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "out of memory");
    }
    buf = nbuf;
    if (getcwd(buf, cap) != NULL) {
      size_t len = strlen(buf);
      if (len > (size_t)INT32_MAX ||
          !is_valid_utf8((const uint8_t *)buf, (int32_t)len)) {
        free(buf);
        return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                               "invalid UTF-8 current directory");
      }
      moonbit_bytes_t res = make_tagged_bytes(CUESMITH_TAG_OK, buf, len);
      free(buf);
      return res;
    }
    int err = errno;
    if (err != ERANGE) {
      free(buf);
      return make_errno_error(CUESMITH_TAG_IO_FAILURE, err);
    }
    if (cap == 65536) {
      break;
    }
    cap *= 2;
  }
  free(buf);
  return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                         "current directory path too long");
#endif
}

moonbit_bytes_t cuesmith_read_file_nofollow(moonbit_bytes_t path,
                                            int32_t max_bytes) {
  int32_t path_len = Moonbit_array_length(path);
  if (path_len <= 0) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "empty file path");
  }
  if (memchr(path, 0, (size_t)path_len) != NULL) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                           "path contains embedded NUL byte");
  }
  if (max_bytes < 0) {
    return make_tagged_bytes(CUESMITH_TAG_TOO_LARGE, NULL, 0);
  }

#ifdef _WIN32
  wchar_t *wpath = utf8_to_wide(path, path_len);
  if (wpath == NULL) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "invalid UTF-8 path");
  }
  HANDLE h = CreateFileW(
      wpath, GENERIC_READ,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
      OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, NULL);
  DWORD open_err = (h == INVALID_HANDLE_VALUE) ? GetLastError() : ERROR_SUCCESS;
  free(wpath);
  if (h == INVALID_HANDLE_VALUE) {
    if (open_err == ERROR_FILE_NOT_FOUND || open_err == ERROR_PATH_NOT_FOUND) {
      return make_tagged_str(CUESMITH_TAG_NOT_FOUND, "no such file");
    }
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "failed to open file");
  }

  BY_HANDLE_FILE_INFORMATION fi;
  if (!GetFileInformationByHandle(h, &fi)) {
    (void)CloseHandle(h);
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "failed to stat file");
  }
  if ((fi.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
    (void)CloseHandle(h);
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "symlink not allowed");
  }
  if ((fi.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
    (void)CloseHandle(h);
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "path is a directory");
  }
  if ((fi.dwFileAttributes & FILE_ATTRIBUTE_DEVICE) != 0) {
    (void)CloseHandle(h);
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "special file not allowed");
  }

  int read_ok = 0;
  moonbit_bytes_t res = read_win_handle_bounded(h, max_bytes, &read_ok);
  BOOL closed = CloseHandle(h);
  if (read_ok && !closed) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "failed to close file");
  }
  return res;
#else
  if (!is_valid_utf8(path, path_len)) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "invalid UTF-8 path");
  }
  char *cpath = utf8_to_cstr(path, path_len);
  if (cpath == NULL) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "out of memory");
  }
  int fd = open(cpath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
  int open_err = errno;
  free(cpath);
  if (fd < 0) {
    if (open_err == ELOOP) {
      return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "symlink not allowed");
    }
    if (open_err == ENOENT || open_err == ENOTDIR) {
      return make_tagged_str(CUESMITH_TAG_NOT_FOUND, "no such file");
    }
    return make_errno_error(CUESMITH_TAG_IO_FAILURE, open_err);
  }
  struct stat st;
  if (fstat(fd, &st) != 0) {
    int err = errno;
    close(fd);
    return make_errno_error(CUESMITH_TAG_IO_FAILURE, err);
  }
  if (S_ISDIR(st.st_mode)) {
    close(fd);
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, "path is a directory");
  }
  if (!S_ISREG(st.st_mode)) {
    close(fd);
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                           "path is not a regular file");
  }
  FILE *f = fdopen(fd, "rb");
  if (f == NULL) {
    int err = errno;
    close(fd);
    return make_errno_error(CUESMITH_TAG_IO_FAILURE, err);
  }
  moonbit_bytes_t res = read_stream_bounded(f, max_bytes);
  fclose(f);
  return res;
#endif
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

moonbit_bytes_t cuesmith_test_win_replace_recovery(void) {
#ifndef _WIN32
  return make_tagged_str(CUESMITH_TAG_OK, "skipped on non-Windows");
#else
  wchar_t temp_root[MAX_PATH + 2];
  DWORD tlen = GetTempPathW(MAX_PATH, temp_root);
  if (tlen == 0 || tlen >= MAX_PATH) {
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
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
    uint32_t seq = ++cuesmith_tmp_counter;
    swprintf(test_dir, sizeof(test_dir) / sizeof(test_dir[0]),
             L"%lscuesmith_win_rec_%lu_%u", temp_root, (unsigned long)pid,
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
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE,
                           "CreateDirectoryW failed in recovery test");
  }

  wchar_t wfull[MAX_PATH + 256];
  wchar_t wbak[MAX_PATH + 256];
  wchar_t wbak_bad[MAX_PATH + 256];
  wchar_t wfull_bad[MAX_PATH + 256];
  wchar_t wbak_moved[MAX_PATH + 256];
  wchar_t wtmp_test[MAX_PATH + 256];
  swprintf(wfull, sizeof(wfull) / sizeof(wfull[0]), L"%ls\\target.cue",
           test_dir);
  swprintf(wbak, sizeof(wbak) / sizeof(wbak[0]), L"%ls\\.cuesmith_bak_test_%lu",
           test_dir, (unsigned long)pid);
  swprintf(wbak_bad, sizeof(wbak_bad) / sizeof(wbak_bad[0]),
           L"%ls\\.cuesmith_bak_test_%lu_*", test_dir, (unsigned long)pid);
  swprintf(wfull_bad, sizeof(wfull_bad) / sizeof(wfull_bad[0]),
           L"%ls\\target_bad_*", test_dir);
  swprintf(wbak_moved, sizeof(wbak_moved) / sizeof(wbak_moved[0]),
           L"%ls\\.cuesmith_bak_moved_%lu", test_dir, (unsigned long)pid);
  swprintf(wtmp_test, sizeof(wtmp_test) / sizeof(wtmp_test[0]),
           L"%ls\\.cuesmith_tmp_test_%lu", test_dir, (unsigned long)pid);

  const char *fail_msg = NULL;
  char *err_b_utf8 = NULL;
  char *err_d_utf8 = NULL;
  char *err_e_utf8 = NULL;
  char *err_g_utf8 = NULL;
  char *err_m_utf8 = NULL;
  char *bak_utf8 = NULL;
  char *bak_bad_utf8 = NULL;

  /* Case (a): ERROR_UNABLE_TO_MOVE_REPLACEMENT_2 with wfull moved to wbak
   * (same NTFS File ID) and wfull absent -> verifies File ID match, restores
   * wfull, removes wbak, backup_status==CUESMITH_BACKUP_NONE (0).
   */
  (void)_wunlink(wfull);
  (void)_wunlink(wbak);
  if (!win_test_write_file(wfull, "original-v1")) {
    fail_msg = "case (a): failed to create wfull";
    goto cleanup;
  }
  {
    DWORD vol = 0, hi = 0, lo = 0;
    if (!cuesmith_win_get_file_id(wfull, &vol, &hi, &lo, NULL)) {
      fail_msg = "case (a): failed to capture original file ID";
      goto cleanup;
    }
    if (!MoveFileExW(wfull, wbak, 0)) {
      fail_msg = "case (a): failed to move wfull to wbak";
      goto cleanup;
    }
    int backup_status = -1;
    int rc = cuesmith_win_recover_replace_failure(
        wfull, wbak, ERROR_UNABLE_TO_MOVE_REPLACEMENT_2, 1, vol, hi, lo,
        &backup_status);
    if (rc != 0 || backup_status != CUESMITH_BACKUP_NONE) {
      fail_msg = "case (a): expected rc==0 and backup_status==CUESMITH_BACKUP_NONE";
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
    char *err_a = format_win_replace_error_utf8(wbak, backup_status);
    if (err_a == NULL ||
        strcmp(err_a, "failed to replace target file atomically") != 0) {
      free(err_a);
      fail_msg = "case (a): unexpected error message when backup_status==0";
      goto cleanup;
    }
    free(err_a);
  }
  (void)_wunlink(wfull);
  (void)_wunlink(wbak);

  /* Case (b): ERROR_UNABLE_TO_MOVE_REPLACEMENT_2 when original wfull was moved
   * to wbak (same NTFS File ID) and another process concurrently recreated
   * wfull with "concurrent-v2" -> rollback fails, wbak is PRESERVED with
   * "original-v1", wfull stays "concurrent-v2",
   * backup_status==CUESMITH_BACKUP_CONFIRMED (1), and error message reports
   * "original file preserved at <wbak_utf8>".
   */
  if (!win_test_write_file(wfull, "original-v1")) {
    fail_msg = "case (b): failed to create original wfull";
    goto cleanup;
  }
  {
    DWORD vol = 0, hi = 0, lo = 0;
    if (!cuesmith_win_get_file_id(wfull, &vol, &hi, &lo, NULL)) {
      fail_msg = "case (b): failed to capture original file ID";
      goto cleanup;
    }
    if (!MoveFileExW(wfull, wbak, 0)) {
      fail_msg = "case (b): failed to move wfull to wbak";
      goto cleanup;
    }
    if (!win_test_write_file(wfull, "concurrent-v2")) {
      fail_msg = "case (b): failed to create concurrent wfull";
      goto cleanup;
    }
    int backup_status = -1;
    int rc = cuesmith_win_recover_replace_failure(
        wfull, wbak, ERROR_UNABLE_TO_MOVE_REPLACEMENT_2, 1, vol, hi, lo,
        &backup_status);
    if (rc == 0 || backup_status != CUESMITH_BACKUP_CONFIRMED) {
      fail_msg =
          "case (b): expected rollback failure and backup_status==CUESMITH_BACKUP_CONFIRMED";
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
    err_b_utf8 = format_win_replace_error_utf8(wbak, backup_status);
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
   * and another process concurrently created a foreign file at wbak
   * (different File ID) -> MUST NOT move or delete wbak; both wfull and
   * foreign wbak stay untouched, backup_status==CUESMITH_BACKUP_NONE (0).
   */
  if (!win_test_write_file(wfull, "original-v3") ||
      !win_test_write_file(wbak, "foreign-process-data")) {
    fail_msg = "case (c): failed to create test files";
    goto cleanup;
  }
  {
    DWORD vol = 0, hi = 0, lo = 0;
    if (!cuesmith_win_get_file_id(wfull, &vol, &hi, &lo, NULL)) {
      fail_msg = "case (c): failed to capture original file ID";
      goto cleanup;
    }
    int backup_status = -1;
    int rc = cuesmith_win_recover_replace_failure(
        wfull, wbak, ERROR_SHARING_VIOLATION, 1, vol, hi, lo, &backup_status);
    if (rc == 0 || backup_status != CUESMITH_BACKUP_NONE) {
      fail_msg =
          "case (c): expected rc==-1 and backup_status==CUESMITH_BACKUP_NONE for foreign wbak";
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
  (void)_wunlink(wfull);
  (void)_wunlink(wbak);

  /* Case (d): GetFileAttributesW(wbak) fails with a non-not-found error
   * (ERROR_INVALID_NAME on wildcard path) -> backup_status==CUESMITH_BACKUP_UNKNOWN (2)
   * and error message reports "original file may be located at <wbak_utf8>".
   */
  {
    DWORD probe_attr = GetFileAttributesW(wbak_bad);
    DWORD probe_err =
        (probe_attr == INVALID_FILE_ATTRIBUTES) ? GetLastError() : ERROR_SUCCESS;
    if (probe_attr != INVALID_FILE_ATTRIBUTES ||
        probe_err == ERROR_FILE_NOT_FOUND ||
        probe_err == ERROR_PATH_NOT_FOUND) {
      fail_msg = "case (d): expected non-not-found GetFileAttributesW failure on wbak_bad";
      goto cleanup;
    }
    int backup_status = -1;
    int rc = cuesmith_win_recover_replace_failure(
        wfull, wbak_bad, ERROR_UNABLE_TO_MOVE_REPLACEMENT_2, 0, 0, 0, 0,
        &backup_status);
    if (rc == 0 || backup_status != CUESMITH_BACKUP_UNKNOWN) {
      fail_msg =
          "case (d): expected failure and backup_status==CUESMITH_BACKUP_UNKNOWN";
      goto cleanup;
    }
    err_d_utf8 = format_win_replace_error_utf8(wbak_bad, backup_status);
    bak_bad_utf8 = wide_to_utf8(wbak_bad);
    if (err_d_utf8 == NULL || bak_bad_utf8 == NULL ||
        strstr(err_d_utf8, "original file may be located at ") == NULL ||
        strstr(err_d_utf8, bak_bad_utf8) == NULL) {
      fail_msg = "case (d): error message missing uncertain wbak_bad path";
      goto cleanup;
    }
  }

  /* Case (e): wbak exists on disk, original File ID was unavailable
   * (has_orig_id==0), and wfull status is inaccessible (wfull_bad or NULL)
   * with a non-rollback error -> backup_status==CUESMITH_BACKUP_UNKNOWN (2),
   * wbak stays untouched on disk, and error message reports
   * "original file may be located at <wbak_utf8>".
   */
  if (!win_test_write_file(wbak, "original-v4")) {
    fail_msg = "case (e): failed to create wbak";
    goto cleanup;
  }
  {
    int backup_status = -1;
    int rc = cuesmith_win_recover_replace_failure(
        wfull_bad, wbak, ERROR_ACCESS_DENIED, 0, 0, 0, 0, &backup_status);
    if (rc == 0 || backup_status != CUESMITH_BACKUP_UNKNOWN) {
      fail_msg =
          "case (e): expected failure and backup_status==CUESMITH_BACKUP_UNKNOWN for inaccessible wfull";
      goto cleanup;
    }
    if (!win_test_file_equals(wbak, "original-v4")) {
      fail_msg = "case (e): wbak content was modified or deleted";
      goto cleanup;
    }
    int null_status = -1;
    int null_rc = cuesmith_win_recover_replace_failure(
        NULL, wbak, ERROR_ACCESS_DENIED, 0, 0, 0, 0, &null_status);
    if (null_rc == 0 || null_status != CUESMITH_BACKUP_UNKNOWN) {
      fail_msg =
          "case (e): expected failure and backup_status==CUESMITH_BACKUP_UNKNOWN for NULL wfull";
      goto cleanup;
    }
    err_e_utf8 = format_win_replace_error_utf8(wbak, backup_status);
    if (err_e_utf8 == NULL || bak_utf8 == NULL ||
        strstr(err_e_utf8, "original file may be located at ") == NULL ||
        strstr(err_e_utf8, bak_utf8) == NULL) {
      fail_msg = "case (e): error message missing uncertain wbak path";
      goto cleanup;
    }
  }
  (void)_wunlink(wbak);

  /* Case (f): wbak absent (ERROR_FILE_NOT_FOUND) -> CUESMITH_BACKUP_NONE (0);
   * plus NULL-wbak fallback formatting for states 1 and 2.
   */
  {
    int backup_status = -1;
    int rc = cuesmith_win_recover_replace_failure(
        wfull, wbak, ERROR_ACCESS_DENIED, 0, 0, 0, 0, &backup_status);
    if (rc != 0 || backup_status != CUESMITH_BACKUP_NONE) {
      fail_msg =
          "case (f): expected rc==0 and backup_status==CUESMITH_BACKUP_NONE when wbak absent";
      goto cleanup;
    }
    char *fb1 = format_win_replace_error_utf8(NULL, CUESMITH_BACKUP_CONFIRMED);
    char *fb2 = format_win_replace_error_utf8(NULL, CUESMITH_BACKUP_UNKNOWN);
    if (fb1 == NULL ||
        strcmp(fb1,
               "failed to replace target file atomically; original file preserved in backup") !=
            0 ||
        fb2 == NULL ||
        strcmp(fb2,
               "failed to replace target file atomically; original file may be located in backup") !=
            0) {
      free(fb1);
      free(fb2);
      fail_msg = "case (f): unexpected NULL-wbak fallback messages";
      goto cleanup;
    }
    free(fb1);
    free(fb2);
  }

  /* Case (g): Fault injection — target wfull disappeared while a foreign
   * process created a DIFFERENT file at wbak (different NTFS File ID).
   * Even on ERROR_UNABLE_TO_MOVE_REPLACEMENT_2 with wfull absent, recovery
   * MUST detect the File ID mismatch, NEVER move foreign wbak to wfull,
   * leave wfull absent, leave foreign wbak untouched, and report
   * backup_status==CUESMITH_BACKUP_NONE (NOT CONFIRMED).
   */
  if (!win_test_write_file(wfull, "original-v5") ||
      !win_test_write_file(wbak, "foreign-unrelated-data")) {
    fail_msg = "case (g): failed to create wfull and foreign wbak";
    goto cleanup;
  }
  {
    DWORD orig_vol = 0, orig_hi = 0, orig_lo = 0;
    DWORD bak_vol = 0, bak_hi = 0, bak_lo = 0;
    if (!cuesmith_win_get_file_id(wfull, &orig_vol, &orig_hi, &orig_lo, NULL) ||
        !cuesmith_win_get_file_id(wbak, &bak_vol, &bak_hi, &bak_lo, NULL)) {
      fail_msg = "case (g): failed to capture file IDs";
      goto cleanup;
    }
    if (orig_vol == bak_vol && orig_hi == bak_hi && orig_lo == bak_lo) {
      fail_msg = "case (g): expected distinct file IDs for wfull and foreign wbak";
      goto cleanup;
    }
    if (_wunlink(wfull) != 0) {
      fail_msg = "case (g): failed to remove wfull";
      goto cleanup;
    }
    int backup_status = -1;
    int rc = cuesmith_win_recover_replace_failure(
        wfull, wbak, ERROR_UNABLE_TO_MOVE_REPLACEMENT_2, 1, orig_vol, orig_hi,
        orig_lo, &backup_status);
    if (rc == 0 || backup_status != CUESMITH_BACKUP_NONE) {
      fail_msg =
          "case (g): expected rc==-1 and backup_status==CUESMITH_BACKUP_NONE for foreign wbak";
      goto cleanup;
    }
    if (GetFileAttributesW(wfull) != INVALID_FILE_ATTRIBUTES ||
        GetLastError() != ERROR_FILE_NOT_FOUND) {
      fail_msg = "case (g): foreign wbak was moved to wfull instead of leaving wfull absent";
      goto cleanup;
    }
    if (GetFileAttributesW(wbak) == INVALID_FILE_ATTRIBUTES ||
        !win_test_file_equals(wbak, "foreign-unrelated-data")) {
      fail_msg = "case (g): foreign wbak was modified or removed";
      goto cleanup;
    }
    err_g_utf8 = format_win_replace_error_utf8(wbak, backup_status);
    if (err_g_utf8 == NULL ||
        strcmp(err_g_utf8, "failed to replace target file atomically") != 0) {
      fail_msg = "case (g): unexpected error message for foreign wbak";
      goto cleanup;
    }
  }
  (void)_wunlink(wbak);

  /* Case (h): has_orig_id==0 when wfull is absent and wbak exists during a
   * rollback error -> cannot verify ownership, so MUST NOT move or delete
   * wbak, wfull stays absent, and backup_status==CUESMITH_BACKUP_UNKNOWN (2).
   */
  if (!win_test_write_file(wbak, "unverified-backup")) {
    fail_msg = "case (h): failed to create wbak";
    goto cleanup;
  }
  {
    int backup_status = -1;
    int rc = cuesmith_win_recover_replace_failure(
        wfull, wbak, ERROR_UNABLE_TO_MOVE_REPLACEMENT_2, 0, 0, 0, 0,
        &backup_status);
    if (rc == 0 || backup_status != CUESMITH_BACKUP_UNKNOWN) {
      fail_msg =
          "case (h): expected failure and backup_status==CUESMITH_BACKUP_UNKNOWN when has_orig_id==0";
      goto cleanup;
    }
    if (GetFileAttributesW(wfull) != INVALID_FILE_ATTRIBUTES ||
        GetLastError() != ERROR_FILE_NOT_FOUND) {
      fail_msg = "case (h): unverified wbak was moved to wfull";
      goto cleanup;
    }
    if (!win_test_file_equals(wbak, "unverified-backup")) {
      fail_msg = "case (h): unverified wbak was modified or deleted";
      goto cleanup;
    }
  }
  (void)_wunlink(wbak);

  /* Case (i): Handle-based success deletion (`cuesmith_win_delete_verified_backup`)
   * deletes ONLY a verified handle matching the original File ID, and refuses
   * to delete a foreign file at wbak (different File ID) or when has_orig_id==0.
   */
  (void)_wunlink(wfull);
  (void)_wunlink(wbak);
  if (!win_test_write_file(wfull, "original-delete-v1")) {
    fail_msg = "case (i): failed to create wfull";
    goto cleanup;
  }
  {
    DWORD vol = 0, hi = 0, lo = 0;
    if (!cuesmith_win_get_file_id(wfull, &vol, &hi, &lo, NULL)) {
      fail_msg = "case (i): failed to capture original file ID";
      goto cleanup;
    }
    if (!MoveFileExW(wfull, wbak, 0)) {
      fail_msg = "case (i): failed to move wfull to wbak";
      goto cleanup;
    }
    if (!cuesmith_win_delete_verified_backup(wbak, 1, vol, hi, lo)) {
      fail_msg = "case (i): expected verified backup deletion to succeed";
      goto cleanup;
    }
    if (GetFileAttributesW(wbak) != INVALID_FILE_ATTRIBUTES ||
        GetLastError() != ERROR_FILE_NOT_FOUND) {
      fail_msg = "case (i): verified backup still exists after handle deletion";
      goto cleanup;
    }

    if (!win_test_write_file(wfull, "original-delete-v2") ||
        !win_test_write_file(wbak, "foreign-must-not-delete")) {
      fail_msg = "case (i): failed to create wfull and foreign wbak";
      goto cleanup;
    }
    if (!cuesmith_win_get_file_id(wfull, &vol, &hi, &lo, NULL)) {
      fail_msg = "case (i): failed to capture second original file ID";
      goto cleanup;
    }
    if (cuesmith_win_delete_verified_backup(wbak, 1, vol, hi, lo)) {
      fail_msg = "case (i): foreign wbak was unexpectedly deleted";
      goto cleanup;
    }
    if (cuesmith_win_delete_verified_backup(wbak, 0, 0, 0, 0)) {
      fail_msg = "case (i): unverified wbak (has_orig_id==0) was unexpectedly deleted";
      goto cleanup;
    }
    if (!win_test_file_equals(wbak, "foreign-must-not-delete")) {
      fail_msg = "case (i): foreign wbak was modified or removed";
      goto cleanup;
    }
  }
  (void)_wunlink(wfull);
  (void)_wunlink(wbak);

  /* Case (j): TOCTOU path-swap fault injection on handle-based ROLLBACK RENAME.
   * Open & verify h_bak, then swap the path wbak out from under it (moving the
   * verified file to wbak_moved and placing a foreign file at wbak). Calling
   * handle-based rename on h_bak MUST move ONLY the verified file object to
   * wfull and NEVER move or touch the foreign file now sitting at wbak!
   */
  (void)_wunlink(wfull);
  (void)_wunlink(wbak);
  (void)_wunlink(wbak_moved);
  if (!win_test_write_file(wfull, "original-toctou-rename")) {
    fail_msg = "case (j): failed to create wfull";
    goto cleanup;
  }
  {
    DWORD vol = 0, hi = 0, lo = 0;
    if (!cuesmith_win_get_file_id(wfull, &vol, &hi, &lo, NULL)) {
      fail_msg = "case (j): failed to capture original file ID";
      goto cleanup;
    }
    if (!MoveFileExW(wfull, wbak, 0)) {
      fail_msg = "case (j): failed to move wfull to wbak";
      goto cleanup;
    }
    HANDLE h_bak = INVALID_HANDLE_VALUE;
    int open_st = cuesmith_win_open_verified_backup(wbak, 1, vol, hi, lo, &h_bak);
    if (open_st != CUESMITH_BAK_OPEN_VERIFIED || h_bak == INVALID_HANDLE_VALUE) {
      fail_msg = "case (j): failed to open verified backup handle";
      goto cleanup;
    }
    if (!MoveFileExW(wbak, wbak_moved, 0) ||
        !win_test_write_file(wbak, "foreign-swapped-at-wbak")) {
      CloseHandle(h_bak);
      fail_msg = "case (j): failed to simulate concurrent path swap at wbak";
      goto cleanup;
    }
    int renamed = cuesmith_win_rename_handle_for_test(h_bak, wfull);
    CloseHandle(h_bak);
    if (!renamed) {
      fail_msg = "case (j): handle-based rename failed after path swap";
      goto cleanup;
    }
    if (!win_test_file_equals(wfull, "original-toctou-rename")) {
      fail_msg = "case (j): wfull did not receive the verified original file object";
      goto cleanup;
    }
    DWORD restored_vol = 0, restored_hi = 0, restored_lo = 0;
    if (!cuesmith_win_get_file_id(wfull, &restored_vol, &restored_hi,
                                 &restored_lo, NULL) ||
        restored_vol != vol || restored_hi != hi || restored_lo != lo) {
      fail_msg = "case (j): restored wfull File ID does not match original";
      goto cleanup;
    }
    if (GetFileAttributesW(wbak_moved) != INVALID_FILE_ATTRIBUTES ||
        GetLastError() != ERROR_FILE_NOT_FOUND) {
      fail_msg = "case (j): wbak_moved should have been renamed to wfull";
      goto cleanup;
    }
    if (!win_test_file_equals(wbak, "foreign-swapped-at-wbak")) {
      fail_msg = "case (j): foreign file swapped into wbak was moved or altered";
      goto cleanup;
    }
  }
  (void)_wunlink(wfull);
  (void)_wunlink(wbak);
  (void)_wunlink(wbak_moved);

  /* Case (k): TOCTOU path-swap fault injection on handle-based SUCCESS DELETE.
   * Open & verify h_bak, swap wbak to wbak_moved and place a foreign file at
   * wbak, then execute handle-based deletion on h_bak. ONLY the verified file
   * object (at wbak_moved) may be deleted; the foreign file at wbak MUST stay
   * untouched!
   */
  if (!win_test_write_file(wfull, "original-toctou-delete")) {
    fail_msg = "case (k): failed to create wfull";
    goto cleanup;
  }
  {
    DWORD vol = 0, hi = 0, lo = 0;
    if (!cuesmith_win_get_file_id(wfull, &vol, &hi, &lo, NULL)) {
      fail_msg = "case (k): failed to capture original file ID";
      goto cleanup;
    }
    if (!MoveFileExW(wfull, wbak, 0)) {
      fail_msg = "case (k): failed to move wfull to wbak";
      goto cleanup;
    }
    HANDLE h_bak = INVALID_HANDLE_VALUE;
    int open_st = cuesmith_win_open_verified_backup(wbak, 1, vol, hi, lo, &h_bak);
    if (open_st != CUESMITH_BAK_OPEN_VERIFIED || h_bak == INVALID_HANDLE_VALUE) {
      fail_msg = "case (k): failed to open verified backup handle";
      goto cleanup;
    }
    if (!MoveFileExW(wbak, wbak_moved, 0) ||
        !win_test_write_file(wbak, "foreign-must-survive-delete")) {
      CloseHandle(h_bak);
      fail_msg = "case (k): failed to simulate concurrent path swap at wbak";
      goto cleanup;
    }
    int deleted = cuesmith_win_delete_handle(h_bak);
    CloseHandle(h_bak);
    if (!deleted) {
      fail_msg = "case (k): handle-based delete failed after path swap";
      goto cleanup;
    }
    if (GetFileAttributesW(wbak_moved) != INVALID_FILE_ATTRIBUTES ||
        GetLastError() != ERROR_FILE_NOT_FOUND) {
      fail_msg = "case (k): verified object at wbak_moved was not deleted";
      goto cleanup;
    }
    if (!win_test_file_equals(wbak, "foreign-must-survive-delete")) {
      fail_msg = "case (k): foreign file swapped into wbak was deleted or altered";
      goto cleanup;
    }
  }
  (void)_wunlink(wfull);
  (void)_wunlink(wbak);
  (void)_wunlink(wbak_moved);

  /* Case (l): Real ReplaceFileW end-to-end backup cleanup via
   * cuesmith_win_delete_verified_backup verifies File ID preservation through
   * ReplaceFileW and clean handle-based removal of wbak on success.
   */
  if (!win_test_write_file(wfull, "replace-orig-v1") ||
      !win_test_write_file(wtmp_test, "replace-new-v2")) {
    fail_msg = "case (l): failed to create wfull and wtmp_test";
    goto cleanup;
  }
  {
    DWORD vol = 0, hi = 0, lo = 0;
    if (!cuesmith_win_get_file_id(wfull, &vol, &hi, &lo, NULL)) {
      fail_msg = "case (l): failed to capture wfull file ID";
      goto cleanup;
    }
    if (!ReplaceFileW(wfull, wtmp_test, wbak, 0, NULL, NULL)) {
      fail_msg = "case (l): ReplaceFileW failed";
      goto cleanup;
    }
    if (!win_test_file_equals(wfull, "replace-new-v2") ||
        !win_test_file_equals(wbak, "replace-orig-v1")) {
      fail_msg = "case (l): unexpected ReplaceFileW output files";
      goto cleanup;
    }
    if (!cuesmith_win_delete_verified_backup(wbak, 1, vol, hi, lo)) {
      fail_msg = "case (l): failed to delete verified ReplaceFileW backup";
      goto cleanup;
    }
    if (GetFileAttributesW(wbak) != INVALID_FILE_ATTRIBUTES ||
        GetLastError() != ERROR_FILE_NOT_FOUND) {
      fail_msg = "case (l): wbak still exists after ReplaceFileW success cleanup";
      goto cleanup;
    }
  }
  (void)_wunlink(wfull);
  (void)_wunlink(wbak);
  (void)_wunlink(wtmp_test);

  /* Case (m): Deterministic fault injection covering BOTH simultaneous events
   * after opening & verifying h_bak:
   *   1) Another process moves the verified backup from wbak -> wbak_moved and
   *      places a foreign file at wbak, AND
   *   2) Another process recreates wfull concurrently.
   * When cuesmith_win_recover_with_verified_handle attempts handle rollback,
   * rename(h_bak, wfull) FAILS and re-verifying wbak detects the File ID
   * mismatch, so backup_status MUST be CUESMITH_BACKUP_UNKNOWN (NEVER
   * CONFIRMED!), foreign wbak stays untouched, recreated wfull stays
   * untouched, and wbak_moved preserves the original content.
   * Also verify the moved-away-and-absent variant reports UNKNOWN.
   */
  (void)_wunlink(wbak_moved);
  if (!win_test_write_file(wfull, "original-rollback-fail-swap")) {
    fail_msg = "case (m): failed to create wfull";
    goto cleanup;
  }
  {
    DWORD vol = 0, hi = 0, lo = 0;
    if (!cuesmith_win_get_file_id(wfull, &vol, &hi, &lo, NULL)) {
      fail_msg = "case (m): failed to capture original file ID";
      goto cleanup;
    }
    if (!MoveFileExW(wfull, wbak, 0)) {
      fail_msg = "case (m): failed to move wfull to wbak";
      goto cleanup;
    }
    HANDLE h_bak = INVALID_HANDLE_VALUE;
    int open_st = cuesmith_win_open_verified_backup(wbak, 1, vol, hi, lo, &h_bak);
    if (open_st != CUESMITH_BAK_OPEN_VERIFIED || h_bak == INVALID_HANDLE_VALUE) {
      fail_msg = "case (m): failed to open verified backup handle";
      goto cleanup;
    }
    if (!MoveFileExW(wbak, wbak_moved, 0) ||
        !win_test_write_file(wbak, "foreign-occupied-wbak") ||
        !win_test_write_file(wfull, "recreated-concurrent-wfull")) {
      CloseHandle(h_bak);
      fail_msg = "case (m): failed to simulate concurrent wbak swap + wfull recreate";
      goto cleanup;
    }
    int backup_status = -1;
    int rc = cuesmith_win_recover_with_verified_handle(
        h_bak, wfull, wbak, ERROR_UNABLE_TO_MOVE_REPLACEMENT_2, vol, hi, lo,
        &backup_status);
    if (rc == 0 || backup_status != CUESMITH_BACKUP_UNKNOWN) {
      fail_msg =
          "case (m): expected rollback failure and backup_status==CUESMITH_BACKUP_UNKNOWN (NEVER CONFIRMED)";
      goto cleanup;
    }
    if (!win_test_file_equals(wbak, "foreign-occupied-wbak")) {
      fail_msg = "case (m): foreign file at wbak was modified or deleted";
      goto cleanup;
    }
    if (!win_test_file_equals(wfull, "recreated-concurrent-wfull")) {
      fail_msg = "case (m): concurrently recreated wfull was modified or overwritten";
      goto cleanup;
    }
    if (!win_test_file_equals(wbak_moved, "original-rollback-fail-swap")) {
      fail_msg = "case (m): moved original backup at wbak_moved was modified or lost";
      goto cleanup;
    }
    err_m_utf8 = format_win_replace_error_utf8(wbak, backup_status);
    if (err_m_utf8 == NULL || bak_utf8 == NULL ||
        strstr(err_m_utf8, "original file may be located at ") == NULL ||
        strstr(err_m_utf8, "original file preserved at ") != NULL ||
        strstr(err_m_utf8, bak_utf8) == NULL) {
      fail_msg = "case (m): error message must report uncertain location, never confirmed";
      goto cleanup;
    }
  }
  (void)_wunlink(wfull);
  (void)_wunlink(wbak);
  (void)_wunlink(wbak_moved);

  /* Case (m2): Same rollback-failure race, except wbak is left absent after
   * being moved to wbak_moved -> re-verification also yields UNKNOWN.
   */
  if (!win_test_write_file(wfull, "original-rollback-fail-absent")) {
    fail_msg = "case (m2): failed to create wfull";
    goto cleanup;
  }
  {
    DWORD vol = 0, hi = 0, lo = 0;
    if (!cuesmith_win_get_file_id(wfull, &vol, &hi, &lo, NULL)) {
      fail_msg = "case (m2): failed to capture original file ID";
      goto cleanup;
    }
    if (!MoveFileExW(wfull, wbak, 0)) {
      fail_msg = "case (m2): failed to move wfull to wbak";
      goto cleanup;
    }
    HANDLE h_bak = INVALID_HANDLE_VALUE;
    int open_st = cuesmith_win_open_verified_backup(wbak, 1, vol, hi, lo, &h_bak);
    if (open_st != CUESMITH_BAK_OPEN_VERIFIED || h_bak == INVALID_HANDLE_VALUE) {
      fail_msg = "case (m2): failed to open verified backup handle";
      goto cleanup;
    }
    if (!MoveFileExW(wbak, wbak_moved, 0) ||
        !win_test_write_file(wfull, "recreated-concurrent-wfull-2")) {
      CloseHandle(h_bak);
      fail_msg = "case (m2): failed to simulate concurrent wbak move + wfull recreate";
      goto cleanup;
    }
    int backup_status = -1;
    int rc = cuesmith_win_recover_with_verified_handle(
        h_bak, wfull, wbak, ERROR_UNABLE_TO_MOVE_REPLACEMENT_2, vol, hi, lo,
        &backup_status);
    if (rc == 0 || backup_status != CUESMITH_BACKUP_UNKNOWN) {
      fail_msg =
          "case (m2): expected rollback failure and backup_status==CUESMITH_BACKUP_UNKNOWN when wbak absent";
      goto cleanup;
    }
    if (GetFileAttributesW(wbak) != INVALID_FILE_ATTRIBUTES ||
        GetLastError() != ERROR_FILE_NOT_FOUND) {
      fail_msg = "case (m2): expected wbak to remain absent";
      goto cleanup;
    }
    if (!win_test_file_equals(wfull, "recreated-concurrent-wfull-2") ||
        !win_test_file_equals(wbak_moved, "original-rollback-fail-absent")) {
      fail_msg = "case (m2): wfull or wbak_moved content mismatch";
      goto cleanup;
    }
  }
  (void)_wunlink(wfull);
  (void)_wunlink(wbak);
  (void)_wunlink(wbak_moved);

cleanup:
  (void)_wunlink(wfull);
  (void)_wunlink(wbak);
  (void)_wunlink(wbak_moved);
  (void)_wunlink(wtmp_test);
  (void)RemoveDirectoryW(test_dir);
  free(bak_utf8);
  free(bak_bad_utf8);
  free(err_d_utf8);
  if (fail_msg != NULL) {
    free(err_b_utf8);
    free(err_e_utf8);
    free(err_g_utf8);
    free(err_m_utf8);
    return make_tagged_str(CUESMITH_TAG_IO_FAILURE, fail_msg);
  }
  if (err_b_utf8 != NULL && err_e_utf8 != NULL && err_g_utf8 != NULL &&
      err_m_utf8 != NULL) {
    const char *tag_g = "foreign_wbak_untouched: ";
    const char *tag_m = "\nswapped_wbak_unknown: ";
    const char *tag_extra =
        "\nhandle_ops_verified: rollback_rename toctou_rename toctou_delete verified_delete replace_cleanup rollback_fail_swapped_wbak_unknown";
    size_t lb = strlen(err_b_utf8);
    size_t le = strlen(err_e_utf8);
    size_t lt = strlen(tag_g);
    size_t lg = strlen(err_g_utf8);
    size_t ltm = strlen(tag_m);
    size_t lm = strlen(err_m_utf8);
    size_t lx = strlen(tag_extra);
    char *combined =
        (char *)malloc(lb + 1 + le + 1 + lt + lg + ltm + lm + lx + 1);
    if (combined != NULL) {
      size_t off = 0;
      memcpy(combined + off, err_b_utf8, lb);
      off += lb;
      combined[off++] = '\n';
      memcpy(combined + off, err_e_utf8, le);
      off += le;
      combined[off++] = '\n';
      memcpy(combined + off, tag_g, lt);
      off += lt;
      memcpy(combined + off, err_g_utf8, lg);
      off += lg;
      memcpy(combined + off, tag_m, ltm);
      off += ltm;
      memcpy(combined + off, err_m_utf8, lm);
      off += lm;
      memcpy(combined + off, tag_extra, lx + 1);
      moonbit_bytes_t ok_res = make_tagged_str(CUESMITH_TAG_OK, combined);
      free(combined);
      free(err_b_utf8);
      free(err_e_utf8);
      free(err_g_utf8);
      free(err_m_utf8);
      return ok_res;
    }
  }
  moonbit_bytes_t ok_res =
      make_tagged_str(CUESMITH_TAG_OK, err_b_utf8 != NULL ? err_b_utf8 : "ok");
  free(err_b_utf8);
  free(err_e_utf8);
  free(err_g_utf8);
  free(err_m_utf8);
  return ok_res;
#endif
}
