#pragma once

#include <stdbool.h>
#include <stdint.h>
#include <sys/types.h>

typedef struct {
    uint32_t user, nice, system, idle;
} SBCPU;

typedef struct {
    uint64_t physical, used, wired, compressed, swap;
    bool has_vm, has_swap;
} SBMemory;

typedef struct {
    uint64_t inbound, outbound, identity;
    bool valid;
} SBIO;

typedef struct {
    int32_t pid, ppid, state, threads;
    uint32_t uid;
    uint64_t started_seconds, started_microseconds;
    uint64_t cpu_ns, footprint, rss, read, written;
    bool has_identity, has_rusage, has_task;
    char name[64];
} SBProcess;

bool sb_cpu(SBCPU *out);
SBMemory sb_memory(bool include_swap);
int sb_pressure(void);
SBIO sb_network(void);
SBIO sb_disk(void);
int32_t *sb_process_ids(int *count);
int32_t *sb_child_ids(int32_t parent, int *count);
SBProcess sb_process(int32_t pid, bool include_task);
char *sb_command(int32_t pid, size_t *bytes, int *error);
char *sb_path(int32_t pid);
char *sb_user(uint32_t uid);

char *sb_chrome_socket_path(void);
int sb_listen_chrome(const char *path);
int sb_connect_chrome(const char *path);
bool sb_verify_local_peer(int descriptor);
