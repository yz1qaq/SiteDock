#pragma once
#include <sys/types.h>

// Chrome's private debugging pipe uses fd 3 for commands and fd 4 for replies.
// No TCP listener, debugging port, or connection to an existing Chrome instance.
typedef struct {
    pid_t pid;
    int writer;
    int reader;
} SDChromeProcess;
int sd_chrome_open(const char *executable, const char *profile, const char *language, SDChromeProcess *child);
int sd_chrome_write(int fd, const void *data, size_t size);
