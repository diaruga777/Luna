#define _DARWIN_C_SOURCE
#include "LunaVaultCommandProcess.h"
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <unistd.h>
#include <util.h>

static void close_pair(int fds[2]) {
    for (int i = 0; i < 2; i++) {
        if (fds[i] >= 0) close(fds[i]);
    }
}

int luna_command_spawn(const char *path, char *const argv[], char *const envp[],
                       const char *cwd, pid_t *pid, int outputs[2]) {
    int out[2] = {-1, -1}, err[2] = {-1, -1};
    posix_spawn_file_actions_t actions = NULL;
    posix_spawnattr_t attrs = NULL;
    int result = 0;
    if (pipe(out) || pipe(err)) {
        result = errno;
        goto done;
    }
    sigset_t empty, defaults;
    sigemptyset(&empty);
    sigfillset(&defaults);
    if ((result = posix_spawn_file_actions_init(&actions)) ||
        (result = posix_spawnattr_init(&attrs)) ||
        (result = posix_spawnattr_setflags(&attrs, POSIX_SPAWN_SETPGROUP |
                    POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT)) ||
        (result = posix_spawnattr_setpgroup(&attrs, 0)) ||
        (result = posix_spawnattr_setsigmask(&attrs, &empty)) ||
        (result = posix_spawnattr_setsigdefault(&attrs, &defaults)) ||
        (result = posix_spawn_file_actions_addchdir_np(&actions, cwd)) ||
        (result = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)) ||
        (result = posix_spawn_file_actions_adddup2(&actions, out[1], STDOUT_FILENO)) ||
        (result = posix_spawn_file_actions_adddup2(&actions, err[1], STDERR_FILENO))) goto done;
    result = posix_spawn(pid, path, &actions, &attrs, argv, envp);
    if (!result) {
        outputs[0] = out[0]; out[0] = -1;
        outputs[1] = err[0]; err[0] = -1;
    }
done:
    if (actions) posix_spawn_file_actions_destroy(&actions);
    if (attrs) posix_spawnattr_destroy(&attrs);
    close_pair(out);
    close_pair(err);
    return result;
}

int luna_terminal_spawn(const char *path, char *const argv[], char *const envp[],
                        const char *cwd, unsigned short columns, unsigned short rows,
                        pid_t *pid, int *master) {
    struct winsize size = {.ws_row = rows, .ws_col = columns};
    int maximum_fd = getdtablesize();
    pid_t child = forkpty(master, NULL, NULL, &size);
    if (child < 0) return errno;
    if (child == 0) {
        // This branch runs between fork and exec in a multithreaded process.
        // Only use async-signal-safe C calls and preallocated arguments here.
        sigset_t mask;
        sigemptyset(&mask);
        sigprocmask(SIG_SETMASK, &mask, NULL);
        signal(SIGPIPE, SIG_DFL);
        signal(SIGCHLD, SIG_DFL);
        signal(SIGINT, SIG_DFL);
        signal(SIGTTOU, SIG_DFL);
        signal(SIGTTIN, SIG_DFL);
        signal(SIGTSTP, SIG_DFL);
        for (int fd = 3; fd < maximum_fd; fd++) close(fd);
        if (chdir(cwd) != 0) _exit(126);
        execve(path, argv, envp);
        _exit(127);
    }
    *pid = child;
    fcntl(*master, F_SETFD, FD_CLOEXEC);
    fcntl(*master, F_SETFL, O_NONBLOCK);
    return 0;
}

int luna_terminal_resize(int master, unsigned short columns, unsigned short rows) {
    struct winsize size = {.ws_row = rows, .ws_col = columns};
    return ioctl(master, TIOCSWINSZ, &size);
}

void luna_command_signal(pid_t pid, int master, int signal_number) {
    if (master >= 0) {
        pid_t foreground = tcgetpgrp(master);
        if (foreground > 0 && foreground != pid) kill(-foreground, signal_number);
    }
    // forkpty's child may not have called setsid yet.
    if (kill(-pid, signal_number) == -1 && errno == ESRCH) kill(pid, signal_number);
}

void luna_command_exit(int status, int *code, int *signal_number) {
    *code = WIFEXITED(status) ? WEXITSTATUS(status) : -1;
    *signal_number = WIFSIGNALED(status) ? WTERMSIG(status) : 0;
}
