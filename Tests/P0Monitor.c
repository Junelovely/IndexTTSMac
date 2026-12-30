// External sampler. The parent's only target is its own unreaped child.
#include <libproc.h>
#include <sys/resource.h>
#include <sys/sysctl.h>
#include <stdint.h>

int snapshot(int pid, uint64_t *out) {
    struct rusage_info_v4 r = {0};
    int pressure = 0;
    size_t size = sizeof(pressure);
    if (sysctlbyname("kern.memorystatus_vm_pressure_level",&pressure,&size,NULL,0))
        return -1;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&r))
        return 0;
    out[0] = r.ri_phys_footprint;
    out[1] = r.ri_lifetime_max_phys_footprint;
    out[2] = r.ri_pageins;
    out[3] = r.ri_resident_size;
    out[4] = pressure;
    return 1;
}
