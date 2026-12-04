/*
 * Thin MoonBit FFI around the vendored SQLite 3.49.1 amalgamation.
 * Used only by the native backend of SqlSqlite.
 */
#include "sqlite3.h"
#include <moonbit.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#ifndef SQLITE_OPEN_URI
#define SQLITE_OPEN_URI 0x00000040
#endif
#ifndef SQLITE_OPEN_FULLMUTEX
#define SQLITE_OPEN_FULLMUTEX 0x00010000
#endif

static moonbit_string_t mbt_from_utf16(const void *text, int32_t byte_len) {
  if (!text || byte_len <= 0) {
    return moonbit_make_string_raw(0);
  }
  int32_t len = byte_len / (int32_t)sizeof(uint16_t);
  moonbit_string_t result = moonbit_make_string_raw(len);
  memcpy(result, text, (size_t)len * sizeof(uint16_t));
  return result;
}

static moonbit_string_t mbt_from_utf16z(const void *text) {
  const uint16_t *msg = (const uint16_t *)text;
  if (!msg) {
    return moonbit_make_string_raw(0);
  }
  int32_t len = 0;
  while (msg[len] != 0) {
    len++;
  }
  return mbt_from_utf16(msg, len * (int32_t)sizeof(uint16_t));
}

MOONBIT_FFI_EXPORT
sqlite3 *mbt_sqlite_open(moonbit_bytes_t filename, int32_t flags, int32_t *rescode) {
  sqlite3 *db = NULL;
  int32_t open_flags = flags | SQLITE_OPEN_URI | SQLITE_OPEN_FULLMUTEX;
  *rescode = sqlite3_open_v2((const char *)filename, &db, open_flags, NULL);
  return db;
}

MOONBIT_FFI_EXPORT
bool mbt_sqlite_is_null(sqlite3 *db) {
  return db == NULL;
}

MOONBIT_FFI_EXPORT
int32_t mbt_sqlite_close(sqlite3 *db) {
  if (db == NULL) {
    return SQLITE_OK;
  }
  return (int32_t)sqlite3_close_v2(db);
}

MOONBIT_FFI_EXPORT
moonbit_string_t mbt_sqlite_errmsg(sqlite3 *db) {
  if (db == NULL) {
    static const uint16_t k_alloc_fail[] = {
    'f','a','i','l','e','d',' ','t','o',' ','a','l','l','o','c','a','t','e',' ',
    'a',' ','d','a','t','a','b','a','s','e',' ','h','a','n','d','l','e', 0
  };
  return mbt_from_utf16z(k_alloc_fail);
  }
  return mbt_from_utf16z(sqlite3_errmsg16(db));
}

MOONBIT_FFI_EXPORT
int32_t mbt_sqlite_errcode(sqlite3 *db) {
  if (db == NULL) {
    return SQLITE_NOMEM;
  }
  return (int32_t)sqlite3_errcode(db);
}

MOONBIT_FFI_EXPORT
int32_t mbt_sqlite_extended_errcode(sqlite3 *db) {
  if (db == NULL) {
    return SQLITE_NOMEM;
  }
  return (int32_t)sqlite3_extended_errcode(db);
}

MOONBIT_FFI_EXPORT
int32_t mbt_sqlite_get_autocommit(sqlite3 *db) {
  if (db == NULL) {
    return 1;
  }
  return (int32_t)sqlite3_get_autocommit(db);
}

MOONBIT_FFI_EXPORT
int64_t mbt_sqlite_changes64(sqlite3 *db) {
  if (db == NULL) {
    return 0;
  }
  return (int64_t)sqlite3_changes64(db);
}

MOONBIT_FFI_EXPORT
int64_t mbt_sqlite_last_insert_rowid(sqlite3 *db) {
  if (db == NULL) {
    return 0;
  }
  return (int64_t)sqlite3_last_insert_rowid(db);
}

MOONBIT_FFI_EXPORT
moonbit_string_t mbt_sqlite_libversion(void) {
  const char *v = sqlite3_libversion();
  if (!v) {
    return moonbit_make_string_raw(0);
  }
  int32_t len = (int32_t)strlen(v);
  moonbit_string_t result = moonbit_make_string_raw(len);
  for (int32_t i = 0; i < len; i++) {
    result[i] = (uint16_t)(unsigned char)v[i];
  }
  return result;
}

MOONBIT_FFI_EXPORT
sqlite3_stmt *mbt_sqlite_prepare16(
  sqlite3 *db,
  moonbit_string_t sql,
  int32_t sql_offset,
  int32_t sql_length,
  int32_t *tail_offset,
  int32_t *rescode
) {
  *tail_offset = -1;
  if (sql_length > INT32_MAX / (int32_t)sizeof(uint16_t)) {
    *rescode = SQLITE_TOOBIG;
    return NULL;
  }
  const void *tail = NULL;
  sqlite3_stmt *stmt = NULL;
  const uint16_t *start = sql + sql_offset;
  *rescode = sqlite3_prepare16_v2(
    db,
    (const void *)start,
    sql_length * (int32_t)sizeof(uint16_t),
    &stmt,
    &tail
  );
  if (*rescode == SQLITE_OK && stmt && tail) {
    *tail_offset = (int32_t)((const uint16_t *)tail - start);
  }
  return stmt;
}

MOONBIT_FFI_EXPORT
bool mbt_sqlite_stmt_is_null(sqlite3_stmt *stmt) {
  return stmt == NULL;
}

MOONBIT_FFI_EXPORT
int32_t mbt_sqlite_step(sqlite3_stmt *stmt) {
  return (int32_t)sqlite3_step(stmt);
}

MOONBIT_FFI_EXPORT
int32_t mbt_sqlite_reset(sqlite3_stmt *stmt) {
  return (int32_t)sqlite3_reset(stmt);
}

MOONBIT_FFI_EXPORT
int32_t mbt_sqlite_clear_bindings(sqlite3_stmt *stmt) {
  return (int32_t)sqlite3_clear_bindings(stmt);
}

MOONBIT_FFI_EXPORT
int32_t mbt_sqlite_finalize(sqlite3_stmt *stmt) {
  if (stmt == NULL) {
    return SQLITE_OK;
  }
  return (int32_t)sqlite3_finalize(stmt);
}

MOONBIT_FFI_EXPORT
int32_t mbt_sqlite_bind_null(sqlite3_stmt *stmt, int32_t idx) {
  return (int32_t)sqlite3_bind_null(stmt, idx);
}

MOONBIT_FFI_EXPORT
int32_t mbt_sqlite_bind_int64(sqlite3_stmt *stmt, int32_t idx, int64_t value) {
  return (int32_t)sqlite3_bind_int64(stmt, idx, value);
}

MOONBIT_FFI_EXPORT
int32_t mbt_sqlite_bind_double(sqlite3_stmt *stmt, int32_t idx, double value) {
  return (int32_t)sqlite3_bind_double(stmt, idx, value);
}

MOONBIT_FFI_EXPORT
int32_t mbt_sqlite_bind_text(
  sqlite3_stmt *stmt,
  int32_t idx,
  moonbit_string_t text,
  int32_t text_offset,
  int32_t text_length
) {
  const uint16_t *start = (const uint16_t *)text + text_offset;
  sqlite3_uint64 byte_len = (sqlite3_uint64)text_length * sizeof(uint16_t);
  return (int32_t)sqlite3_bind_text64(
    stmt,
    idx,
    (const char *)start,
    byte_len,
    SQLITE_TRANSIENT,
    SQLITE_UTF16
  );
}

MOONBIT_FFI_EXPORT
int32_t mbt_sqlite_bind_blob(
  sqlite3_stmt *stmt,
  int32_t idx,
  moonbit_bytes_t blob,
  int32_t blob_offset,
  int32_t blob_length
) {
  const uint8_t *start = (const uint8_t *)blob + blob_offset;
  return (int32_t)sqlite3_bind_blob(
    stmt, idx, (const void *)start, blob_length, SQLITE_TRANSIENT
  );
}

MOONBIT_FFI_EXPORT
int32_t mbt_sqlite_column_count(sqlite3_stmt *stmt) {
  return (int32_t)sqlite3_column_count(stmt);
}

MOONBIT_FFI_EXPORT
moonbit_string_t mbt_sqlite_column_name(sqlite3_stmt *stmt, int32_t idx, int32_t *available) {
  const uint16_t *name = (const uint16_t *)sqlite3_column_name16(stmt, idx);
  if (!name) {
    *available = 0;
    return moonbit_make_string_raw(0);
  }
  *available = 1;
  return mbt_from_utf16z(name);
}

MOONBIT_FFI_EXPORT
int32_t mbt_sqlite_column_type(sqlite3_stmt *stmt, int32_t idx) {
  return (int32_t)sqlite3_column_type(stmt, idx);
}

MOONBIT_FFI_EXPORT
int64_t mbt_sqlite_column_int64(sqlite3_stmt *stmt, int32_t idx) {
  return (int64_t)sqlite3_column_int64(stmt, idx);
}

MOONBIT_FFI_EXPORT
double mbt_sqlite_column_double(sqlite3_stmt *stmt, int32_t idx) {
  return sqlite3_column_double(stmt, idx);
}

MOONBIT_FFI_EXPORT
moonbit_string_t mbt_sqlite_column_text(
  sqlite3 *db,
  sqlite3_stmt *stmt,
  int32_t idx,
  int32_t *rescode
) {
  *rescode = SQLITE_OK;
  int32_t prior_code = sqlite3_errcode(db);
  const void *text = sqlite3_column_text16(stmt, idx);
  if (!text) {
    int32_t code = sqlite3_errcode(db);
    *rescode = (code == SQLITE_NOMEM && prior_code != SQLITE_NOMEM) ? code : SQLITE_OK;
    return moonbit_make_string_raw(0);
  }
  int32_t byte_len = (int32_t)sqlite3_column_bytes16(stmt, idx);
  if (byte_len == 0) {
    int32_t code = sqlite3_errcode(db);
    *rescode = (code == SQLITE_NOMEM && prior_code != SQLITE_NOMEM) ? code : SQLITE_OK;
    return moonbit_make_string_raw(0);
  }
  return mbt_from_utf16(text, byte_len);
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t mbt_sqlite_column_blob(
  sqlite3 *db,
  sqlite3_stmt *stmt,
  int32_t idx,
  int32_t *rescode
) {
  *rescode = SQLITE_OK;
  int32_t prior_code = sqlite3_errcode(db);
  const void *blob = sqlite3_column_blob(stmt, idx);
  if (!blob) {
    int32_t code = sqlite3_errcode(db);
    *rescode = (code == SQLITE_NOMEM && prior_code != SQLITE_NOMEM) ? code : SQLITE_OK;
    return moonbit_make_bytes(0, 0);
  }
  int32_t len = (int32_t)sqlite3_column_bytes(stmt, idx);
  if (len == 0) {
    int32_t code = sqlite3_errcode(db);
    *rescode = (code == SQLITE_NOMEM && prior_code != SQLITE_NOMEM) ? code : SQLITE_OK;
    return moonbit_make_bytes(0, 0);
  }
  moonbit_bytes_t bytes = moonbit_make_bytes(len, 0);
  memcpy(bytes, blob, (size_t)len);
  return bytes;
}
