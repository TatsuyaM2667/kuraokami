package kuraokami

import "core:testing"

@(test)
test_season :: proc(t: ^testing.T) {
	testing.expect_value(t, season_of(12, 25), Season.Christmas)
	testing.expect_value(t, season_of(12, 26), Season.Snow)
	testing.expect_value(t, season_of(2, 28), Season.Snow)
	testing.expect_value(t, season_of(4, 1), Season.Sakura)
	testing.expect_value(t, season_of(7, 1), Season.Fireflies)
	testing.expect_value(t, season_of(11, 30), Season.Momiji)
	// Every particle stays inside the grid (it indexes the lines of the screen), even after days and in tiny panes.
	for kind in Season {
		st := season_style(kind)
		if st.area == 0 do continue
		for size in ([?][2]int{{1, 1}, {7, 3}, {200, 60}}) {
			for s in ([?]f64{0, 0.1, 12.3, 29.9, 400_000}) {
				seen := 0
				for i in 0 ..< 400 {
					f, ok := season_flake(kind, st, i, s, size[0], size[1])
					if !ok do continue
					seen += 1
					testing.expect(t, f.x >= 0 && f.x < size[0] && f.y >= 0 && f.y < size[1])
				}
				if s > 60 do testing.expect_value(t, seen, 400)
			}
		}
	}
}
