package kuraokami

import "core:image/png"
import "core:mem/virtual"
import "core:strings"
import "core:sync"
import "core:testing"

@(private = "file")
cp_mu: sync.Mutex // tests run in parallel and the panel is one global

@(test)
test_claude_panel_transcript :: proc(t: ^testing.T) {
	sync.mutex_lock(&cp_mu)
	defer sync.mutex_unlock(&cp_mu)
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
	testing.expect(t, ms[0].id == "gemini-helium-high" && ms[0].base == "Gemini Helium" && ms[0].level == "high")
	testing.expect(t, ms[1].id == "x" && ms[1].base == "Plain (Beta)" && ms[1].level == "")

	cat := `[{"id":"m","modelID":"m","providerID":"a","limit":{"context":5,"output":1}},{"id":"m","modelID":"m","providerID":"b","limit":{"context":200000,"output":1}}]`
	testing.expect_value(t, catalog_limit(cat, "b", "m"), 200000)
	testing.expect_value(t, catalog_limit(cat, "c", "m"), 0)
}

@(test)
test_codex_gemini_panel :: proc(t: ^testing.T) {
	sync.mutex_lock(&cp_mu)
	defer sync.mutex_unlock(&cp_mu)
	saved := cp
	defer {virtual.arena_free_all(&cp.arena); cp = saved}
	cp = {cwd = "/p"}
	cp.todos, cp.files = make([dynamic]Todo, al()), make([dynamic]string, al())
	codex_line(`{"type":"turn_context","payload":{"cwd":"/p","model":"gpt-5.5","effort":"high"}}`)
	codex_line(`{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":25500,"cached_input_tokens":16000,"cache_write_input_tokens":0,"output_tokens":600},"last_token_usage":{"input_tokens":13000,"cached_input_tokens":8000,"output_tokens":300},"model_context_window":258400},"rate_limits":{"primary":{"used_percent":12.5,"window_minutes":300,"resets_at":1797975865},"secondary":{"used_percent":40,"window_minutes":10080,"resets_at":null}}}}`)
	codex_line(`{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"FileChange","changes":{"/p/a.txt":{"type":"add"}},"status":"completed"}}}`)
	codex_line(`{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"FileChange","changes":{"/p/no.txt":{"type":"add"}},"status":"declined"}}}`)
	codex_line(`{"type":"response_item","payload":{"type":"function_call","name":"update_plan","arguments":"{\"plan\":[{\"step\":\"x\",\"status\":\"pending\"}]}"}}`)
	testing.expect(t, cp.model == "gpt-5.5" && cp.set_effort == "high")
	testing.expect_value(t, cp.sum, [4]i64{9500, 16000, 0, 600})
	testing.expect_value(t, cp.last, [4]i64{5000, 8000, 0, 300})
	testing.expect_value(t, cp.status.ctx_size, 258400)
	testing.expect(t, len(cp.status.quota) == 2 && cp.status.quota[0].name == "5 時間枠" && cp.status.quota[1].name == "週" && cp.status.quota[1].pct == 40)
	testing.expect(t, len(cp.files) == 1 && cp.files[0] == "a.txt")
	testing.expect(t, len(cp.todos) == 1 && cp.todos[0].text == "x")
	testing.expect_value(t, toml_top("model_provider = \"m\"\nmodel = \"gpt-6\" # c\n[x]\nmodel = \"no\"", "model"), "gpt-6")
	testing.expect_value(t, toml_top("[x]\nmodel = \"no\"", "model"), "")
	ms := parse_codex_models(transmute([]u8)string(`{"models":[{"slug":"a","display_name":"A","visibility":"list","supported_reasoning_levels":[{"effort":"low"},{"effort":"ultra"}]},{"slug":"b","visibility":"hide"}]}`), context.temp_allocator)
	testing.expect(t, len(ms) == 1 && ms[0].id == "a" && len(ms[0].levels) == 2 && ms[0].levels[1] == "ultra")

	cp.sum, cp.last, cp.last_id = {}, {}, ""
	first := `{"id":"1","type":"gemini","tokens":{"input":9000,"output":200,"cached":4000,"thoughts":50,"total":9250},"model":"gemini-2.5-pro","toolCalls":[{"name":"write_file","args":{"file_path":"/p/b.txt"},"status":"scheduled"}]}`
	gemini_line(first)
	testing.expect_value(t, len(cp.files), 1)
	done, _ := strings.replace_all(first, "scheduled", "success", context.temp_allocator)
	gemini_line(done) // the same answer again
	testing.expect_value(t, cp.sum, [4]i64{5000, 4000, 0, 250})
	testing.expect(t, len(cp.files) == 2 && cp.files[1] == "b.txt" && cp.model == "gemini-2.5-pro")
	title, model := gemini_head("{\"type\":\"user\",\"content\":[{\"text\":\"<session_context>x\"}]}\n{\"type\":\"user\",\"content\":[{\"text\":\"hello\\nworld\"}]}\n{\"type\":\"gemini\",\"model\":\"m\"}")
	testing.expect(t, title == "hello" && model == "m")
}

@(test)
test_live_numbers :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	n, ok := live_tokens("text\n✻ Baking… (7s · ↓ 574 tokens · thinking)\n\n❯ ")
	testing.expect(t, ok && n == 574)
	n, ok = live_tokens("✢ Baking… (1m 7s · ↓ 1.2k tokens)\n")
	testing.expect(t, ok && n == 1200)
	_, ok = live_tokens("  ✻ Baking… (7s · ↓ 574 tokens)\n✻ Baked for 15s\n· Beaming… (0s)\n↓ 3 tokens\n")
	testing.expect(t, !ok)
	testing.expect_value(t, commas(1_204_007), "1,204,007")
	testing.expect_value(t, commas(42), "42")
	testing.expect_value(t, time_left(3600 * 27), "あと 1日3時間")
	testing.expect_value(t, time_left(59), "あと 59秒")
	a, b := Rate_Window{true, 40, 100}, Rate_Window{true, 30, 100}
	testing.expect_value(t, newer_window(a, b).pct, 40) // a stale repeat
	b.resets = 200
	testing.expect_value(t, newer_window(a, b).pct, 30) // a new window
}
