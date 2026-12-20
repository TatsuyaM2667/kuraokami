#+build !linux
package kuraokami

import "core:time"

// No hardware counters outside Linux: the benchmark prints time only.
Counter_Fd :: int
CYCLES, INSTRS, BR_MISS :: 0, 1, 2

counter_open :: proc(id: int) -> Counter_Fd {return -1}
counter_read :: proc(fd: Counter_Fd) -> u64 {return 0}
counter_close :: proc(fd: Counter_Fd) {}

// Wall time: thread CPU time needs clock_gettime, which is not on every system.
cpu_seconds :: proc() -> f64 {return time.duration_seconds(time.tick_since(time.Tick{}))}
