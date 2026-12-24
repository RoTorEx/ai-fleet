// A stand-in for the app in the installer's test. Files beside it in Resources set its behaviour:
//   log-path      where it notes what happened to it
//   version       the word it notes at its start
//   handles-term  it quits cleanly on TERM, like versions that declare AIFleetQuitsOnTERM
//   deaf          it ignores every request to quit
//   crash         it ends at once with an error, like a version that fails to start
// USR1 stands for the system's quit request, which the test's osascript sends.
#include <libgen.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static char resources[PATH_MAX];
static volatile sig_atomic_t asked = 0;

static int has(const char *name) {
    char path[PATH_MAX];
    snprintf(path, sizeof path, "%s/%s", resources, name);
    return access(path, F_OK) == 0;
}

static void word(const char *name, char *out, size_t size) {
    char path[PATH_MAX];
    snprintf(path, sizeof path, "%s/%s", resources, name);
    out[0] = 0;
    FILE *file = fopen(path, "r");
    if (!file) return;
    if (fgets(out, (int)size, file)) out[strcspn(out, "\n")] = 0;
    fclose(file);
}

static void note(const char *what) {
    char log[PATH_MAX], version[64];
    word("log-path", log, sizeof log);
    word("version", version, sizeof version);
    FILE *file = fopen(log, "a");
    if (!file) return;
    fprintf(file, "%s %s\n", what, version);
    fclose(file);
}

static void on_signal(int number) { asked = number; }

int main(void) {
    char executable[PATH_MAX], real[PATH_MAX];
    uint32_t size = sizeof executable;
    if (_NSGetExecutablePath(executable, &size) != 0 || !realpath(executable, real)) return 2;
    snprintf(resources, sizeof resources, "%s/../Resources", dirname(real));
    if (has("crash")) { note("crashed"); return 1; }
    note("started");
    if (has("deaf")) {
        signal(SIGUSR1, SIG_IGN);
        signal(SIGTERM, SIG_IGN);
    } else {
        signal(SIGUSR1, on_signal);
        if (has("handles-term")) signal(SIGTERM, on_signal);
    }
    // The stand-in ends by itself after a minute, so a test that stops early leaves nothing behind.
    for (int i = 0; i < 600 && !asked; i++) usleep(100000);
    if (asked == SIGUSR1) note("quit-on-request");
    if (asked == SIGTERM) note("quit-on-term");
    return 0;
}
