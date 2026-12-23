// SQLite on Linux, where only the tests run.
//
// SyncKit links Ubuntu's SQLCipher, which has the same function names as SQLite
// and no full-text search. So this doesn't link SQLite. It loads the system's,
// keeps its names to itself, and passes each call on.
#pragma once
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>

// GNU's flag, spelled out. With _GNU_SOURCE, the system's headers would differ
// from the ones other modules saw, which the compiler refuses.
#define PEOPLE_RTLD_DEEPBIND 8

// The header's own declarations get other names, which nothing uses.
#define sqlite3_open_v2 declared_sqlite3_open_v2
#define sqlite3_close_v2 declared_sqlite3_close_v2
#define sqlite3_busy_timeout declared_sqlite3_busy_timeout
#define sqlite3_exec declared_sqlite3_exec
#define sqlite3_prepare_v2 declared_sqlite3_prepare_v2
#define sqlite3_step declared_sqlite3_step
#define sqlite3_reset declared_sqlite3_reset
#define sqlite3_finalize declared_sqlite3_finalize
#define sqlite3_clear_bindings declared_sqlite3_clear_bindings
#define sqlite3_changes declared_sqlite3_changes
#define sqlite3_last_insert_rowid declared_sqlite3_last_insert_rowid
#define sqlite3_errmsg declared_sqlite3_errmsg
#define sqlite3_bind_null declared_sqlite3_bind_null
#define sqlite3_bind_int64 declared_sqlite3_bind_int64
#define sqlite3_bind_double declared_sqlite3_bind_double
#define sqlite3_bind_text declared_sqlite3_bind_text
#define sqlite3_bind_blob declared_sqlite3_bind_blob
#define sqlite3_bind_zeroblob declared_sqlite3_bind_zeroblob
#define sqlite3_column_type declared_sqlite3_column_type
#define sqlite3_column_bytes declared_sqlite3_column_bytes
#define sqlite3_column_int64 declared_sqlite3_column_int64
#define sqlite3_column_double declared_sqlite3_column_double
#define sqlite3_column_text declared_sqlite3_column_text
#define sqlite3_column_blob declared_sqlite3_column_blob
// SQLCipher's header can have another version of these two.
#define Fts5ExtensionApi declared_Fts5ExtensionApi
#define fts5_api declared_fts5_api
#include <sqlite3.h>
#undef Fts5ExtensionApi
#undef fts5_api
#undef sqlite3_open_v2
#undef sqlite3_close_v2
#undef sqlite3_busy_timeout
#undef sqlite3_exec
#undef sqlite3_prepare_v2
#undef sqlite3_step
#undef sqlite3_reset
#undef sqlite3_finalize
#undef sqlite3_clear_bindings
#undef sqlite3_changes
#undef sqlite3_last_insert_rowid
#undef sqlite3_errmsg
#undef sqlite3_bind_null
#undef sqlite3_bind_int64
#undef sqlite3_bind_double
#undef sqlite3_bind_text
#undef sqlite3_bind_blob
#undef sqlite3_bind_zeroblob
#undef sqlite3_column_type
#undef sqlite3_column_bytes
#undef sqlite3_column_int64
#undef sqlite3_column_double
#undef sqlite3_column_text
#undef sqlite3_column_blob

static inline void *people_sqlite(const char *name) {
    // DEEPBIND lets the library find its own functions before SQLCipher's.
    void *library = dlopen("libsqlite3.so.0", RTLD_NOW | RTLD_LOCAL | PEOPLE_RTLD_DEEPBIND);
    void *function = library ? dlsym(library, name) : NULL;
    if (!function) { fprintf(stderr, "SQLite is missing: %s\n", dlerror()); abort(); }
    return function;
}

#define FORWARD(result, name, parameters, arguments) \
    static inline result name parameters { \
        static __typeof__(declared_##name) *function; \
        if (!function) function = (__typeof__(function))people_sqlite(#name); \
        return function arguments; \
    }

FORWARD(int, sqlite3_open_v2, (const char *path, sqlite3 **db, int flags, const char *vfs), (path, db, flags, vfs))
FORWARD(int, sqlite3_close_v2, (sqlite3 *db), (db))
FORWARD(int, sqlite3_busy_timeout, (sqlite3 *db, int ms), (db, ms))
FORWARD(int, sqlite3_exec, (sqlite3 *db, const char *sql, int (*row)(void *, int, char **, char **), void *context, char **error), (db, sql, row, context, error))
FORWARD(int, sqlite3_prepare_v2, (sqlite3 *db, const char *sql, int size, sqlite3_stmt **statement, const char **tail), (db, sql, size, statement, tail))
FORWARD(int, sqlite3_step, (sqlite3_stmt *s), (s))
FORWARD(int, sqlite3_reset, (sqlite3_stmt *s), (s))
FORWARD(int, sqlite3_finalize, (sqlite3_stmt *s), (s))
FORWARD(int, sqlite3_clear_bindings, (sqlite3_stmt *s), (s))
FORWARD(int, sqlite3_changes, (sqlite3 *db), (db))
FORWARD(sqlite3_int64, sqlite3_last_insert_rowid, (sqlite3 *db), (db))
FORWARD(const char *, sqlite3_errmsg, (sqlite3 *db), (db))
FORWARD(int, sqlite3_bind_null, (sqlite3_stmt *s, int i), (s, i))
FORWARD(int, sqlite3_bind_int64, (sqlite3_stmt *s, int i, sqlite3_int64 v), (s, i, v))
FORWARD(int, sqlite3_bind_double, (sqlite3_stmt *s, int i, double v), (s, i, v))
FORWARD(int, sqlite3_bind_text, (sqlite3_stmt *s, int i, const char *v, int n, sqlite3_destructor_type free), (s, i, v, n, free))
FORWARD(int, sqlite3_bind_blob, (sqlite3_stmt *s, int i, const void *v, int n, sqlite3_destructor_type free), (s, i, v, n, free))
FORWARD(int, sqlite3_bind_zeroblob, (sqlite3_stmt *s, int i, int n), (s, i, n))
FORWARD(int, sqlite3_column_type, (sqlite3_stmt *s, int i), (s, i))
FORWARD(int, sqlite3_column_bytes, (sqlite3_stmt *s, int i), (s, i))
FORWARD(sqlite3_int64, sqlite3_column_int64, (sqlite3_stmt *s, int i), (s, i))
FORWARD(double, sqlite3_column_double, (sqlite3_stmt *s, int i), (s, i))
FORWARD(const unsigned char *, sqlite3_column_text, (sqlite3_stmt *s, int i), (s, i))
FORWARD(const void *, sqlite3_column_blob, (sqlite3_stmt *s, int i), (s, i))
#undef FORWARD
