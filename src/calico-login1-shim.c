// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//
// Minimal org.freedesktop.login1 system D-Bus power & inhibitor shim for
// Calico on seatd/runit systems without logind/elogind.
//
// Exposes Manager power methods (PowerOff, Reboot, Suspend, Can*, Inhibit)
// backed directly by /run/current-system/sw/bin/{poweroff,reboot} and
// /sys/power/state. Before suspending, invokes `calico-shell lock --wait` as
// the desktop user if /run/user/1000/calico-shell.sock is present.
//
// Also owns org.calico.Login: the user and session handoff of the Calico
// login screen (see the section below).

#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <gio/gio.h>
#include <gio/gunixfdlist.h>
#include <glib-unix.h>
#include <pwd.h>
#include <security/pam_appl.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static GMainLoop *g_loop = NULL;

static const gchar kLogin1ManagerXml[] =
    "<node>"
    "  <interface name='org.freedesktop.login1.Manager'>"
    "    <method name='PowerOff'>"
    "      <arg type='b' name='interactive' direction='in'/>"
    "    </method>"
    "    <method name='PowerOffWithFlags'>"
    "      <arg type='t' name='flags' direction='in'/>"
    "    </method>"
    "    <method name='Reboot'>"
    "      <arg type='b' name='interactive' direction='in'/>"
    "    </method>"
    "    <method name='RebootWithFlags'>"
    "      <arg type='t' name='flags' direction='in'/>"
    "    </method>"
    "    <method name='Suspend'>"
    "      <arg type='b' name='interactive' direction='in'/>"
    "    </method>"
    "    <method name='SuspendWithFlags'>"
    "      <arg type='t' name='flags' direction='in'/>"
    "    </method>"
    "    <method name='Hibernate'>"
    "      <arg type='b' name='interactive' direction='in'/>"
    "    </method>"
    "    <method name='HybridSleep'>"
    "      <arg type='b' name='interactive' direction='in'/>"
    "    </method>"
    "    <method name='SuspendThenHibernate'>"
    "      <arg type='b' name='interactive' direction='in'/>"
    "    </method>"
    "    <method name='CanPowerOff'>"
    "      <arg type='s' name='result' direction='out'/>"
    "    </method>"
    "    <method name='CanReboot'>"
    "      <arg type='s' name='result' direction='out'/>"
    "    </method>"
    "    <method name='CanSuspend'>"
    "      <arg type='s' name='result' direction='out'/>"
    "    </method>"
    "    <method name='CanHibernate'>"
    "      <arg type='s' name='result' direction='out'/>"
    "    </method>"
    "    <method name='CanHybridSleep'>"
    "      <arg type='s' name='result' direction='out'/>"
    "    </method>"
    "    <method name='CanSuspendThenHibernate'>"
    "      <arg type='s' name='result' direction='out'/>"
    "    </method>"
    "    <method name='CanRebootToFirmwareSetup'>"
    "      <arg type='s' name='result' direction='out'/>"
    "    </method>"
    "    <method name='SetRebootToFirmwareSetup'>"
    "      <arg type='b' name='enable' direction='in'/>"
    "    </method>"
    "    <method name='Inhibit'>"
    "      <arg type='s' name='what' direction='in'/>"
    "      <arg type='s' name='who' direction='in'/>"
    "      <arg type='s' name='why' direction='in'/>"
    "      <arg type='s' name='mode' direction='in'/>"
    "      <arg type='h' name='pipe_fd' direction='out'/>"
    "    </method>"
    "    <signal name='PrepareForSleep'>"
    "      <arg type='b' name='start'/>"
    "    </signal>"
    "    <signal name='PrepareForShutdown'>"
    "      <arg type='b' name='start'/>"
    "    </signal>"
    "    <property name='Docked' type='b' access='read'/>"
    "    <property name='LidClosed' type='b' access='read'/>"
    "    <property name='OnExternalPower' type='b' access='read'/>"
    "    <property name='PreparingForSleep' type='b' access='read'/>"
    "    <property name='PreparingForShutdown' type='b' access='read'/>"
    "    <property name='BlockInhibited' type='s' access='read'/>"
    "    <property name='DelayInhibited' type='s' access='read'/>"
    "  </interface>"
    "</node>";

static gboolean on_signal_quit(gpointer user_data) {
    (void)user_data;
    if (g_loop != NULL)
        g_main_loop_quit(g_loop);
    return G_SOURCE_REMOVE;
}

static bool sys_supports_suspend(void) {
    gchar *contents = NULL;
    gsize len = 0;
    if (!g_file_get_contents("/sys/power/state", &contents, &len, NULL))
        return false;
    bool ok = (strstr(contents, "mem") != NULL || strstr(contents, "freeze") != NULL);
    g_free(contents);
    return ok;
}

static void emit_prepare_signal(GDBusConnection *conn, const gchar *sig_name, gboolean start) {
    g_dbus_connection_emit_signal(
        conn, NULL, "/org/freedesktop/login1",
        "org.freedesktop.login1.Manager", sig_name,
        g_variant_new("(b)", start), NULL);
}

static gboolean delayed_power_cmd(gpointer user_data) {
    const char *cmd = (const char *)user_data;
    gchar *argv[] = { (gchar *)cmd, NULL };
    g_spawn_async(NULL, argv, NULL, G_SPAWN_DO_NOT_REAP_CHILD, NULL, NULL, NULL, NULL);
    return G_SOURCE_REMOVE;
}

static void lock_before_suspend(void) {
    const char *sock = "/run/user/1000/calico-shell.sock";
    const char *bin  = "/run/current-system/sw/bin/calico-shell";
    struct stat st;
    if (stat(sock, &st) != 0 || !S_ISSOCK(st.st_mode))
        return;
    if (access(bin, X_OK) != 0)
        return;

    pid_t pid = fork();
    if (pid == 0) {
        if (setgid(st.st_gid) != 0 || setuid(st.st_uid) != 0)
            _exit(1);
        setenv("XDG_RUNTIME_DIR", "/run/user/1000", 1);
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            dup2(devnull, STDOUT_FILENO);
            dup2(devnull, STDERR_FILENO);
            if (devnull > 2)
                close(devnull);
        }
        execl(bin, "calico-shell", "lock", "--wait", (char *)NULL);
        _exit(127);
    }
    if (pid < 0)
        return;

    for (int i = 0; i < 45; i++) {
        int status = 0;
        pid_t r = waitpid(pid, &status, WNOHANG);
        if (r == pid || r < 0)
            return;
        usleep(50000);
    }
    kill(pid, SIGKILL);
    (void)waitpid(pid, NULL, 0);
}

static gboolean do_suspend_cb(gpointer user_data) {
    GDBusConnection *conn = G_DBUS_CONNECTION(user_data);
    lock_before_suspend();
    int fd = open("/sys/power/state", O_WRONLY | O_CLOEXEC);
    if (fd >= 0) {
        const char *mode = "mem\n";
        ssize_t r = write(fd, mode, strlen(mode));
        if (r < 0) {
            const char *fallback = "freeze\n";
            (void)write(fd, fallback, strlen(fallback));
        }
        close(fd);
    }
    emit_prepare_signal(conn, "PrepareForSleep", FALSE);
    g_object_unref(conn);
    return G_SOURCE_REMOVE;
}

static gboolean on_inhibitor_hup(gint fd, GIOCondition condition, gpointer user_data) {
    (void)condition;
    (void)user_data;
    close(fd);
    return G_SOURCE_REMOVE;
}

static void handle_login1_call(
    GDBusConnection *connection,
    const gchar *sender,
    const gchar *object_path,
    const gchar *interface_name,
    const gchar *method_name,
    GVariant *parameters,
    GDBusMethodInvocation *invocation,
    gpointer user_data
) {
    (void)sender;
    (void)object_path;
    (void)interface_name;
    (void)parameters;
    (void)user_data;

    if (g_strcmp0(method_name, "CanPowerOff") == 0 ||
        g_strcmp0(method_name, "CanReboot") == 0) {
        g_dbus_method_invocation_return_value(invocation, g_variant_new("(s)", "yes"));
        return;
    }
    if (g_strcmp0(method_name, "CanSuspend") == 0) {
        g_dbus_method_invocation_return_value(
            invocation, g_variant_new("(s)", sys_supports_suspend() ? "yes" : "no"));
        return;
    }
    if (g_strcmp0(method_name, "CanHibernate") == 0 ||
        g_strcmp0(method_name, "CanHybridSleep") == 0 ||
        g_strcmp0(method_name, "CanSuspendThenHibernate") == 0 ||
        g_strcmp0(method_name, "CanRebootToFirmwareSetup") == 0) {
        g_dbus_method_invocation_return_value(invocation, g_variant_new("(s)", "no"));
        return;
    }
    if (g_strcmp0(method_name, "SetRebootToFirmwareSetup") == 0) {
        g_dbus_method_invocation_return_value(invocation, NULL);
        return;
    }
    if (g_strcmp0(method_name, "PowerOff") == 0 ||
        g_strcmp0(method_name, "PowerOffWithFlags") == 0) {
        emit_prepare_signal(connection, "PrepareForShutdown", TRUE);
        g_dbus_method_invocation_return_value(invocation, NULL);
        const char *bin = access("/run/current-system/sw/sbin/poweroff", X_OK) == 0
            ? "/run/current-system/sw/sbin/poweroff"
            : "/run/current-system/sw/bin/poweroff";
        g_timeout_add(120, delayed_power_cmd, (gpointer)bin);
        return;
    }
    if (g_strcmp0(method_name, "Reboot") == 0 ||
        g_strcmp0(method_name, "RebootWithFlags") == 0) {
        emit_prepare_signal(connection, "PrepareForShutdown", TRUE);
        g_dbus_method_invocation_return_value(invocation, NULL);
        const char *bin = access("/run/current-system/sw/sbin/reboot", X_OK) == 0
            ? "/run/current-system/sw/sbin/reboot"
            : "/run/current-system/sw/bin/reboot";
        g_timeout_add(120, delayed_power_cmd, (gpointer)bin);
        return;
    }
    if (g_strcmp0(method_name, "Suspend") == 0 ||
        g_strcmp0(method_name, "SuspendWithFlags") == 0) {
        emit_prepare_signal(connection, "PrepareForSleep", TRUE);
        g_dbus_method_invocation_return_value(invocation, NULL);
        g_timeout_add(80, do_suspend_cb, g_object_ref(connection));
        return;
    }
    if (g_strcmp0(method_name, "Inhibit") == 0) {
        int fds[2] = { -1, -1 };
        if (pipe2(fds, O_CLOEXEC) != 0) {
            g_dbus_method_invocation_return_error(
                invocation, G_DBUS_ERROR, G_DBUS_ERROR_FAILED,
                "pipe2 failed: %s", g_strerror(errno));
            return;
        }
        GError *err = NULL;
        GUnixFDList *fd_list = g_unix_fd_list_new();
        gint idx = g_unix_fd_list_append(fd_list, fds[1], &err);
        close(fds[1]);
        if (idx < 0) {
            close(fds[0]);
            g_object_unref(fd_list);
            g_dbus_method_invocation_return_gerror(invocation, err);
            g_error_free(err);
            return;
        }
        g_unix_fd_add(fds[0], G_IO_HUP | G_IO_ERR | G_IO_NVAL, on_inhibitor_hup, NULL);
        g_dbus_method_invocation_return_value_with_unix_fd_list(
            invocation, g_variant_new("(h)", idx), fd_list);
        g_object_unref(fd_list);
        return;
    }

    g_dbus_method_invocation_return_error(
        invocation, G_DBUS_ERROR, G_DBUS_ERROR_NOT_SUPPORTED,
        "Method %s is not supported without logind", method_name);
}

static GVariant *handle_login1_get_prop(
    GDBusConnection *connection,
    const gchar *sender,
    const gchar *object_path,
    const gchar *interface_name,
    const gchar *property_name,
    GError **error,
    gpointer user_data
) {
    (void)connection;
    (void)sender;
    (void)object_path;
    (void)interface_name;
    (void)error;
    (void)user_data;

    if (g_strcmp0(property_name, "OnExternalPower") == 0)
        return g_variant_new_boolean(TRUE);
    if (g_strcmp0(property_name, "Docked") == 0 ||
        g_strcmp0(property_name, "LidClosed") == 0 ||
        g_strcmp0(property_name, "PreparingForSleep") == 0 ||
        g_strcmp0(property_name, "PreparingForShutdown") == 0)
        return g_variant_new_boolean(FALSE);
    if (g_strcmp0(property_name, "BlockInhibited") == 0 ||
        g_strcmp0(property_name, "DelayInhibited") == 0)
        return g_variant_new_string("");
    return NULL;
}

// --- org.calico.Login: user and session handoff ---
//
// The seat launcher (calico-login-select) writes <dir>/current (owner: this
// process user) with user=, uid=, session= and pid= of the seat session.
// StartSession(user, session, secret) is open only to the uid of that
// session. It checks the password of user with PAM (service calico-login,
// else login), writes <dir>/next and sends SIGTERM to the session leader.
// The launcher then starts the chosen session. Results: "ok", "wrong"
// (PAM refused), "denied", "invalid", "busy", "failed".
// <dir> is /run/calico/login. CALICO_LOGIN_DIR replaces it (tests only).

static const gchar kCalicoLoginXml[] =
    "<node>"
    "  <interface name='org.calico.Login'>"
    "    <method name='CanStartSession'>"
    "      <arg type='s' name='result' direction='out'/>"
    "    </method>"
    "    <method name='StartSession'>"
    "      <arg type='s' name='user' direction='in'/>"
    "      <arg type='s' name='session' direction='in'/>"
    "      <arg type='ay' name='secret' direction='in'/>"
    "      <arg type='s' name='result' direction='out'/>"
    "    </method>"
    "  </interface>"
    "</node>";

static gboolean g_login_only = FALSE;
static gboolean g_login_busy = FALSE;

typedef struct {
    char user[64];
    uid_t uid;
    char session[64];
    pid_t pid;
} LoginCurrent;

typedef struct {
    char user[64];
    char session[64];
    char *secret;
    size_t len;
} LoginJob;

static const char *login_dir(void) {
    const char *d = getenv("CALICO_LOGIN_DIR");
    return (d != NULL && d[0] != '\0') ? d : "/run/calico/login";
}

static gboolean login_valid_id(const char *id) {
    size_t n = strlen(id);
    if (n == 0 || n > 32 || id[0] == '.')
        return FALSE;
    for (size_t i = 0; i < n; i++) {
        char ch = id[i];
        bool ok = (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') ||
                  ch == '.' || ch == '_' || ch == '-';
        if (!ok)
            return FALSE;
    }
    return TRUE;
}

// The state file must belong to the user of this process (root).
static gboolean login_read_current(LoginCurrent *cur) {
    char path[512];
    snprintf(path, sizeof path, "%s/current", login_dir());
    struct stat st;
    if (stat(path, &st) != 0 || st.st_uid != geteuid())
        return FALSE;
    gchar *text = NULL;
    if (!g_file_get_contents(path, &text, NULL, NULL))
        return FALSE;
    memset(cur, 0, sizeof *cur);
    cur->uid = (uid_t)-1;
    gchar **lines = g_strsplit(text, "\n", -1);
    for (gchar **l = lines; *l != NULL; l++) {
        char *eq = strchr(*l, '=');
        if (eq == NULL)
            continue;
        *eq = '\0';
        const char *value = eq + 1;
        if (strcmp(*l, "user") == 0)
            g_strlcpy(cur->user, value, sizeof cur->user);
        else if (strcmp(*l, "session") == 0)
            g_strlcpy(cur->session, value, sizeof cur->session);
        else if (strcmp(*l, "uid") == 0)
            cur->uid = (uid_t)strtoul(value, NULL, 10);
        else if (strcmp(*l, "pid") == 0)
            cur->pid = (pid_t)strtol(value, NULL, 10);
    }
    g_strfreev(lines);
    g_free(text);
    return cur->uid != (uid_t)-1 && cur->pid > 1;
}

static gboolean login_caller_uid(GDBusConnection *conn, const gchar *sender, uid_t *out) {
    GVariant *r = g_dbus_connection_call_sync(
        conn, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
        "GetConnectionUnixUser", g_variant_new("(s)", sender), G_VARIANT_TYPE("(u)"),
        G_DBUS_CALL_FLAGS_NONE, 2000, NULL, NULL);
    if (r == NULL)
        return FALSE;
    guint32 uid = 0;
    g_variant_get(r, "(u)", &uid);
    g_variant_unref(r);
    *out = (uid_t)uid;
    return TRUE;
}

// A regular account: uid in UID_MIN..UID_MAX and a login shell.
static gboolean login_user_ok(const char *user, char *home, size_t home_len) {
    uid_t min = 1000, max = 60000;
    gchar *defs = NULL;
    if (g_file_get_contents("/etc/login.defs", &defs, NULL, NULL)) {
        gchar **lines = g_strsplit(defs, "\n", -1);
        for (gchar **l = lines; *l != NULL; l++) {
            unsigned long v = 0;
            if (sscanf(*l, " UID_MIN %lu", &v) == 1)
                min = (uid_t)v;
            if (sscanf(*l, " UID_MAX %lu", &v) == 1)
                max = (uid_t)v;
        }
        g_strfreev(lines);
        g_free(defs);
    }
    struct passwd *pw = getpwnam(user);
    if (pw == NULL || pw->pw_uid < min || pw->pw_uid > max)
        return FALSE;
    const char *shell = pw->pw_shell;
    if (shell == NULL || shell[0] != '/' || access(shell, X_OK) != 0)
        return FALSE;
    const char *base = strrchr(shell, '/') + 1;
    if (strcmp(base, "nologin") == 0 || strcmp(base, "false") == 0)
        return FALSE;
    g_strlcpy(home, pw->pw_dir != NULL ? pw->pw_dir : "", home_len);
    return TRUE;
}

// The same search path as calico-login-select. "calico" is the built-in
// Calico session of the launcher.
static gboolean login_session_ok(const char *id, const char *user, const char *home) {
    if (strcmp(id, "calico") == 0)
        return TRUE;
    char shares[5][512];
    snprintf(shares[0], sizeof shares[0], "%s/.nix-profile/share", home);
    snprintf(shares[1], sizeof shares[1], "/etc/profiles/per-user/%s/share", user);
    snprintf(shares[2], sizeof shares[2], "/run/current-system/sw/share");
    snprintf(shares[3], sizeof shares[3], "/usr/local/share");
    snprintf(shares[4], sizeof shares[4], "/usr/share");
    for (int i = 0; i < 5; i++) {
        char path[700];
        snprintf(path, sizeof path, "%s/wayland-sessions/%s.desktop", shares[i], id);
        if (access(path, R_OK) == 0)
            return TRUE;
    }
    return FALSE;
}

static int login_conv(int n, const struct pam_message **msg, struct pam_response **resp, void *data) {
    LoginJob *job = data;
    if (n <= 0 || n > PAM_MAX_NUM_MSG)
        return PAM_CONV_ERR;
    struct pam_response *list = calloc((size_t)n, sizeof *list);
    if (list == NULL)
        return PAM_BUF_ERR;
    for (int i = 0; i < n; i++) {
        int style = msg[i]->msg_style;
        if (style != PAM_PROMPT_ECHO_OFF && style != PAM_PROMPT_ECHO_ON)
            continue;
        char *copy = malloc(job->len + 1);
        if (copy == NULL) {
            for (int j = 0; j < i; j++) {
                if (list[j].resp != NULL) {
                    explicit_bzero(list[j].resp, strlen(list[j].resp));
                    free(list[j].resp);
                }
            }
            free(list);
            return PAM_BUF_ERR;
        }
        memcpy(copy, job->secret, job->len);
        copy[job->len] = '\0';
        list[i].resp = copy;
    }
    *resp = list;
    return PAM_SUCCESS;
}

static void login_job_free(gpointer data) {
    LoginJob *job = data;
    if (job->secret != NULL) {
        explicit_bzero(job->secret, job->len);
        free(job->secret);
    }
    g_free(job);
}

static void login_pam_thread(GTask *task, gpointer source, gpointer data, GCancellable *cancel) {
    (void)source;
    (void)cancel;
    LoginJob *job = data;
    const char *service = access("/etc/pam.d/calico-login", F_OK) == 0 ? "calico-login" : "login";
    struct pam_conv conv = {.conv = login_conv, .appdata_ptr = job};
    pam_handle_t *handle = NULL;
    int rc = pam_start(service, job->user, &conv, &handle);
    if (rc == PAM_SUCCESS)
        rc = pam_authenticate(handle, PAM_DISALLOW_NULL_AUTHTOK);
    if (rc == PAM_SUCCESS)
        rc = pam_acct_mgmt(handle, PAM_DISALLOW_NULL_AUTHTOK);
    if (handle != NULL)
        pam_end(handle, rc);
    explicit_bzero(job->secret, job->len);
    g_task_return_int(task, rc);
}

static gboolean login_write_next(const char *user, const char *session) {
    char tmp[512], path[512];
    g_mkdir_with_parents(login_dir(), 0755);
    snprintf(tmp, sizeof tmp, "%s/next.tmp", login_dir());
    snprintf(path, sizeof path, "%s/next", login_dir());
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd < 0)
        return FALSE;
    int n = dprintf(fd, "user=%s\nsession=%s\ntime=%lld\n", user, session, (long long)time(NULL));
    gboolean ok = n > 0 && fsync(fd) == 0;
    close(fd);
    if (!ok || rename(tmp, path) != 0) {
        unlink(tmp);
        return FALSE;
    }
    return TRUE;
}

// End the seat session. The launcher then reads <dir>/next.
static gboolean login_end_session(gpointer data) {
    (void)data;
    LoginCurrent cur;
    if (!login_read_current(&cur))
        return G_SOURCE_REMOVE;
    char proc_path[64];
    snprintf(proc_path, sizeof proc_path, "/proc/%d", (int)cur.pid);
    struct stat st;
    if (stat(proc_path, &st) == 0 && st.st_uid == cur.uid)
        kill(cur.pid, SIGTERM);
    return G_SOURCE_REMOVE;
}

static void login_pam_done(GObject *source, GAsyncResult *res, gpointer data) {
    (void)source;
    GDBusMethodInvocation *invocation = data;
    LoginJob *job = g_task_get_task_data(G_TASK(res));
    int rc = (int)g_task_propagate_int(G_TASK(res), NULL);
    g_login_busy = FALSE;
    const char *result = "failed";
    if (rc == PAM_SUCCESS) {
        if (login_write_next(job->user, job->session)) {
            result = "ok";
            g_timeout_add(400, login_end_session, NULL);
        }
    } else if (rc == PAM_AUTH_ERR || rc == PAM_USER_UNKNOWN || rc == PAM_MAXTRIES ||
               rc == PAM_CRED_INSUFFICIENT) {
        result = "wrong";
    }
    fprintf(stderr, "calico-login1-shim: StartSession user=%s session=%s: %s\n", job->user, job->session,
            result);
    g_dbus_method_invocation_return_value(invocation, g_variant_new("(s)", result));
}

static void handle_calico_login_call(GDBusConnection *connection, const gchar *sender, const gchar *object_path,
                                     const gchar *interface_name, const gchar *method_name,
                                     GVariant *parameters, GDBusMethodInvocation *invocation,
                                     gpointer user_data) {
    (void)object_path;
    (void)interface_name;
    (void)user_data;
    LoginCurrent cur;
    uid_t caller = (uid_t)-1;
    gboolean allowed = login_read_current(&cur) && login_caller_uid(connection, sender, &caller) &&
                       caller == cur.uid;
    if (g_strcmp0(method_name, "CanStartSession") == 0) {
        g_dbus_method_invocation_return_value(invocation, g_variant_new("(s)", allowed ? "yes" : "no"));
        return;
    }
    if (g_strcmp0(method_name, "StartSession") != 0) {
        g_dbus_method_invocation_return_error(invocation, G_DBUS_ERROR, G_DBUS_ERROR_UNKNOWN_METHOD,
                                              "Unknown method %s", method_name);
        return;
    }
    const gchar *user = NULL;
    const gchar *session = NULL;
    GVariant *secret = NULL;
    g_variant_get(parameters, "(&s&s@ay)", &user, &session, &secret);
    gsize len = 0;
    const guint8 *bytes = g_variant_get_fixed_array(secret, &len, 1);
    char home[512] = "";
    const char *result = NULL;
    if (!allowed)
        result = "denied";
    else if (g_login_busy)
        result = "busy";
    else if (strlen(user) >= 64 || len == 0 || len > 4096 || !login_valid_id(session) ||
             !login_user_ok(user, home, sizeof home) || !login_session_ok(session, user, home))
        result = "invalid";
    if (result != NULL) {
        g_variant_unref(secret);
        g_dbus_method_invocation_return_value(invocation, g_variant_new("(s)", result));
        return;
    }
    LoginJob *job = g_new0(LoginJob, 1);
    g_strlcpy(job->user, user, sizeof job->user);
    g_strlcpy(job->session, session, sizeof job->session);
    job->secret = malloc(len);
    if (job->secret == NULL) {
        g_variant_unref(secret);
        login_job_free(job);
        g_dbus_method_invocation_return_value(invocation, g_variant_new("(s)", "failed"));
        return;
    }
    memcpy(job->secret, bytes, len);
    job->len = len;
    g_variant_unref(secret);
    g_login_busy = TRUE;
    GTask *task = g_task_new(NULL, NULL, login_pam_done, invocation);
    g_task_set_task_data(task, job, login_job_free);
    g_task_run_in_thread(task, login_pam_thread);
    g_object_unref(task);
}

static gboolean register_xml(GDBusConnection *connection, const gchar *xml, const gchar *path,
                             const GDBusInterfaceVTable *vtable) {
    GError *err = NULL;
    GDBusNodeInfo *node = g_dbus_node_info_new_for_xml(xml, &err);
    if (node == NULL) {
        fprintf(stderr, "calico-login1-shim: XML parse error: %s\n", err->message);
        g_error_free(err);
        return FALSE;
    }
    guint reg = g_dbus_connection_register_object(connection, path, node->interfaces[0], vtable, NULL, NULL, &err);
    g_dbus_node_info_unref(node);
    if (reg == 0) {
        fprintf(stderr, "calico-login1-shim: register_object failed: %s\n", err->message);
        g_error_free(err);
        return FALSE;
    }
    return TRUE;
}

static void on_bus_acquired(GDBusConnection *connection, const gchar *name, gpointer user_data) {
    (void)name;
    (void)user_data;
    static const GDBusInterfaceVTable vtable = {
        .method_call = handle_login1_call,
        .get_property = handle_login1_get_prop,
        .set_property = NULL,
    };
    static const GDBusInterfaceVTable login_vtable = {
        .method_call = handle_calico_login_call,
        .get_property = NULL,
        .set_property = NULL,
    };
    gboolean ok = register_xml(connection, kCalicoLoginXml, "/org/calico/Login", &login_vtable);
    if (ok && !g_login_only)
        ok = register_xml(connection, kLogin1ManagerXml, "/org/freedesktop/login1", &vtable);
    if (!ok)
        g_main_loop_quit(g_loop);
}

static void on_name_lost(GDBusConnection *connection, const gchar *name, gpointer user_data) {
    (void)connection;
    (void)user_data;
    fprintf(stderr, "calico-login1-shim: lost or could not acquire D-Bus name %s\n", name);
    if (g_loop != NULL)
        g_main_loop_quit(g_loop);
}

// --login-only: only org.calico.Login (for systems where elogind owns
// org.freedesktop.login1).
int main(int argc, char **argv) {
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--login-only") == 0)
            g_login_only = TRUE;
    }
    g_loop = g_main_loop_new(NULL, FALSE);
    g_unix_signal_add(SIGTERM, on_signal_quit, NULL);
    g_unix_signal_add(SIGINT, on_signal_quit, NULL);

    guint login_id = g_bus_own_name(
        G_BUS_TYPE_SYSTEM,
        "org.calico.Login",
        G_BUS_NAME_OWNER_FLAGS_NONE,
        on_bus_acquired,
        NULL,
        on_name_lost,
        NULL,
        NULL);
    guint owner_id = 0;
    if (!g_login_only) {
        owner_id = g_bus_own_name(
            G_BUS_TYPE_SYSTEM,
            "org.freedesktop.login1",
            G_BUS_NAME_OWNER_FLAGS_REPLACE,
            NULL,
            NULL,
            on_name_lost,
            NULL,
            NULL);
    }

    g_main_loop_run(g_loop);
    if (owner_id != 0)
        g_bus_unown_name(owner_id);
    g_bus_unown_name(login_id);
    g_main_loop_unref(g_loop);
    return 0;
}
