#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <ctype.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>

#include "fishhook.h"

/* Note: fishhook skips pg_qos_boost itself, so direct calls to pthread_*
 * inside this dylib always invoke the real libSystem implementations. */

typedef enum {
    PG_MODE_TIER3 = 0,   /* main/metal=UI(0), Render=UI(-4), Dependency=USER_INITIATED(0) */
    PG_MODE_METAL2 = 1,  /* main/metal=UI(0), Render/Dependency=USER_INITIATED(0) */
    PG_MODE_STRICT4 = 2  /* v1.1 baseline: all 4 threads=UI(0) */
} pg_boost_mode_t;

typedef enum {
    PG_ROLE_NEUTRAL = 0,
    PG_ROLE_TIER1_MAIN_METAL = 1,
    PG_ROLE_TIER2_RENDER = 2,
    PG_ROLE_TIER3_DEPENDENCY = 3,
    PG_ROLE_DEMOTE_E_CORE = 4
} pg_thread_role_t;

static pthread_mutex_t g_log_lock = PTHREAD_MUTEX_INITIALIZER;
static char g_log_path[1024] = {0};
static int g_log_lines = 0;
static const int kMaxLogLines = 300;
static id g_latency_activity = nil;
static pg_boost_mode_t g_mode = PG_MODE_TIER3;
static BOOL g_show_banner = YES;
static BOOL g_ui_installed = NO;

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

static const char *mode_name(pg_boost_mode_t m) {
    switch (m) {
        case PG_MODE_TIER3:   return "tier3";
        case PG_MODE_METAL2:  return "metal2";
        case PG_MODE_STRICT4: return "strict4";
        default:              return "tier3";
    }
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

static BOOL parse_mode_string(const char *val, pg_boost_mode_t *out_mode) {
    if (!val || !out_mode) return NO;
    if (strcasecmp(val, "tier3") == 0) {
        *out_mode = PG_MODE_TIER3;
        return YES;
    }
    if (strcasecmp(val, "metal2") == 0) {
        *out_mode = PG_MODE_METAL2;
        return YES;
    }
    if (strcasecmp(val, "strict4") == 0) {
        *out_mode = PG_MODE_STRICT4;
        return YES;
    }
    return NO;
}

static void trim_whitespace(char *s) {
    if (!s) return;
    char *start = s;
    while (*start && isspace((unsigned char)*start)) start++;
    if (start != s) memmove(s, start, strlen(start) + 1);
    size_t len = strlen(s);
    while (len > 0 && isspace((unsigned char)s[len - 1])) {
        s[--len] = '\0';
    }
}

static NSString *pg_ini_path(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (docs.length == 0) return nil;
    return [docs stringByAppendingPathComponent:@"pg_qos_boost.ini"];
}

static void pg_write_config(const char *mode_str, BOOL show_banner) {
    NSString *iniPath = pg_ini_path();
    if (iniPath.length == 0) return;
    FILE *wfp = fopen(iniPath.UTF8String, "w");
    if (wfp) {
        fprintf(wfp, "# pg_qos_boost v1.3 config (edit or 3-finger tap in-game, then restart)\n");
        fprintf(wfp, "# mode=tier3   : main/metal=UI(0), Render=UI(-4), Dependency=USER_INITIATED(0) [default]\n");
        fprintf(wfp, "# mode=metal2  : main/metal=UI(0), Render/Dependency=USER_INITIATED(0)\n");
        fprintf(wfp, "# mode=strict4 : v1.1 baseline, all 4 threads=UI(0)\n");
        fprintf(wfp, "# banner=1|0   : show/hide top island-style pill on launch\n");
        fprintf(wfp, "mode=%s\n", mode_str ? mode_str : "tier3");
        fprintf(wfp, "banner=%d\n", show_banner ? 1 : 0);
        fclose(wfp);
    }
}

static void load_or_create_config(NSString *docs, char *source_buf, size_t source_size) {
    snprintf(source_buf, source_size, "default");

    if (docs.length > 0) {
        NSString *iniPath = [docs stringByAppendingPathComponent:@"pg_qos_boost.ini"];
        FILE *fp = fopen(iniPath.UTF8String, "r");
        if (!fp) {
            pg_write_config("tier3", YES);
            snprintf(source_buf, source_size, "created-default-ini");
        } else {
            char line[256];
            while (fgets(line, sizeof(line), fp)) {
                char *hash = strchr(line, '#');
                if (hash) *hash = '\0';
                char *eq = strchr(line, '=');
                if (!eq) continue;
                *eq = '\0';
                char *k = line;
                char *v = eq + 1;
                trim_whitespace(k);
                trim_whitespace(v);
                if (strcasecmp(k, "mode") == 0) {
                    pg_boost_mode_t parsed = PG_MODE_TIER3;
                    if (parse_mode_string(v, &parsed)) {
                        g_mode = parsed;
                        snprintf(source_buf, source_size, "pg_qos_boost.ini");
                    }
                } else if (strcasecmp(k, "banner") == 0 || strcasecmp(k, "popup") == 0) {
                    g_show_banner = (atoi(v) != 0);
                }
            }
            fclose(fp);
        }
    }

    const char *env_mode = getenv("PG_QOS_MODE");
    if (env_mode && env_mode[0] != '\0') {
        pg_boost_mode_t parsed = PG_MODE_TIER3;
        if (parse_mode_string(env_mode, &parsed)) {
            g_mode = parsed;
            snprintf(source_buf, source_size, "env:PG_QOS_MODE");
        }
    }
}

/* Classify engine thread names observed in GTA V Port v1.5.2 logs */
static pg_thread_role_t classify_thread_name(const char *name) {
    if (!name || name[0] == '\0') return PG_ROLE_NEUTRAL;

    /* Tier 1: Primary frame submission & game loop -> locked to A17 Pro 2 P-cores */
    if (strcmp(name, "gta.engine.main") == 0 ||
        strncmp(name, "gta5port.metal", 14) == 0) {
        return PG_ROLE_TIER1_MAIN_METAL;
    }

    /* Tier 2: RenderThread */
    if (strstr(name, "RenderThread") != NULL) {
        return PG_ROLE_TIER2_RENDER;
    }

    /* Tier 3: Dependency worker */
    if (strstr(name, "Dependency") != NULL) {
        return PG_ROLE_TIER3_DEPENDENCY;
    }

    /* Audio, disk streaming, and auxiliary non-frame-critical threads -> E-cores */
    if (strstr(name, "RAGE Audio") != NULL ||
        strstr(name, "Headless mixer") != NULL ||
        strstr(name, "North Audio") != NULL ||
        strncmp(name, "AudSched:", 9) == 0 ||
        strstr(name, "User Music Scan") != NULL ||
        strstr(name, "HDD Streamer") != NULL ||
        strstr(name, "HDD Reader") != NULL ||
        strstr(name, "DVD Streamer") != NULL ||
        strstr(name, "DVD Reader") != NULL ||
        strncmp(name, "gta.asset.", 10) == 0 ||
        strstr(name, "ReplayFileManager") != NULL ||
        strstr(name, "fiWriteAsyncDataWorker") != NULL ||
        strcmp(name, "gta.perf") == 0 ||
        strcmp(name, "gta.profiler") == 0) {
        return PG_ROLE_DEMOTE_E_CORE;
    }

    return PG_ROLE_NEUTRAL;
}

static BOOL resolve_target_qos(pg_thread_role_t role, qos_class_t *out_qos, int *out_prio) {
    switch (role) {
        case PG_ROLE_TIER1_MAIN_METAL:
            *out_qos = QOS_CLASS_USER_INTERACTIVE;
            *out_prio = 0;
            return YES;

        case PG_ROLE_TIER2_RENDER:
            if (g_mode == PG_MODE_STRICT4) {
                *out_qos = QOS_CLASS_USER_INTERACTIVE;
                *out_prio = 0;
            } else if (g_mode == PG_MODE_TIER3) {
                *out_qos = QOS_CLASS_USER_INTERACTIVE;
                *out_prio = -4;
            } else {
                *out_qos = QOS_CLASS_USER_INITIATED;
                *out_prio = 0;
            }
            return YES;

        case PG_ROLE_TIER3_DEPENDENCY:
            if (g_mode == PG_MODE_STRICT4) {
                *out_qos = QOS_CLASS_USER_INTERACTIVE;
                *out_prio = 0;
            } else {
                *out_qos = QOS_CLASS_USER_INITIATED;
                *out_prio = 0;
            }
            return YES;

        case PG_ROLE_DEMOTE_E_CORE:
            *out_qos = QOS_CLASS_UTILITY;
            *out_prio = 0;
            return YES;

        case PG_ROLE_NEUTRAL:
        default:
            return NO;
    }
}

static int hooked_pthread_setname_np(const char *name) {
    int rc = pthread_setname_np(name);
    pg_thread_role_t role = classify_thread_name(name);
    qos_class_t target_qos = QOS_CLASS_DEFAULT;
    int target_prio = 0;

    if (resolve_target_qos(role, &target_qos, &target_prio)) {
        int qrc = pthread_set_qos_class_self_np(target_qos, target_prio);
        const char *tag = (role == PG_ROLE_DEMOTE_E_CORE) ? "[DEMOTE]" : "[BOOST] ";
        pg_log_line("%s thread='%s' -> %s(prio=%d) (rc=%d)",
                    tag, name ? name : "", qos_name(target_qos), target_prio, qrc);
    } else if (name && name[0] != '\0') {
        pg_log_line("[NEUTRAL] thread='%s' (kept default QoS)", name);
    }
    return rc;
}

static int hooked_pthread_set_qos_class_self_np(qos_class_t qos_class, int relative_priority) {
    char tname[64] = {0};
    pthread_getname_np(pthread_self(), tname, sizeof(tname));
    pg_thread_role_t role = classify_thread_name(tname);

    qos_class_t target = qos_class;
    int target_prio = relative_priority;
    qos_class_t resolved_qos = QOS_CLASS_DEFAULT;
    int resolved_prio = 0;

    /* Strict allowlist: never blindly promote unnamed/neutral threads */
    if (resolve_target_qos(role, &resolved_qos, &resolved_prio)) {
        target = resolved_qos;
        target_prio = resolved_prio;
    }

    if (target != qos_class || target_prio != relative_priority) {
        pg_log_line("[QOS_SELF] thread='%s' %s(%d) -> %s(%d)",
                    tname[0] ? tname : "(unnamed)",
                    qos_name(qos_class), relative_priority,
                    qos_name(target), target_prio);
    }
    return pthread_set_qos_class_self_np(target, target_prio);
}

/* ==================== Island Pill & Settings Popup UI ==================== */

static UIWindow *pg_active_window(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive &&
            [scene isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *ws = (UIWindowScene *)scene;
            for (UIWindow *w in ws.windows) {
                if (w.isKeyWindow) return w;
            }
            if (ws.windows.firstObject) return ws.windows.firstObject;
        }
    }
    return nil;
}

static UIViewController *pg_top_vc(void) {
    UIViewController *vc = pg_active_window().rootViewController;
    while (vc.presentedViewController) {
        vc = vc.presentedViewController;
    }
    return vc;
}

static void pg_show_island_pill(NSString *text) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *win = pg_active_window();
        if (!win) return;

        CGFloat topInset = MAX(win.safeAreaInsets.top, 10.0);
        CGFloat width = MIN(win.bounds.size.width - 64.0, 310.0);
        CGFloat height = 32.0;

        UIView *pill = [[UIView alloc] initWithFrame:CGRectMake((win.bounds.size.width - width) / 2.0,
                                                                topInset + 2.0,
                                                                width,
                                                                height)];
        pill.backgroundColor = [UIColor colorWithWhite:0.06 alpha:0.90];
        pill.layer.cornerRadius = height / 2.0;
        pill.layer.borderWidth = 0.5;
        pill.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.20].CGColor;
        pill.userInteractionEnabled = NO;
        pill.alpha = 0.0;
        pill.transform = CGAffineTransformMakeScale(0.86, 0.86);

        UILabel *label = [[UILabel alloc] initWithFrame:CGRectInset(pill.bounds, 14.0, 0.0)];
        label.text = text;
        label.textColor = UIColor.whiteColor;
        label.font = [UIFont monospacedSystemFontOfSize:11.5 weight:UIFontWeightSemibold];
        label.textAlignment = NSTextAlignmentCenter;
        label.adjustsFontSizeToFitWidth = YES;
        label.minimumScaleFactor = 0.75;
        [pill addSubview:label];
        [win addSubview:pill];

        [UIView animateWithDuration:0.28 delay:0 usingSpringWithDamping:0.78 initialSpringVelocity:0.6 options:0 animations:^{
            pill.alpha = 1.0;
            pill.transform = CGAffineTransformIdentity;
        } completion:^(BOOL finished) {
            (void)finished;
            [UIView animateWithDuration:0.25 delay:2.6 options:0 animations:^{
                pill.alpha = 0.0;
                pill.transform = CGAffineTransformMakeScale(0.92, 0.92);
            } completion:^(BOOL done) {
                (void)done;
                [pill removeFromSuperview];
            }];
        }];
    });
}

static void pg_apply_and_save_mode(const char *new_mode_str, BOOL new_banner) {
    pg_show_banner = new_banner;
    pg_write_config(new_mode_str, new_banner);
    pg_log_line("[UI] saved pg_qos_boost.ini mode=%s banner=%d", new_mode_str, new_banner ? 1 : 0);
    pg_show_island_pill([NSString stringWithFormat:@"已保存 %s（重启生效）", new_mode_str]);
}

static void pg_show_settings_popup(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *vc = pg_top_vc();
        if (!vc || [vc isKindOfClass:[UIAlertController class]]) return;

        NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
        BOOL hasGM = ([info[@"GCSupportsGameMode"] boolValue] || [info[@"LSSupportsGameMode"] boolValue]);
        const char *env_cores = getenv("PG_ENGINE_CORES");

        NSString *msg = [NSString stringWithFormat:
                         @"当前模式: %s | 游戏模式键: %@ | Cores: %s\n选择策略写入 pg_qos_boost.ini，重启游戏生效：",
                         mode_name(g_mode),
                         hasGM ? @"已配置" : @"未配置",
                         env_cores ? env_cores : "默认"];

        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:@"pg_qos_boost v1.3 调度设置"
                             message:msg
                      preferredStyle:UIAlertControllerStyleAlert];

        [alert addAction:[UIAlertAction actionWithTitle:@"tier3（推荐：双P核保 Main/Metal）"
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *a) {
                                                    (void)a;
                                                    pg_apply_and_save_mode("tier3", g_show_banner);
                                                }]];
        [alert addAction:[UIAlertAction actionWithTitle:@"metal2（激进：仅 Main+Metal 最高优）"
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *a) {
                                                    (void)a;
                                                    pg_apply_and_save_mode("metal2", g_show_banner);
                                                }]];
        [alert addAction:[UIAlertAction actionWithTitle:@"strict4（v1.1 基线：4线程平级）"
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *a) {
                                                    (void)a;
                                                    pg_apply_and_save_mode("strict4", g_show_banner);
                                                }]];
        NSString *bannerTitle = g_show_banner ? @"关闭启动灵动岛胶囊提示" : @"开启启动灵动岛胶囊提示";
        [alert addAction:[UIAlertAction actionWithTitle:bannerTitle
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *a) {
                                                    (void)a;
                                                    pg_apply_and_save_mode(mode_name(g_mode), !g_show_banner);
                                                }]];
        [alert addAction:[UIAlertAction actionWithTitle:@"取消"
                                                  style:UIAlertActionStyleCancel
                                                handler:nil]];

        [vc presentViewController:alert animated:YES completion:nil];
    });
}

@interface PGOverlayTrigger : NSObject
@end

@implementation PGOverlayTrigger
+ (void)onThreeFingerTap:(UITapGestureRecognizer *)gr {
    if (gr.state == UIGestureRecognizerStateEnded) {
        pg_show_settings_popup();
    }
}

+ (void)onAppDidBecomeActive:(NSNotification *)note {
    (void)note;
    if (g_ui_installed) return;
    g_ui_installed = YES;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIWindow *win = pg_active_window();
        if (win) {
            UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
                initWithTarget:[PGOverlayTrigger class]
                        action:@selector(onThreeFingerTap:)];
            tap.numberOfTouchesRequired = 3;
            tap.cancelsTouchesInView = NO;
            tap.delaysTouchesBegan = NO;
            tap.delaysTouchesEnded = NO;
            [win addGestureRecognizer:tap];
            pg_log_line("[UI] 3-finger tap settings trigger attached");
        }
        if (g_show_banner) {
            pg_show_island_pill([NSString stringWithFormat:@"QoS v1.3 · %s · 三指轻点设置", mode_name(g_mode)]);
        }
    });
}
@end

__attribute__((constructor))
static void pg_qos_boost_init(void) {
    @autoreleasepool {
        NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        NSString *docs = paths.firstObject;
        char cfg_source[64] = {0};
        load_or_create_config(docs, cfg_source, sizeof(cfg_source));

        if (docs.length > 0) {
            NSString *logFile = [docs stringByAppendingPathComponent:@"pg_qos_boost.log"];
            strncpy(g_log_path, logFile.UTF8String, sizeof(g_log_path) - 1);
            FILE *fp = fopen(g_log_path, "w");
            if (fp) {
                fprintf(fp, "pg_qos_boost v1.3 loaded at %ld\n", (long)time(NULL));
                fprintf(fp, "mode=%s banner=%d (source=%s)\n", mode_name(g_mode), g_show_banner ? 1 : 0, cfg_source);
                fprintf(fp, "policy: tiered P-core + LatencyCritical + island pill & 3-finger popup; audio/io/aux -> UTILITY\n");
                fclose(fp);
            }
        }

        /* Log Info.plist Game Mode flags & pg_tune env snapshot */
        NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
        id gcGM = info[@"GCSupportsGameMode"];
        id lsGM = info[@"LSSupportsGameMode"];
        id appCat = info[@"LSApplicationCategoryType"];
        const char *env_cores = getenv("PG_ENGINE_CORES");
        const char *env_qos = getenv("PG_QOS_MAP");
        pg_log_line("[ENV] GCSupportsGameMode=%s LSSupportsGameMode=%s Category=%s PG_ENGINE_CORES=%s PG_QOS_MAP=%s",
                    gcGM ? [gcGM description].UTF8String : "(nil)",
                    lsGM ? [lsGM description].UTF8String : "(nil)",
                    appCat ? [appCat description].UTF8String : "(nil)",
                    env_cores ? env_cores : "(nil)",
                    env_qos ? env_qos : "(nil)");

        g_latency_activity = [[NSProcessInfo processInfo]
            beginActivityWithOptions:(NSActivityUserInitiated | NSActivityLatencyCritical)
                              reason:@"GTA V Port 60fps real-time frame pacing"];
        pg_log_line("[ACTIVITY] NSActivityUserInitiated|NSActivityLatencyCritical active=%d",
                    g_latency_activity != nil ? 1 : 0);

        [[NSNotificationCenter defaultCenter] addObserver:[PGOverlayTrigger class]
                                                 selector:@selector(onAppDidBecomeActive:)
                                                     name:UIApplicationDidBecomeActiveNotification
                                                   object:nil];
    }

    struct rebinding rebs[2] = {
        { "pthread_setname_np", (void *)hooked_pthread_setname_np, NULL },
        { "pthread_set_qos_class_self_np", (void *)hooked_pthread_set_qos_class_self_np, NULL },
    };
    int rc = rebind_symbols(rebs, 2);
    pg_log_line("[INIT] fishhook rebind_symbols(2) rc=%d", rc);
}
