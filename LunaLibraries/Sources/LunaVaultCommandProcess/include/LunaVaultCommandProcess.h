#pragma once

#include <sys/types.h>

int luna_command_spawn(const char *path, char *const argv[], char *const envp[],
                       const char *cwd, pid_t *pid, int outputs[2]);
int luna_terminal_spawn(const char *path, char *const argv[], char *const envp[],
                        const char *cwd, unsigned short columns, unsigned short rows,
                        pid_t *pid, int *master);
int luna_terminal_resize(int master, unsigned short columns, unsigned short rows);
void luna_command_signal(pid_t pid, int master, int signal_number);
void luna_command_exit(int status, int *code, int *signal_number);
