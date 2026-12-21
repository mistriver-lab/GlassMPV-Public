#import <Foundation/Foundation.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

#include "fishhook.h"

/* Note: fishhook skips pg_qos_boost itself, so direct calls to pthread_*
 * inside this dylib always invoke the real libSystem implementations. */

static pthread_mutex_t g_log_lock = PTHREAD_MUTEX_INITIALIZER;
static char g_log_path[1024] = {0};
static int g_log_lines = 0;
static const int kMaxLogLines = 240;

static void pg_log_line(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void pg_log_line(const char *fmt, ...) {
    pthread_mutex_lock(&g_log_lock);
    if (g_log_path[0] == '\0' || g_log_lines >= kMaxLogLines) {
        pthread_mutex_unlock(&g_log_lock);
        return;
    }
    FILE *fp = fopen(g_log_path, "a");
    if (fp) {
        va_list ap;
        va_start(ap, fmt);
        vfprintf(fp, fmt, ap);
        va_end(ap);
        fputc('\n', fp);
        fclose(fp);
        g_log_lines++;
    }
    pthread_mutex_unlock(&g_log_lock);
}

static const char *qos_name(qos_class_t q) {
    switch (q) {
        case QOS_CLASS_USER_INTERACTIVE: return "USER_INTERACTIVE";
        case QOS_CLASS_USER_INITIATED:   return "USER_INITIATED";
        case QOS_CLASS_DEFAULT:          return "DEFAULT";
        case QOS_CLASS_UTILITY:          return "UTILITY";
        case QOS_CLASS_BACKGROUND:       return "BACKGROUND";
        default:                         return "UNSPECIFIED";
    }
}

/* Classify engine thread names observed in GTA V Port v1.5.2 logs */
typedef enum {
    PG_THREAD_NEUTRAL = 0,
    PG_THREAD_BOOST_P_CORE = 1,
    PG_THREAD_DEMOTE_E_CORE = 2
} pg_thread_role_t;

static pg_thread_role_t classify_thread_name(const char *name) {
    if (!name || name[0] == '\0') return PG_THREAD_NEUTRAL;

    /* Critical frame-pipeline threads -> QOS_CLASS_USER_INTERACTIVE (P-cores) */
    if (strncmp(name, "gta.engine.", 11) == 0 ||
        strncmp(name, "gta5port.metal", 14) == 0 ||
        strstr(name, "RenderThread") != NULL ||
        strstr(name, "Dependency") != NULL ||
        strncmp(name, "gtaSched", 8) == 0) {
        return PG_THREAD_BOOST_P_CORE;
    }

    /* Audio / disk streaming threads -> QOS_CLASS_UTILITY (E-cores, frees P-core headroom) */
    if (strstr(name, "RAGE Audio") != NULL ||
        strstr(name, "Headless mixer") != NULL ||
        strstr(name, "North Audio") != NULL ||
        strstr(name, "HDD Streamer") != NULL ||
        strstr(name, "HDD Reader") != NULL ||
        strstr(name, "DVD Streamer") != NULL ||
        strstr(name, "DVD Reader") != NULL ||
        strncmp(name, "gta.asset.", 10) == 0) {
        return PG_THREAD_DEMOTE_E_CORE;
    }

    return PG_THREAD_NEUTRAL;
}

static int hooked_pthread_setname_np(const char *name) {
    int rc = pthread_setname_np(name);
    pg_thread_role_t role = classify_thread_name(name);
    if (role == PG_THREAD_BOOST_P_CORE) {
        int qrc = pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
        pg_log_line("[BOOST]  thread='%s' -> USER_INTERACTIVE (rc=%d)", name ? name : "", qrc);
    } else if (role == PG_THREAD_DEMOTE_E_CORE) {
        int qrc = pthread_set_qos_class_self_np(QOS_CLASS_UTILITY, 0);
        pg_log_line("[DEMOTE] thread='%s' -> UTILITY/E-core (rc=%d)", name ? name : "", qrc);
    }
    return rc;
}

static int hooked_pthread_set_qos_class_self_np(qos_class_t qos_class, int relative_priority) {
    char tname[64] = {0};
    pthread_getname_np(pthread_self(), tname, sizeof(tname));
    pg_thread_role_t role = classify_thread_name(tname);

    qos_class_t target = qos_class;
    int target_prio = relative_priority;

    if (role == PG_THREAD_BOOST_P_CORE) {
        target = QOS_CLASS_USER_INTERACTIVE;
        target_prio = 0;
    } else if (role == PG_THREAD_DEMOTE_E_CORE) {
        target = QOS_CLASS_UTILITY;
        target_prio = 0;
    } else if (qos_class == QOS_CLASS_USER_INITIATED) {
        /* Engine sets USER_INITIATED before naming worker threads; promote to USER_INTERACTIVE */
        target = QOS_CLASS_USER_INTERACTIVE;
        target_prio = 0;
    }

    if (target != qos_class) {
        pg_log_line("[QOS_SELF] thread='%s' %s -> %s",
                    tname[0] ? tname : "(unnamed)",
                    qos_name(qos_class),
                    qos_name(target));
    }
    return pthread_set_qos_class_self_np(target, target_prio);
}

static int hooked_pthread_attr_set_qos_class_np(pthread_attr_t *attr, qos_class_t qos_class, int relative_priority) {
    qos_class_t target = qos_class;
    int target_prio = relative_priority;
    if (qos_class == QOS_CLASS_USER_INITIATED) {
        target = QOS_CLASS_USER_INTERACTIVE;
        target_prio = 0;
        pg_log_line("[QOS_ATTR] %s -> USER_INTERACTIVE", qos_name(qos_class));
    }
    return pthread_attr_set_qos_class_np(attr, target, target_prio);
}

__attribute__((constructor))
static void pg_qos_boost_init(void) {
    @autoreleasepool {
        NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        NSString *docs = paths.firstObject;
        if (docs.length > 0) {
            NSString *logFile = [docs stringByAppendingPathComponent:@"pg_qos_boost.log"];
            strncpy(g_log_path, logFile.UTF8String, sizeof(g_log_path) - 1);
            FILE *fp = fopen(g_log_path, "w");
            if (fp) {
                fprintf(fp, "pg_qos_boost v1.0 loaded at %ld\n", (long)time(NULL));
                fprintf(fp, "policy: critical engine/render/metal/dependency -> USER_INTERACTIVE; audio/io -> UTILITY\n");
                fclose(fp);
            }
        }
    }

    struct rebinding rebs[3] = {
        { "pthread_setname_np", (void *)hooked_pthread_setname_np, NULL },
        { "pthread_set_qos_class_self_np", (void *)hooked_pthread_set_qos_class_self_np, NULL },
        { "pthread_attr_set_qos_class_np", (void *)hooked_pthread_attr_set_qos_class_np, NULL },
    };
    int rc = rebind_symbols(rebs, 3);
    pg_log_line("[INIT] fishhook rebind_symbols(3) rc=%d", rc);
}
