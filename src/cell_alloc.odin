package kuraokami

import "base:runtime"
import "core:mem/virtual"
import "core:sync"
import "core:sys/linux"

// Memory of the terminal lines. They are the bulk of what a terminal holds, and packing the scrollback is
// only worth it when what it frees goes back to the system. C libraries do not promise that: glibc keeps
// holes between live blocks, mimalloc (Chimera's libc) keeps everything until the thread ends. So lines
// live in 1 MiB blocks of equal-sized slots, and a block without lines is unmapped at once.

SLAB_SIZE :: 1 << 20
SLOT_HEAD :: 16 // the slab a slot belongs to, before the cells

Slab :: struct {
	next, prev: ^Slab, // slabs of this slot size that have room
	size:       int, // bytes of a slot
	room:       int, // slots in total
	used:       int,
	fresh:      int, // slots from here on were never handed out
	free:       ^Slot, // returned ones
}

Slot :: struct {
	slab: ^Slab, // nil: too long for a slab, from the heap
	next: ^Slot, // only while free
}

slabs_mu: sync.Mutex
slabs: map[int]^Slab // slot size -> first slab with room

// Contents are undefined.
cells_alloc :: proc(n: int) -> []Cell {
	size := (SLOT_HEAD + n * size_of(Cell) + 15) &~ 15
	if n <= 0 do return nil
	if size > SLAB_SIZE / 16 {
		raw := make([]Slot, (size + size_of(Slot) - 1) / size_of(Slot))
		return ([^]Cell)(uintptr(raw_data(raw)) + SLOT_HEAD)[:n]
	}
	sync.mutex_lock(&slabs_mu)
	defer sync.mutex_unlock(&slabs_mu)
	s := slabs[size]
	if s == nil {
		if slabs == nil do slabs = make(map[int]^Slab, runtime.heap_allocator()) // outlives any context's allocator
		data, err := virtual.reserve_and_commit(SLAB_SIZE)
		if err != nil do panic("kuraokami: out of memory")
		// One call instead of 256 page faults; an older kernel refuses and faults as usual.
		when ODIN_OS == .Linux do _ = linux.madvise(raw_data(data), SLAB_SIZE, .POPULATE_WRITE)
		s = (^Slab)(raw_data(data))
		s.size = size
		s.room = (SLAB_SIZE - size_of(Slab)) / size
		slabs[size] = s
	}
	slot := s.free
	if slot != nil do s.free = slot.next
	else {
		slot = (^Slot)(uintptr(s) + size_of(Slab) + uintptr(s.fresh * size))
		s.fresh += 1
	}
	slot.slab = s
	s.used += 1
	if s.used == s.room do slab_unlink(s)
	return ([^]Cell)(uintptr(slot) + SLOT_HEAD)[:n]
}

cells_free :: proc(c: []Cell) {
	if raw_data(c) == nil do return
	slot := (^Slot)(uintptr(raw_data(c)) - SLOT_HEAD)
	s := slot.slab
	if s == nil {
		size := (SLOT_HEAD + len(c) * size_of(Cell) + 15) &~ 15
		delete(([^]Slot)(slot)[:(size + size_of(Slot) - 1) / size_of(Slot)])
		return
	}
	sync.mutex_lock(&slabs_mu)
	defer sync.mutex_unlock(&slabs_mu)
	if s.used == s.room { 	// has room again
		s.prev, s.next = nil, slabs[s.size]
		if s.next != nil do s.next.prev = s
		slabs[s.size] = s
	}
	slot.next = s.free
	s.free = slot
	s.used -= 1
	if s.used == 0 {
		slab_unlink(s)
		virtual.release(s, SLAB_SIZE)
	}
}

@(private = "file")
slab_unlink :: proc(s: ^Slab) {
	if s.next != nil do s.next.prev = s.prev
	if s.prev != nil do s.prev.next = s.next
	else if s.next != nil do slabs[s.size] = s.next
	else do delete_key(&slabs, s.size)
	s.next, s.prev = nil, nil
}
