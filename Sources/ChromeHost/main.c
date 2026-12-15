#include <SystemMetrics.h>
#include <errno.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "Origin.h"

static bool forward(int input, int output) {
    char buffer[4096];
    ssize_t length;
    do { length = read(input, buffer, sizeof(buffer)); } while (length < 0 && errno == EINTR);
    if (length <= 0) return false;

    for (ssize_t offset = 0; offset < length;) {
        ssize_t written = write(output, buffer + offset, (size_t)(length - offset));
        if (written < 0 && errno == EINTR) continue;
        if (written <= 0) return false;
        offset += written;
    }
    return true;
}

int main(int argc, char **argv) {
    if (argc < 2 || strcmp(argv[1], SUGAR_CHROME_ORIGIN) != 0) return 2;
    signal(SIGPIPE, SIG_IGN);
    char *path = sb_chrome_socket_path();
    int connection = path ? sb_connect_chrome(path) : -1;
    free(path);
    if (connection < 0 || !sb_verify_local_peer(connection)) {
        if (connection >= 0) close(connection);
        fprintf(stderr, "Open SugarBalloon's Chrome cleanup panel and reconnect.\n");
        return 1;
    }

    struct pollfd endpoints[2] = {{STDIN_FILENO, POLLIN, 0}, {connection, POLLIN, 0}};
    for (;;) {
        int status = poll(endpoints, 2, -1);
        if (status < 0 && errno == EINTR) continue;
        if (status <= 0) break;
        if ((endpoints[0].revents & POLLIN) && !forward(STDIN_FILENO, connection)) break;
        if ((endpoints[1].revents & POLLIN) && !forward(connection, STDOUT_FILENO)) break;
        if ((endpoints[0].revents | endpoints[1].revents) & (POLLHUP | POLLERR | POLLNVAL)) break;
    }
    close(connection);
    return 0;
}
