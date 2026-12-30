// A small, safe surface over the SQLite that ships with macOS. The SQL itself lives in store.blood.
// Handles are pointers passed as integers; 0 means the call failed. Errors go to stderr.
#include <sqlite3.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static sqlite3 *db_from(uint64_t db) { return (sqlite3 *)(uintptr_t)db; }
static sqlite3_stmt *stmt_from(uint64_t stmt) { return (sqlite3_stmt *)(uintptr_t)stmt; }

static void report(sqlite3 *db, const char *doing) {
    fprintf(stderr, "ichor: %s: %s\n", doing, db ? sqlite3_errmsg(db) : "out of memory");
}

uint64_t ichor_db_open(const uint8_t *path, size_t length) {
    char name[4096];
    if (length == 0 || length >= sizeof name || memchr(path, 0, length)) return 0;
    memcpy(name, path, length);
    name[length] = 0;
    sqlite3 *db = NULL;
    if (sqlite3_open_v2(name, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, NULL) != SQLITE_OK) {
        report(db, "open");
        sqlite3_close(db);
        return 0;
    }
    sqlite3_busy_timeout(db, 2000);
    return (uint64_t)(uintptr_t)db;
}

void ichor_db_close(uint64_t db) {
    if (db && sqlite3_close(db_from(db)) != SQLITE_OK) report(db_from(db), "close");
}

// SQLite has already undone some failed transactions, so there may be nothing left to undo.
void ichor_db_roll_back(uint64_t db) {
    if (!sqlite3_get_autocommit(db_from(db)) && sqlite3_exec(db_from(db), "ROLLBACK", NULL, NULL, NULL) != SQLITE_OK)
        report(db_from(db), "roll back");
}

// Compiles the first statement in `sql`. `used` gets its length, so a script can run one by one.
uint64_t ichor_db_prepare(uint64_t db, const uint8_t *sql, size_t length, uint64_t *used) {
    sqlite3_stmt *stmt = NULL;
    const char *tail = (const char *)sql;
    *used = 0;
    if (!db || length > INT32_MAX) return 0;
    if (sqlite3_prepare_v2(db_from(db), (const char *)sql, (int)length, &stmt, &tail) != SQLITE_OK) {
        report(db_from(db), "prepare");
        return 0;
    }
    *used = (uint64_t)(tail - (const char *)sql);
    return (uint64_t)(uintptr_t)stmt;
}

uint32_t ichor_db_bind_int(uint64_t stmt, int32_t at, int64_t value) {
    return sqlite3_bind_int64(stmt_from(stmt), at, value) == SQLITE_OK;
}

uint32_t ichor_db_bind_text(uint64_t stmt, int32_t at, const uint8_t *text, size_t length) {
    // A NULL pointer would bind NULL, and an empty slice may have one.
    return sqlite3_bind_text64(stmt_from(stmt), at, length ? (const char *)text : "", length, SQLITE_TRANSIENT, SQLITE_UTF8) == SQLITE_OK;
}

// 1 for a row, 0 when finished, -1 on failure.
int32_t ichor_db_step(uint64_t stmt) {
    int result = sqlite3_step(stmt_from(stmt));
    if (result == SQLITE_ROW) return 1;
    if (result == SQLITE_DONE) return 0;
    report(sqlite3_db_handle(stmt_from(stmt)), "step");
    return -1;
}

int64_t ichor_db_int(uint64_t stmt, int32_t column) { return sqlite3_column_int64(stmt_from(stmt), column); }

// Returns the text's length in bytes. It's written only when it fits.
uint64_t ichor_db_text(uint64_t stmt, int32_t column, uint8_t *out, size_t capacity) {
    const unsigned char *text = sqlite3_column_text(stmt_from(stmt), column);
    size_t length = (size_t)sqlite3_column_bytes(stmt_from(stmt), column);
    if (text && length > 0 && length <= capacity) memcpy(out, text, length);
    return text ? length : 0;
}

void ichor_db_finalize(uint64_t stmt) { sqlite3_finalize(stmt_from(stmt)); }
