#include "SystemMetrics.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/storage/IOBlockStorageDriver.h>
#include <errno.h>
#include <libproc.h>
#include <mach/mach.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <net/if_types.h>
#include <net/route.h>
#include <pwd.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <sys/proc_info.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/sysctl.h>

bool sb_cpu(SBCPU *out) {
    host_cpu_load_info_data_t load;
    mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    mach_port_t host = mach_host_self();
    kern_return_t status = host_statistics(host, HOST_CPU_LOAD_INFO, (host_info_t)&load, &count);
    mach_port_deallocate(mach_task_self(), host);
    if (status != KERN_SUCCESS) return false;
    *out = (SBCPU){load.cpu_ticks[CPU_STATE_USER], load.cpu_ticks[CPU_STATE_NICE],
                   load.cpu_ticks[CPU_STATE_SYSTEM], load.cpu_ticks[CPU_STATE_IDLE]};
    return true;
}

SBMemory sb_memory(bool include_swap) {
    SBMemory out = {0};
    size_t size = sizeof(out.physical);
    sysctlbyname("hw.memsize", &out.physical, &size, NULL, 0);
    vm_statistics64_data_t vm = {0};
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    mach_port_t host = mach_host_self();
    if (host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &count) == KERN_SUCCESS) {
        out.has_vm = true;
        out.wired = (uint64_t)vm.wire_count * vm_kernel_page_size;
        out.compressed = (uint64_t)vm.compressor_page_count * vm_kernel_page_size;
        // Exclude purgeable anonymous pages and file cache from in-use RAM.
        uint64_t app_pages = vm.internal_page_count > vm.purgeable_count ?
            vm.internal_page_count - vm.purgeable_count : 0;
        out.used = app_pages * vm_kernel_page_size + out.wired + out.compressed;
    }
    mach_port_deallocate(mach_task_self(), host);
    if (!include_swap) return out;
    struct xsw_usage swap = {0};
    size = sizeof(swap);
    if (sysctlbyname("vm.swapusage", &swap, &size, NULL, 0) == 0) {
        out.has_swap = true;
        out.swap = swap.xsu_used;
    }
    return out;
}

int sb_pressure(void) {
    int pressure = 0;
    size_t size = sizeof(pressure);
    if (sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &size, NULL, 0) != 0) return 0;
    return pressure;
}

SBIO sb_network(void) {
    SBIO out = {0};
    int mib[] = {CTL_NET, PF_ROUTE, 0, AF_UNSPEC, NET_RT_IFLIST2, 0};
    size_t length = 0;
    if (sysctl(mib, 6, NULL, &length, NULL, 0) != 0 || length == 0) return out;
    unsigned char *buffer = malloc(length);
    if (!buffer) return out;
    if (sysctl(mib, 6, buffer, &length, NULL, 0) != 0) {
        free(buffer);
        return out;
    }

    for (size_t offset = 0; length - offset >= sizeof(struct if_msghdr);) {
        struct if_msghdr header;
        memcpy(&header, buffer + offset, sizeof(header));
        if (header.ifm_msglen < sizeof(uint16_t) + 2 || header.ifm_msglen > length - offset) break;
        const unsigned char *entry = buffer + offset;
        offset += header.ifm_msglen;
        if (header.ifm_version != RTM_VERSION || header.ifm_type != RTM_IFINFO2 ||
            header.ifm_msglen < sizeof(struct if_msghdr2) + offsetof(struct sockaddr_dl, sdl_data) + 2) continue;
        struct if_msghdr2 counters;
        memcpy(&counters, entry, sizeof(counters));
        if (!(counters.ifm_addrs & RTA_IFP) || !(counters.ifm_flags & IFF_RUNNING) ||
            (counters.ifm_flags & IFF_LOOPBACK)) continue;
        struct sockaddr_dl link = {0};
        size_t available = header.ifm_msglen - sizeof(counters);
        memcpy(&link, entry + sizeof(counters), available < sizeof(link) ? available : sizeof(link));
        // Count the Ethernet and Wi-Fi interface once, beneath any tunnel.
        if (link.sdl_family != AF_LINK || link.sdl_nlen < 2 || link.sdl_type != IFT_ETHER ||
            memcmp(link.sdl_data, "en", 2) != 0) continue;
        out.valid = true;
        out.identity += (uint64_t)counters.ifm_index * 0x9e3779b97f4a7c15ULL;
        out.inbound += counters.ifm_data.ifi_ibytes;
        out.outbound += counters.ifm_data.ifi_obytes;
    }
    free(buffer);
    return out;
}

SBIO sb_disk(void) {
    SBIO out = {0};
    io_iterator_t iterator;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator)
        != KERN_SUCCESS) return out;
    io_service_t service;
    while ((service = IOIteratorNext(iterator))) {
        CFTypeRef stats = IORegistryEntryCreateCFProperty(service, CFSTR(kIOBlockStorageDriverStatisticsKey),
                                                            kCFAllocatorDefault, 0);
        uint64_t identity = 0;
        if (stats && CFGetTypeID(stats) == CFDictionaryGetTypeID() &&
            IORegistryEntryGetRegistryEntryID(service, &identity) == KERN_SUCCESS) {
            CFNumberRef reads = CFDictionaryGetValue(stats, CFSTR(kIOBlockStorageDriverStatisticsBytesReadKey));
            CFNumberRef writes = CFDictionaryGetValue(stats, CFSTR(kIOBlockStorageDriverStatisticsBytesWrittenKey));
            int64_t inbound, outbound;
            if (reads && writes && CFGetTypeID(reads) == CFNumberGetTypeID() &&
                CFGetTypeID(writes) == CFNumberGetTypeID() &&
                CFNumberGetValue(reads, kCFNumberSInt64Type, &inbound) &&
                CFNumberGetValue(writes, kCFNumberSInt64Type, &outbound) && inbound >= 0 && outbound >= 0) {
                out.valid = true;
                out.identity += identity * 0x9e3779b97f4a7c15ULL;
                out.inbound += (uint64_t)inbound;
                out.outbound += (uint64_t)outbound;
            }
        }
        if (stats) CFRelease(stats);
        IOObjectRelease(service);
    }
    IOObjectRelease(iterator);
    return out;
}

int32_t *sb_process_ids(int *count) {
    *count = 0;
    int total = proc_listallpids(NULL, 0);
    if (total <= 0) return NULL;
    int capacity = total + 128;
    while (capacity < 1024 * 1024) {
        int32_t *ids = malloc((size_t)capacity * sizeof(*ids));
        if (!ids) return NULL;
        int listed = proc_listallpids(ids, capacity * (int)sizeof(*ids));
        if (listed > 0 && listed < capacity) {
            *count = listed;
            return ids;
        }
        free(ids);
        if (listed <= 0) return NULL;
        capacity *= 2;
    }
    return NULL;
}

SBProcess sb_process(int32_t pid, bool include_task) {
    SBProcess out = {.pid = pid};
    struct proc_taskallinfo all = {0};
    struct proc_bsdinfo bsd = {0};
    if (include_task && proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &all, sizeof(all)) == sizeof(all)) {
        bsd = all.pbsd;
        out.threads = all.ptinfo.pti_threadnum;
        out.has_task = true;
        out.has_identity = true;
    } else {
        out.has_identity = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, sizeof(bsd)) == sizeof(bsd);
    }
    if (out.has_identity) {
        out.uid = bsd.pbi_uid;
        out.ppid = bsd.pbi_ppid;
        out.state = bsd.pbi_status;
        out.started_seconds = bsd.pbi_start_tvsec;
        out.started_microseconds = bsd.pbi_start_tvusec;
        strlcpy(out.name, bsd.pbi_name[0] ? bsd.pbi_name : bsd.pbi_comm, sizeof(out.name));
        struct rusage_info_v2 usage = {0};
        if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&usage) == 0) {
            out.has_rusage = true;
            out.cpu_ns = usage.ri_user_time + usage.ri_system_time;
            out.footprint = usage.ri_phys_footprint;
            out.rss = usage.ri_resident_size;
            out.read = usage.ri_diskio_bytesread;
            out.written = usage.ri_diskio_byteswritten;
        }
    } else {
        proc_name(pid, out.name, sizeof(out.name));
    }
    return out;
}

char *sb_command(int32_t pid, size_t *bytes, int *error) {
    int limit = 0;
    size_t length = sizeof(limit);
    if (sysctlbyname("kern.argmax", &limit, &length, NULL, 0) != 0 || limit < 4) {
        *error = EIO;
        return NULL;
    }
    char *buffer = malloc((size_t)limit);
    if (!buffer) {
        *error = ENOMEM;
        return NULL;
    }
    int key[3] = {CTL_KERN, KERN_PROCARGS2, pid};
    *bytes = (size_t)limit;
    if (sysctl(key, 3, buffer, bytes, NULL, 0) != 0) {
        *error = errno;
        free(buffer);
        return NULL;
    }
    *error = 0;
    return buffer;
}

char *sb_path(int32_t pid) {
    char buffer[PROC_PIDPATHINFO_MAXSIZE] = {0};
    if (proc_pidpath(pid, buffer, sizeof(buffer)) <= 0) return NULL;
    return strdup(buffer);
}

char *sb_user(uint32_t uid) {
    struct passwd found;
    struct passwd *result = NULL;
    char buffer[16384];
    if (getpwuid_r(uid, &found, buffer, sizeof(buffer), &result) != 0 || !result) return NULL;
    return strdup(found.pw_name);
}

int32_t *sb_child_ids(int32_t parent, int *count) {
    *count = 0;
    int capacity = 32;
    while (capacity <= 65536) {
        int32_t *ids = malloc((size_t)capacity * sizeof(*ids));
        if (!ids) {
            *count = -1;
            return NULL;
        }
        int listed = proc_listchildpids(parent, ids, capacity * (int)sizeof(*ids));
        if (listed >= 0 && listed < capacity) {
            *count = listed;
            return ids;
        }
        free(ids);
        if (listed < 0) break;
        capacity *= 2;
    }
    *count = -1;
    return NULL;
}

#include <fcntl.h>
#include <stdio.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

char *sb_chrome_socket_path(void) {
    struct sockaddr_un address;
    char temporary[sizeof(address.sun_path)];
    size_t size = confstr(_CS_DARWIN_USER_TEMP_DIR, temporary, sizeof(temporary));
    if (!size || size > sizeof(temporary)) return NULL;
    char *path = NULL;
    int written = asprintf(&path, "%sSBChrome.sock", temporary);
    if (written < 0 || (size_t)written >= sizeof(address.sun_path)) {
        free(path);
        return NULL;
    }
    return path;
}

static bool chrome_address(struct sockaddr_un *address, const char *path) {
    memset(address, 0, sizeof(*address));
    address->sun_family = AF_UNIX;
    if (strlcpy(address->sun_path, path, sizeof(address->sun_path)) >= sizeof(address->sun_path)) {
        errno = ENAMETOOLONG;
        return false;
    }
    address->sun_len = SUN_LEN(address);
    return true;
}

int sb_listen_chrome(const char *path) {
    struct sockaddr_un address;
    if (!chrome_address(&address, path)) return -1;
    int descriptor = socket(AF_UNIX, SOCK_STREAM, 0);
    if (descriptor < 0) return -1;

    struct stat metadata;
    if (lstat(path, &metadata) == 0) {
        if (!S_ISSOCK(metadata.st_mode) || metadata.st_uid != getuid()) {
            close(descriptor);
            errno = EEXIST;
            return -1;
        }
        int previous = sb_connect_chrome(path);
        if (previous >= 0) {
            close(previous);
            close(descriptor);
            errno = EADDRINUSE;
            return -1;
        }
        if (errno != ECONNREFUSED || unlink(path) != 0) {
            close(descriptor);
            return -1;
        }
    }
    if (bind(descriptor, (struct sockaddr *)&address, address.sun_len) != 0) {
        close(descriptor);
        return -1;
    }
    if (chmod(path, S_IRUSR | S_IWUSR) != 0 || listen(descriptor, 4) != 0 ||
        fcntl(descriptor, F_SETFL, O_NONBLOCK) != 0) {
        int saved = errno;
        close(descriptor);
        unlink(path);
        errno = saved;
        return -1;
    }
    return descriptor;
}

int sb_connect_chrome(const char *path) {
    struct sockaddr_un address;
    if (!chrome_address(&address, path)) return -1;
    int descriptor = socket(AF_UNIX, SOCK_STREAM, 0);
    if (descriptor < 0) return -1;
    if (connect(descriptor, (struct sockaddr *)&address, address.sun_len) != 0) {
        int saved = errno;
        close(descriptor);
        errno = saved;
        return -1;
    }
    return descriptor;
}

bool sb_verify_local_peer(int descriptor) {
    uid_t uid;
    gid_t gid;
    return getpeereid(descriptor, &uid, &gid) == 0 && uid == getuid();
}
