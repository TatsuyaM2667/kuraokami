package kuraokami

import "core:image/png"
import "core:mem/virtual"
import "core:testing"

@(test)
test_claude_panel_transcript :: proc(t: ^testing.T) {
	testing.expect_value(t, claude_project_dir("/home/u/my.app")[len(claude_project_dir("/home/u/my.app")) - 15:], "/-home-u-my-app")
	testing.expect_value(t, pretty_model("claude-opus-5-6"), "Opus 5.6")
	testing.expect_value(t, pretty_model("claude-sonnet-4-5-20250929"), "Sonnet 4.5")
	testing.expect_value(t, pretty_model("haiku"), "Haiku")
	testing.expect_value(t, model_id("opus"), "claude-opus-5-6")
	testing.expect_value(t, model_id("claude-opus-5"), "claude-opus-5")
	testing.expect_value(t, model_id("claude-opus-4-5-20251101"), "claude-opus-4-5")
	testing.expect_value(t, model_id("claude-sonnet-4-6[1m]"), "claude-sonnet-4-6")
	testing.expect_value(t, model_id(""), "")
	testing.expect_value(t, effort_level("max"), 5)
	testing.expect_value(t, effort_level("auto"), 0)
	testing.expect_value(t, tokens_str(1234), "1.2k")
	testing.expect_value(t, tokens_str(2_500_000), "2.50M")

	cp = {}
	cp.cwd = "/p"
	cp.todos = make([dynamic]Todo, context.temp_allocator)
	cp.files = make([dynamic]string, context.temp_allocator)
	lines := [?]string {
		// Two log lines of one streamed answer: its usage must count once (the later one wins).
		`{"type":"assistant","message":{"id":"a","model":"claude-haiku-5-5","usage":{"input_tokens":10,"cache_read_input_tokens":100,"cache_creation_input_tokens":5,"output_tokens":3},"content":[{"type":"tool_use","name":"TodoWrite","input":{"todos":[{"content":"one","status":"completed"},{"content":"two","status":"in_progress"}]}}]}}`,
		`{"type":"assistant","message":{"id":"a","model":"claude-haiku-5-5","usage":{"input_tokens":10,"cache_read_input_tokens":100,"cache_creation_input_tokens":5,"output_tokens":7},"content":[{"type":"tool_use","name":"Edit","input":{"file_path":"/p/src/x.odin"}}]}}`,
		`{"type":"user","message":{"content":"hi"}}`,
		`not json`,
		`{"type":"assistant","message":{"id":"b","model":"claude-opus-5-6","usage":{"input_tokens":20,"cache_read_input_tokens":200,"cache_creation_input_tokens":0,"output_tokens":4},"content":[{"type":"tool_use","name":"Write","input":{"file_path":"/p/src/x.odin"}},{"type":"tool_use","name":"TaskCreate","input":{"subject":"three"}},{"type":"tool_use","name":"TaskUpdate","input":{"taskId":"3","status":"in_progress"}}]}}`,
	}
	for l in lines do panel_line(l)
	testing.expect_value(t, cp.sum, [4]i64{30, 300, 5, 11})
	testing.expect_value(t, cp.last, [4]i64{20, 200, 0, 4})
	testing.expect_value(t, cp.model, "claude-opus-5-6")
	testing.expect_value(t, len(cp.files), 1)
	if len(cp.files) == 1 do testing.expect_value(t, cp.files[0], "src/x.odin")
	testing.expect_value(t, len(cp.todos), 3)
	if len(cp.todos) == 3 {
		testing.expect_value(t, cp.todos[1].status, "in_progress")
		testing.expect_value(t, cp.todos[2].text, "three")
		testing.expect_value(t, cp.todos[2].status, "in_progress")
	}
	virtual.arena_destroy(&cp.arena)
	cp = {}
}

@(test)
test_claude_status :: proc(t: ^testing.T) {
	testing.expect(t, valid_session_id("24572642-ba86-45b7-915b-0c2b761d6124"))
	testing.expect(t, !valid_session_id("../../etc/passwd"))
	testing.expect(t, !valid_session_id(""))
	st, id := parse_claude_status(`{"session_id":"abc","rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1738425600},"seven_day":{"used_percentage":100,"resets_at":1738857600}},"context_window":{"context_window_size":1000000,"used_percentage":8}}`)
	testing.expect_value(t, id, "abc")
	testing.expect(t, st.five.ok && st.week.ok && !st.spend.ok)
	testing.expect_value(t, st.five.pct, 23.5)
	testing.expect_value(t, st.week.pct, 100)
	testing.expect_value(t, st.five.resets, 1738425600)
	testing.expect_value(t, st.ctx_size, 1_000_000)
	// Before the first answer (or on an API key plan) there is no rate_limits object.
	st2, _ := parse_claude_status(`{"session_id":"abc","model":{"display_name":"Opus"}}`)
	testing.expect(t, st2.ok && !st2.five.ok && !st2.week.ok)
}

@(test)
test_agent_logos :: proc(t: ^testing.T) {
	for kind in SPLASH_KINDS {
		img, err := png.load_from_bytes(LOGO_PNG[kind], {.alpha_add_if_missing}, context.temp_allocator)
		testing.expectf(t, err == nil, "%v: %v", kind, err)
		if err != nil do continue
		testing.expect(t, img.channels == 4 && img.depth == 8)
		small := logo_shrink(img.pixels[:], img.width, img.height, 17)
		covered := 0
		for i in 0 ..< 17 * 17 do if small[i * 4 + 3] > 128 do covered += 1
		testing.expectf(t, covered > 40 && covered < 250, "%v covers %d of 289 pixels", kind, covered)
	}
	// Half transparent black next to opaque red: the red must not darken.
	px := [?]u8{255, 0, 0, 255, 0, 0, 0, 0, 255, 0, 0, 255, 0, 0, 0, 0}
	one := logo_shrink(px[:], 2, 2, 1)
	testing.expect_value(t, [4]u8{one[0], one[1], one[2], one[3]}, [4]u8{255, 0, 0, 127})
}

@(test)
test_agy_panel :: proc(t: ^testing.T) {
	st, _ := parse_agy_status(`{"conversation_id":"","email":"x","model":{"id":"Gemini Helium (High)","display_name":"Gemini Helium (High)","effort":"high"},"context_window":{"total_input_tokens":1200,"total_output_tokens":34,"context_window_size":1048576,"used_percentage":2.5,"current_usage":null},"quota":{"gemini-weekly":{"remaining_fraction":0.75,"reset_time":"2026-12-29T21:23:14Z"},"b-5h":{"remaining_fraction":1}}}`)
	testing.expect(t, st.ok && st.model == "Gemini Helium (High)" && st.effort == "high" && st.ctx_size == 1048576)
	testing.expect_value(t, st.tokens, [4]i64{1200, 0, 0, 34})
	testing.expect_value(t, len(st.quota), 2)
	testing.expect_value(t, st.quota[0].name, "B 5 時間枠")
	testing.expect_value(t, st.quota[1].name, "Gemini 週")
	testing.expect_value(t, st.quota[1].pct, 25)
	testing.expect_value(t, st.quota[1].resets, 1798579394)
	bad, _ := parse_agy_status("[1]")
	testing.expect(t, !bad.ok)

	ms := parse_agy_models("Fetching available models...\ngemini-helium-high\tGemini Helium (High)\nx\tPlain (Beta)\n", context.temp_allocator)
	testing.expect_value(t, len(ms), 2)
	testing.expect_value(t, ms[0], Agy_Model{"gemini-helium-high", "Gemini Helium", "high"})
	testing.expect_value(t, ms[1], Agy_Model{"x", "Plain (Beta)", ""})

	cat := `[{"id":"m","modelID":"m","providerID":"a","limit":{"context":5,"output":1}},{"id":"m","modelID":"m","providerID":"b","limit":{"context":200000,"output":1}}]`
	testing.expect_value(t, catalog_limit(cat, "b", "m"), 200000)
	testing.expect_value(t, catalog_limit(cat, "c", "m"), 0)
}
