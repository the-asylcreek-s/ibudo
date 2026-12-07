package storage

/*
#include <stddef.h>

// go-sqlite3 links SQLite into this binary. Use that library without
// requiring system SQLite headers.
typedef struct sqlite3 sqlite3;
typedef struct sqlite3_api_routines sqlite3_api_routines;
extern const char *sqlite3_db_filename(sqlite3 *, const char *);
extern int sqlite3_uri_boolean(const char *, const char *, int);
extern int sqlite3_db_config(sqlite3 *, int, ...);
extern int sqlite3_auto_extension(void (*)(void));
enum { SQLITE_OK = 0, SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE = 1006 };

static int configure_host_storage_probe(sqlite3 *db, char **error, const sqlite3_api_routines *api) {
	const char *path = sqlite3_db_filename(db, "main");
	if (path != NULL && sqlite3_uri_boolean(path, "ibudo_storage_probe", 0)) {
		// Apply before go-sqlite3's connection PRAGMAs can touch the WAL.
		return sqlite3_db_config(db, SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE, 1, NULL);
	}
	return SQLITE_OK;
}

static int register_host_storage_probe(void) {
	return sqlite3_auto_extension((void (*)(void))configure_host_storage_probe);
}
*/
import "C"

var hostStorageProbeRegistration = int(C.register_host_storage_probe())
