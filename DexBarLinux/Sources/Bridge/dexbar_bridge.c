#include "include/dexbar_bridge.h"
#include <libsecret/secret.h>
#include <stdlib.h>
#include <string.h>

static const SecretSchema dexbar_schema = {
    "com.dexbar.credentials",
    SECRET_SCHEMA_NONE,
    {
        { "application", SECRET_SCHEMA_ATTRIBUTE_STRING },
        { "key",         SECRET_SCHEMA_ATTRIBUTE_STRING },
        { NULL, 0 }
    }
};

static const char *APP_LABEL = "DexBar — Dexcom credentials";

// A locked keyring can leave a call waiting on an unlock prompt indefinitely,
// so a watchdog thread cancels it after this long.
#define SECRET_TIMEOUT_SECONDS 30

typedef struct {
    GCancellable *cancellable;
    GThread      *thread;
    GMutex        mutex;
    GCond         cond;
    gboolean      done;
} Watchdog;

static gpointer watchdog_run(gpointer data) {
    Watchdog *w = data;
    gint64 deadline = g_get_monotonic_time() + SECRET_TIMEOUT_SECONDS * G_TIME_SPAN_SECOND;
    g_mutex_lock(&w->mutex);
    while (!w->done) {
        if (!g_cond_wait_until(&w->cond, &w->mutex, deadline)) {
            g_cancellable_cancel(w->cancellable);
            break;
        }
    }
    g_mutex_unlock(&w->mutex);
    return NULL;
}

static void watchdog_start(Watchdog *w) {
    w->cancellable = g_cancellable_new();
    w->done = FALSE;
    g_mutex_init(&w->mutex);
    g_cond_init(&w->cond);
    w->thread = g_thread_new("dexbar-keyring", watchdog_run, w);
}

static void watchdog_stop(Watchdog *w) {
    g_mutex_lock(&w->mutex);
    w->done = TRUE;
    g_cond_signal(&w->cond);
    g_mutex_unlock(&w->mutex);
    g_thread_join(w->thread);
    g_cond_clear(&w->cond);
    g_mutex_clear(&w->mutex);
    g_object_unref(w->cancellable);
}

gboolean dexbar_secret_store(const char *schema_name, const char *key, const char *value) {
    GError *err = NULL;
    Watchdog watchdog;
    watchdog_start(&watchdog);
    gboolean ok = secret_password_store_sync(
        &dexbar_schema,
        SECRET_COLLECTION_DEFAULT,
        APP_LABEL,
        value,
        watchdog.cancellable,
        &err,
        "application", schema_name,
        "key",         key,
        NULL
    );
    watchdog_stop(&watchdog);
    if (err) {
        g_warning("Keyring store failed: %s", err->message);
        g_error_free(err);
    }
    return ok;
}

char *dexbar_secret_load(const char *schema_name, const char *key, gboolean *failed) {
    GError *err = NULL;
    Watchdog watchdog;
    watchdog_start(&watchdog);
    char *result = secret_password_lookup_sync(
        &dexbar_schema,
        watchdog.cancellable,
        &err,
        "application", schema_name,
        "key",         key,
        NULL
    );
    watchdog_stop(&watchdog);
    // NULL without an error means nothing is stored.
    *failed = err != NULL;
    if (err) {
        g_warning("Keyring lookup failed: %s", err->message);
        g_error_free(err);
    }
    return result;  // caller must call secret_password_free()
}

gboolean dexbar_secret_delete(const char *schema_name, const char *key) {
    GError *err = NULL;
    Watchdog watchdog;
    watchdog_start(&watchdog);
    secret_password_clear_sync(
        &dexbar_schema,
        watchdog.cancellable,
        &err,
        "application", schema_name,
        "key",         key,
        NULL
    );
    watchdog_stop(&watchdog);
    // The call also returns FALSE when nothing was stored, so only an error is a failure.
    gboolean ok = err == NULL;
    if (err) {
        g_warning("Keyring delete failed: %s", err->message);
        g_error_free(err);
    }
    return ok;
}
