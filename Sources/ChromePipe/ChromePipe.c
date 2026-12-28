#include "ChromePipe.h"
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// Keep our pipes above the descriptors reserved by Chrome even in a cold GUI launch.
static int make_pipe(int ends[2]) {
    int raw[2];
    if (pipe(raw)) return errno;
    int error = 0;
    for (int i = 0; i < 2; ++i) {
        if (!error) {
            int d = fcntl(raw[i], F_DUPFD_CLOEXEC, 10);
            if (d == -1) error = errno; else ends[i] = d;
        }
        close(raw[i]);
    }
    return error;
}

int sd_chrome_open(const char *executable, const char *profile, const char *language, SDChromeProcess *child) {
    char *dir = NULL, *lang = NULL;
    if (asprintf(&dir, "--user-data-dir=%s", profile) < 0) return ENOMEM;
    if (asprintf(&lang, "--lang=%s", language) < 0) { free(dir); return ENOMEM; }
    char *args[] = {
        (char *)executable, "--headless", "--remote-debugging-pipe", dir, lang,
        "--no-first-run", "--no-default-browser-check", "--disable-extensions",
        "--disable-background-networking", "--disable-sync", "--disable-component-update",
        "--disable-default-apps", "--disable-session-crashed-bubble",
        "--disable-features=Translate,MediaRouter", "--force-color-profile=srgb",
        "--force-device-scale-factor=2",
        "--disk-cache-size=33554432", "--window-size=1100,760", "about:blank", NULL
    };
    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attrs;
    int input[2] = {-1, -1}, output[2] = {-1, -1};
    int initialized = 0, attributes = 0, error = 0;
    pid_t pid = 0;
    #define CHECK(value) do { error = (value); if (error) goto done; } while (0)
    CHECK(make_pipe(input));
    CHECK(make_pipe(output));
    // EPIPE must be a recoverable error when a preview closes during input.
    if (fcntl(input[1], F_SETNOSIGPIPE, 1) == -1) { error = errno; goto done; }
    CHECK(posix_spawn_file_actions_init(&actions));
    initialized = 1;
    CHECK(posix_spawnattr_init(&attrs));
    attributes = 1;
    CHECK(posix_spawnattr_setflags(&attrs, POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP));
    CHECK(posix_spawnattr_setpgroup(&attrs, 0));
    CHECK(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0));
    CHECK(posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0));
    CHECK(posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0));
    CHECK(posix_spawn_file_actions_adddup2(&actions, input[0], 3));
    CHECK(posix_spawn_file_actions_adddup2(&actions, output[1], 4));
    CHECK(posix_spawn(&pid, executable, &actions, &attrs, args, NULL));
    *child = (SDChromeProcess){pid, input[1], output[0]};
    input[1] = output[0] = -1;
done:
    if (initialized) posix_spawn_file_actions_destroy(&actions);
    if (attributes) posix_spawnattr_destroy(&attrs);
    for (int i = 0; i < 2; ++i) {
        if (input[i] != -1) close(input[i]);
        if (output[i] != -1) close(output[i]);
    }
    free(dir);
    free(lang);
    return error;
    #undef CHECK
}

int sd_chrome_write(int fd, const void *data, size_t size) {
    while (size) {
        ssize_t written = write(fd, data, size);
        if (written < 0 && errno == EINTR) continue;
        if (written <= 0) return errno ? errno : EPIPE;
        data = (const char *)data + written;
        size -= (size_t)written;
    }
    return 0;
}
