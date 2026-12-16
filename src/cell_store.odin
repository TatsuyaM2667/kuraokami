package kuraokami

// Blanking cells (every scrolled-in line, every erase) is the store loop that writes the most memory.
// On amd64 it is built twice: with AVX2 (256-bit stores) and for the x86-64 baseline the release
// binary targets; the AVX2 build is picked at startup when the CPU has it, so the binary still runs
// on any x86-64. Measured: full-screen redraw +5-20%. (An AVX2 build of the ASCII store loop was
// slower than the plain one, so that loop stays plain.) Other architectures: NEON is their baseline.

import "core:sys/info"

fill_cells: proc "contextless" (dst: []Cell, c: Cell) = fill_cells_base

@(private = "file")
fill_cells_impl :: #force_inline proc "contextless" (dst: []Cell, c: Cell) {
	for &d in dst do d = c
}

fill_cells_base :: proc "contextless" (dst: []Cell, c: Cell) {fill_cells_impl(dst, c)}

when ODIN_ARCH == .amd64 {
	@(enable_target_feature = "avx,avx2")
	fill_cells_avx2 :: proc "contextless" (dst: []Cell, c: Cell) {fill_cells_impl(dst, c)}

	@(init)
	cell_store_init :: proc "contextless" () {
		if .avx2 in info.cpu_features() do fill_cells = fill_cells_avx2
	}
}
