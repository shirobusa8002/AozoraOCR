// Keep the inference child alive only while the app holds stdin open.
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static volatile sig_atomic_t stopping = 0;
static void stop(int signal_number) { (void) signal_number; stopping = 1; }

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "Usage: inference-supervisor executable [args...]\n"); return 2; }
    signal(SIGTERM, stop); signal(SIGINT, stop); signal(SIGHUP, stop);
    pid_t child = fork();
    if (child < 0) { perror("fork"); return 1; }
    if (child == 0) {
        signal(SIGTERM, SIG_DFL); signal(SIGINT, SIG_DFL); signal(SIGHUP, SIG_DFL);
        int input = open("/dev/null", O_RDONLY);
        if (input < 0 || dup2(input, STDIN_FILENO) < 0) _exit(126);
        if (input != STDIN_FILENO) close(input);
        execv(argv[1], argv + 1);
        perror("execv"); _exit(127);
    }
    int status = 0;
    while (!stopping) {
        pid_t result = waitpid(child, &status, WNOHANG);
        if (result == child) return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
        if (result < 0 && errno != EINTR) return 1;
        struct pollfd input = { .fd = STDIN_FILENO, .events = POLLIN | POLLHUP };
        if (poll(&input, 1, 100) > 0 && (input.revents & (POLLIN | POLLHUP | POLLERR | POLLNVAL))) {
            char buffer[64];
            if (read(STDIN_FILENO, buffer, sizeof(buffer)) <= 0) stopping = 1;
        }
    }
    kill(child, SIGTERM);
    struct timespec delay = { .tv_sec = 0, .tv_nsec = 100000000 };
    for (int i = 0; i < 30; ++i) {
        if (waitpid(child, &status, WNOHANG) == child) return 0;
        nanosleep(&delay, NULL);
    }
    kill(child, SIGKILL);
    while (waitpid(child, &status, 0) < 0 && errno == EINTR) {}
    return 0;
}
