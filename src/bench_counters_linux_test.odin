#+build linux
package kuraokami

import "core:sys/linux"
import "core:sys/posix"

Counter_Fd :: linux.Fd
CYCLES, INSTRS, BR_MISS :: linux.Perf_Hardware_Id.CPU_CYCLES, linux.Perf_Hardware_Id.INSTRUCTIONS, linux.Perf_Hardware_Id.BRANCH_MISSES

counter_open :: proc(id: linux.Perf_Hardware_Id) -> Counter_Fd {
	attr := linux.Perf_Event_Attr{type = .HARDWARE, size = size_of(linux.Perf_Event_Attr)}
	attr.config.hw = id
	attr.flags = {.Exclude_Kernel, .Exclude_HV}
	fd, err := linux.perf_event_open(&attr, 0, -1, -1)
	return fd if err == .NONE else -1
}

counter_read :: proc(fd: Counter_Fd) -> u64 {
	if fd < 0 do return 0
	v: u64
	linux.read(fd, ([^]u8)(&v)[:8])
	return v
}

counter_close :: proc(fd: Counter_Fd) {if fd >= 0 do linux.close(fd)}

// CPU time of this thread: time spent descheduled on a busy machine does not count, so A/B comparisons
// stay usable while other programs run. Cache contention from other cores still shows.
cpu_seconds :: proc() -> f64 {
	ts: posix.timespec
	posix.clock_gettime(.THREAD_CPUTIME_ID, &ts)
	return f64(ts.tv_sec) + f64(ts.tv_nsec) * 1e-9
}
