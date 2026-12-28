package kuraokami

// Panel data of the agents other than Claude Code.
//   opencode:    its SQLite database (read-only; the library is loaded when first needed)
//   Antigravity: the JSON it hands to its statusLine command (`kuraokami agy-status`), its SQLite list
//                of conversations and `agy models`
//   Codex:       its session files, its SQLite list of sessions and `codex debug models`
//   Gemini CLI:  its session files

import "base:runtime"
import "core:c"
import "core:compress/deflate"
import "core:dynlib"
import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

PANEL_KINDS :: bit_set[Agent_Kind]{.Claude, .Opencode, .Antigravity, .Codex, .Gemini}

OPENCODE_COMMANDS := [?][2]string {
	{"/new", "新しいセッションを始める"},
	{"/sessions", "セッションを切り替える"},
	{"/models", "モデルを切り替える"},
	{"/variants", "思考の深さを変える"},
	{"/agents", "エージェントを切り替える"},
	{"/undo", "直前のやりとりを取り消す"},
	{"/redo", "取り消しを戻す"},
	{"/diff", "変更の差分を見る"},
	{"/review", "変更をレビューする"},
	{"/btw", "作業を止めずに質問する"},
	{"/goal", "目標を達成するまで続ける"},
	{"/editor", "エディタで入力する"},
	{"/mcps", "MCP サーバーを管理する"},
	{"/connect", "モデルの提供元につなぐ"},
	{"/stats", "使用量の統計"},
	{"/settings", "設定"},
	{"/help", "ヘルプ"},
}

AGY_COMMANDS := [?][2]string {
	{"/compact", "会話を要約して文脈を空ける"},
	{"/clear", "新しい会話を始める"},
	{"/resume", "以前の会話を再開する"},
	{"/rewind", "以前の時点に戻る"},
	{"/fork", "会話を枝分かれさせる"},
	{"/context", "文脈の内訳を見る"},
	{"/usage", "使用量と上限"},
	{"/model", "モデルを切り替える"},
	{"/effort", "思考の深さを変える"},
	{"/plan", "計画を立ててから進める"},
	{"/goal", "目標を達成するまで続ける"},
	{"/diff", "変更の差分を見る"},
	{"/artifact", "成果物を確認する"},
	{"/btw", "作業を止めずに質問する"},
	{"/tasks", "裏で動くタスクを見る"},
	{"/agents", "エージェントの一覧"},
	{"/skills", "スキルの一覧"},
	{"/mcp", "MCP サーバーを管理する"},
	{"/permissions", "権限の設定"},
	{"/settings", "設定"},
}

CODEX_COMMANDS := [?][2]string {
	{"/compact", "会話を要約して文脈を空ける"},
	{"/new", "新しい会話を始める"},
	{"/resume", "以前の会話を再開する"},
	{"/fork", "会話を枝分かれさせる"},
	{"/status", "設定とトークンの使用量"},
	{"/usage", "使用量とプランの上限"},
	{"/model", "モデルと思考の深さを変える"},
	{"/plan", "計画を立ててから進める"},
	{"/goal", "目標を達成するまで続ける"},
	{"/review", "変更をレビューする"},
	{"/diff", "変更の差分を見る"},
	{"/btw", "作業を止めずに質問する"},
	{"/copy", "直前の応答をコピーする"},
	{"/export", "会話を書き出す"},
	{"/init", "AGENTS.md を作る"},
	{"/skills", "スキルを使う"},
	{"/mcp", "MCP サーバーの一覧"},
	{"/permissions", "権限の設定"},
	{"/config", "設定"},
}

GEMINI_COMMANDS := [?][2]string {
	{"/compress", "会話を要約して文脈を空ける"},
	{"/clear", "新しい会話を始める"},
	{"/resume", "以前の会話を再開する"},
	{"/rewind", "以前の時点に戻る"},
	{"/restore", "ファイルを変更前に戻す"},
	{"/stats", "使用量の統計"},
	{"/model", "モデルを切り替える"},
	{"/plan", "計画を立ててから進める"},
	{"/copy", "直前の応答をコピーする"},
	{"/init", "GEMINI.md を作る"},
	{"/memory show", "記憶ファイルを見る"},
	{"/tools", "使えるツールの一覧"},
	{"/skills list", "スキルの一覧"},
	{"/agents list", "サブエージェントの一覧"},
	{"/mcp", "MCP サーバーの一覧"},
	{"/permissions", "権限の設定"},
	{"/settings", "設定"},
	{"/help", "ヘルプ"},
}

// What `/model set` of Gemini CLI 0.74 completes, newest first; it has no command that prints them.
GEMINI_MODELS := [?][3]string {
	{"auto", "Auto", "作業に合わせて自動"},
	{"gemini-3.8-flash", "gemini-3.8-flash", ""},
	{"gemini-3.5-flash", "gemini-3.5-flash", ""},
	{"gemini-3.5-flash-lite", "gemini-3.5-flash-lite", ""},
	{"gemini-3.1-pro-preview", "gemini-3.1-pro-preview", ""},
	{"gemini-3.1-flash-lite", "gemini-3.1-flash-lite", ""},
	{"gemini-3-pro-preview", "gemini-3-pro-preview", ""},
	{"gemini-3-flash", "gemini-3-flash", ""},
	{"gemini-3-flash-preview", "gemini-3-flash-preview", ""},
	{"gemini-2.5-pro", "gemini-2.5-pro", ""},
	{"gemini-2.5-flash", "gemini-2.5-flash", ""},
	{"gemini-2.5-flash-lite", "gemini-2.5-flash-lite", ""},
	{"", "その他…", "Gemini の一覧"},
}

// ---------- SQLite ----------

@(private = "file")
Sqlite :: struct {
	open_v2:       proc "c" (path: cstring, db: ^rawptr, flags: c.int, vfs: cstring) -> c.int,
	close:         proc "c" (db: rawptr) -> c.int,
	prepare_v2:    proc "c" (db: rawptr, sql: cstring, n: c.int, st: ^rawptr, tail: ^cstring) -> c.int,
	bind_text:     proc "c" (st: rawptr, i: c.int, s: [^]u8, n: c.int, destroy: rawptr) -> c.int,
	bind_int64:    proc "c" (st: rawptr, i: c.int, v: i64) -> c.int,
	step:          proc "c" (st: rawptr) -> c.int,
	column_text:   proc "c" (st: rawptr, i: c.int) -> cstring,
	column_int64:  proc "c" (st: rawptr, i: c.int) -> i64,
	column_double: proc "c" (st: rawptr, i: c.int) -> f64,
	finalize:      proc "c" (st: rawptr) -> c.int,
	__handle:      dynlib.Library,
}

@(private = "file")
sq: Sqlite
@(private = "file")
sq_state: int // 0 not tried, 1 ready, -1 not available

@(private = "file")
SQLITE_LIBS :: [?]string{"winsqlite3.dll"} when ODIN_OS == .Windows else [?]string{"libsqlite3.dylib"} when ODIN_OS == .Darwin else [?]string{"libsqlite3.so.0", "libsqlite3.so"}

@(private = "file")
db_open :: proc(path: string) -> rawptr {
	if sq_state == 0 {
		sq_state = -1
		for lib in SQLITE_LIBS {
			// All ten functions, or none are used.
			if n, ok := dynlib.initialize_symbols(&sq, lib, "sqlite3_"); ok && n == 10 {sq_state = 1; break}
		}
	}
	if sq_state < 0 || !os.exists(path) do return nil
	db: rawptr
	READONLY :: 1
	if sq.open_v2(strings.clone_to_cstring(path, context.temp_allocator), &db, READONLY, nil) != 0 {
		sq.close(db)
		return nil
	}
	return db
}

@(private = "file")
Arg :: union {string, i64}

// The strings must stay alive until the statement is finalized.
@(private = "file")
db_query :: proc(db: rawptr, sql: cstring, args: ..Arg) -> rawptr {
	st: rawptr
	if sq.prepare_v2(db, sql, -1, &st, nil) != 0 do return nil // another version's schema
	for a, i in args {
		switch v in a {
		case string: sq.bind_text(st, c.int(i + 1), raw_data(v) if len(v) > 0 else raw_data(string("\x00")), c.int(len(v)), nil)
		case i64: sq.bind_int64(st, c.int(i + 1), v)
		}
	}
	return st
}

@(private = "file")
db_row :: proc(st: rawptr) -> bool {return st != nil && sq.step(st) == 100}

// Valid until the next row.
@(private = "file")
db_str :: proc(st: rawptr, i: int) -> string {return string(sq.column_text(st, c.int(i)))}

@(private = "file")
db_int :: proc(st: rawptr, i: int) -> i64 {return sq.column_int64(st, c.int(i))}

// ---------- opencode ----------

// shortcut: reads the tables of opencode 2 only; 1.x keeps sessions in `session` / `message` / `part`.
opencode_db :: proc() -> string {
	data := os.get_env("XDG_DATA_HOME", context.temp_allocator)
	if data == "" do data = fmt.tprintf("%s/.local/share", home_dir())
	return fmt.tprintf("%s/opencode/opencode.db", data)
}

opencode_refresh :: proc(path: string) {
	db := db_open(path)
	if db == nil do return
	defer sq.close(db)
	// The session of this opencode: the latest one of the folder that changed since it started.
	since := time.time_to_unix_nano(cp.since) / 1_000_000
	st := db_query(db, `select id, json_extract(model,'$.id'), json_extract(model,'$.providerID'), tokens_input, tokens_cache_read,
		tokens_cache_write, tokens_output + tokens_reasoning, cost from session_v2
		where directory = ?1 and parent_id is null and time_updated >= ?2 order by time_updated desc limit 1`, cp.cwd, since)
	found := db_row(st)
	if found {
		if id := db_str(st, 0); id != cp.path {
			cp.path = strings.clone(id, al())
			cp.offset, cp.last = -1, {}
			clear(&cp.todos)
			clear(&cp.files)
		}
		keep(&cp.model, db_str(st, 1))
		keep(&cp.provider, db_str(st, 2))
		cp.sum = {db_int(st, 3), db_int(st, 4), db_int(st, 5), db_int(st, 6)}
		cp.cost = sq.column_double(st, 7)
	}
	sq.finalize(st)
	if found {
		// Context: the tokens of the latest finished answer.
		st = db_query(db, `select json_extract(data,'$.tokens.input'), json_extract(data,'$.tokens.cache.read'), json_extract(data,'$.tokens.cache.write'),
			json_extract(data,'$.tokens.output') + json_extract(data,'$.tokens.reasoning'), json_extract(data,'$.model.variant') from session_message
			where session_id = ?1 and type = 'assistant' and json_extract(data,'$.tokens.output') > 0 order by seq desc limit 1`, cp.path)
		if db_row(st) {
			cp.last = {db_int(st, 0), db_int(st, 1), db_int(st, 2), db_int(st, 3)}
			keep(&cp.set_effort, db_str(st, 4))
		}
		sq.finalize(st)
		opencode_read(db)
		opencode_limit(path)
	}
	if cp.page == 2 && app.now - cp.sessions_at > 5 {
		st = db_query(db, `select id, coalesce(title,''), coalesce(json_extract(model,'$.id'),''), time_updated from session_v2
			where directory = ?1 and parent_id is null and time_archived is null order by time_updated desc limit 15`, cp.cwd)
		sessions_from(st, proc(st: rawptr) -> time.Time {return time.unix(0, db_int(st, 3) * 1_000_000)})
	}
}

// Tasks and edited files, from the answers after cp.offset (their number in the session). An answer still
// being written is read again next time.
@(private = "file")
opencode_read :: proc(db: rawptr) {
	next := cp.offset
	st := db_query(db, `select seq from session_message where session_id = ?1 and type = 'assistant' and seq > ?2
		and json_extract(data,'$.time.completed') is not null order by seq limit 200`, cp.path, cp.offset)
	n := 0
	for db_row(st) {next = db_int(st, 0); n += 1}
	sq.finalize(st)
	// Tool calls are in session_part; sessions of earlier 2.x versions have them inside the message.
	st = db_query(db, `with m as (select id, seq, data from session_message where session_id = ?1 and type = 'assistant' and seq > ?2 order by seq limit 200),
		t as (select m.seq s, p.key k, p.value v from m, json_each(m.data,'$.content') p
			union all select m.seq, q.ordinal, q.data from m join session_part q on q.message_id = m.id where q.type = 'tool')
		select json_extract(v,'$.name') n, coalesce(json_extract(v,'$.state.input.filePath'), json_extract(v,'$.state.input.path')), json_extract(v,'$.state.input.todos')
		from t where json_extract(v,'$.type') = 'tool' and n in ('edit','write','todowrite') and json_extract(v,'$.state.status') = 'completed' order by s, k`, cp.path, cp.offset)
	for db_row(st) {
		if db_str(st, 0) != "todowrite" {
			panel_file(db_str(st, 1))
			continue
		}
		v, err := json.parse_string(db_str(st, 2), allocator = context.temp_allocator)
		if err != nil do continue
		set_todos(v, "content")
	}
	sq.finalize(st)
	cp.offset = next
	cp.loading = n == 200
}

// Context size of a model, from the catalog opencode keeps in its database: 10 MB of JSON once unpacked,
// so a thread does it, once per model.
@(private = "file")
Limit_Job :: struct {
	path, provider, model: string, // heap, freed by the thread
}
@(private = "file")
limit: struct {
	mu:   sync.Mutex,
	key:  string, // provider/model
	size: i64,
}

@(private = "file")
opencode_limit :: proc(path: string) {
	key := fmt.tprintf("%s/%s", cp.provider, cp.model)
	sync.mutex_lock(&limit.mu)
	defer sync.mutex_unlock(&limit.mu)
	cp.status.ctx_size = limit.size if limit.key == key else 0
	if limit.key == key do return
	delete(limit.key)
	limit.key, limit.size = strings.clone(key), 0
	job := new_clone(Limit_Job{strings.clone(path), strings.clone(cp.provider), strings.clone(cp.model)})
	thread.create_and_start_with_poly_data(job, proc(job: ^Limit_Job) {
		defer {delete(job.path); delete(job.provider); delete(job.model); free(job)}
		db := db_open(job.path)
		if db == nil do return
		defer sq.close(db)
		st := db_query(db, `select json_extract(value,'$.base') from kv where key like 'models-dev:%:catalog'`)
		defer sq.finalize(st)
		if !db_row(st) do return
		packed, err := base64.decode(db_str(st, 0))
		defer delete(packed)
		if err != nil do return
		catalog: [dynamic]u8
		defer delete(catalog)
		if deflate.inflate_gzip(&catalog, packed) != nil do return
		size := catalog_limit(string(catalog[:]), job.provider, job.model)
		sync.mutex_lock(&limit.mu)
		defer sync.mutex_unlock(&limit.mu)
		// The model may have changed meanwhile.
		if strings.has_prefix(limit.key, job.provider) && strings.has_suffix(limit.key, job.model) do limit.size = size
	}, context, self_cleanup = true)
}

// ... {"id":"big-pickle","modelID":"big-pickle","providerID":"opencode", ... "limit":{"context":200000, ...
catalog_limit :: proc(catalog, provider, model: string) -> i64 {
	rest := catalog
	id := fmt.tprintf(`{{"id":"%s","modelID":`, model)
	prov := fmt.tprintf(`"providerID":"%s"`, provider)
	LIMIT :: `"limit":{"context":`
	for {
		i := strings.index(rest, id)
		if i < 0 do return 0
		rest = rest[i + len(id):]
		p := strings.index(rest, `"providerID":`)
		if p < 0 do return 0
		if !strings.has_prefix(rest[p:], prov) do continue
		l := strings.index(rest, LIMIT)
		if l < 0 do return 0
		n, _ := strconv.parse_i64_of_base(rest[l + len(LIMIT):][:strings.index_any(rest[l + len(LIMIT):], ",}")], 10)
		return n
	}
}

// Rows of id, title, model, time -> cp.sessions.
@(private = "file")
sessions_from :: proc(st: rawptr, when_: proc(st: rawptr) -> time.Time) {
	cp.sessions_at = app.now
	clear(&cp.hits) // they point at the old ids
	virtual.arena_free_all(&cp.sess_arena)
	a := virtual.arena_allocator(&cp.sess_arena)
	out := make([dynamic]Claude_Session, a)
	for db_row(st) {
		s := Claude_Session{strings.clone(db_str(st, 0), a), strings.clone(db_str(st, 1), a), strings.clone(db_str(st, 2), a), when_(st)}
		if i := strings.index_byte(s.title, '\n'); i >= 0 do s.title = s.title[:i]
		if s.title == "" do s.title = "（無題）"
		append(&out, s)
	}
	sq.finalize(st)
	cp.sessions = out[:]
}

// ---------- Antigravity ----------

agy_home :: proc() -> string {return fmt.tprintf("%s/.gemini/antigravity-cli", home_dir())}

// The status command runs inside the pane, so the pane (not the conversation, which has no id before the
// first prompt) names the file.
agy_status_path :: proc(sock, pane: string) -> string {
	return fmt.tprintf("%s/agy-%s-%s.json", claude_status_dir(), strings.trim_suffix(filepath.base(sock), ".sock") if sock != "" else "", pane)
}

parse_agy_status :: proc(data: string) -> (st: Claude_Status, o: json.Object) {
	v, err := json.parse_string(data, allocator = context.temp_allocator)
	if err != nil do return
	ok: bool
	o, ok = v.(json.Object)
	if !ok do return
	st.ok = true
	m, _ := o["model"].(json.Object)
	st.model, st.effort = jstr(m, "display_name"), jstr(m, "effort")
	cw, _ := o["context_window"].(json.Object)
	st.ctx_size = jnum(cw, "context_window_size")
	st.ctx_pct, _ = jfloat(cw, "used_percentage")
	st.tokens = {jnum(cw, "total_input_tokens"), 0, 0, jnum(cw, "total_output_tokens")}
	quota, _ := o["quota"].(json.Object)
	names, _ := slice.map_keys(quota, context.temp_allocator)
	slice.sort(names) // a map has no order
	q := make([dynamic]Named_Window, context.temp_allocator)
	for name in names {
		b, _ := quota[name].(json.Object)
		left, lok := jfloat(b, "remaining_fraction")
		if !lok do continue
		at, n := time.rfc3339_to_time_utc(jstr(b, "reset_time"))
		append(&q, Named_Window{quota_name(name), Rate_Window{true, (1 - left) * 100, time.time_to_unix(at) if n > 0 else 0}})
	}
	st.quota = q[:]
	return
}

// "gemini-weekly" -> "Gemini 週"
@(private = "file")
quota_name :: proc(id: string) -> string {
	s := id
	for r in ([?][2]string{{"-weekly", " 週"}, {"-daily", " 1 日"}, {"-5h", " 5 時間枠"}}) {
		if strings.has_suffix(s, r[0]) {s = fmt.tprintf("%s%s", s[:len(s) - len(r[0])], r[1]); break}
	}
	return fmt.tprintf("%s%s", strings.to_upper(s[:1], context.temp_allocator), s[1:]) if s != "" else s
}

// `kuraokami agy-status`: Antigravity's statusLine command.
agy_status_cli :: proc(args: []string) -> int {
	if len(args) > 0 && args[0] == "--install" do return status_install(agy_home(), "agy-status", "Antigravity")
	data, err := os.read_entire_file_from_file(os.stdin, context.allocator)
	if err != nil || len(data) > 4 << 20 do return 0
	st, o := parse_agy_status(string(data))
	if !st.ok do return 0
	pane := os.get_env("KURAOKAMI_PANE_ID", context.temp_allocator)
	if pane != "" && valid_session_id(pane) {
		delete_key(&o, "email") // the panel has no use for it
		if out, merr := json.marshal(o, allocator = context.temp_allocator); merr == nil {
			status_save(agy_status_path(os.get_env("KURAOKAMI_SOCKET", context.temp_allocator), pane), out)
		}
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, st.model)
	if st.ctx_size > 0 do fmt.sbprintf(&b, " · 文脈 %d%%", int(st.ctx_pct + 0.5))
	for q in st.quota do fmt.sbprintf(&b, " · %s %d%%", q.name, int(q.pct + 0.5))
	fmt.println(strings.to_string(b))
	return 0
}

agy_refresh :: proc() {
	cp.status = {}
	virtual.arena_free_all(&quota_arena)
	text, err := os.read_entire_file_from_path(fmt.tprintf("%s/settings.json", agy_home()), context.temp_allocator)
	if err == nil {
		v, _ := json.parse_string(string(text), allocator = context.temp_allocator)
		o, _ := v.(json.Object)
		sl, _ := o["statusLine"].(json.Object)
		cp.status_on = strings.contains(jstr(sl, "command"), "agy-status")
		if m := jstr(o, "model"); m != "" && cp.model == "" do agy_model(m)
	}
	path := agy_status_path(app.ctl_path, fmt.tprint(cp.term.pane_id))
	at, terr := os.modification_time_by_path(path)
	if terr == nil && time.diff(cp.since, at) >= 0 {
		if data, rerr := os.read_entire_file_from_path(path, context.temp_allocator); rerr == nil {
			st, o := parse_agy_status(string(data))
			if st.ok {
				if time.diff(cp.picked_at, at) > 0 {
					agy_model(st.model)
					if st.effort != "" do keep(&cp.set_effort, st.effort)
				}
				keep(&cp.path, jstr(o, "conversation_id"))
				cp.sum = st.tokens
				cp.last = {i64(st.ctx_pct / 100 * f64(st.ctx_size)), 0, 0, 0}
				q := slice.clone(st.quota, panel_quota_alloc())
				for &w in q do w.name = strings.clone(w.name, panel_quota_alloc())
				st.quota, st.model, st.effort = q, "", "" // the rest is temp memory
				cp.status = st
			}
		}
	}
	if cp.page == 2 && app.now - cp.sessions_at > 5 {
		db := db_open(fmt.tprintf("%s/conversation_summaries.db", agy_home()))
		if db == nil do return
		defer sq.close(db)
		st := db_query(db, `select conversation_id, case when title != '' then title else preview end, '', strftime('%s', substr(last_modified_time, 1, 19)) from conversation_summaries
			where parent_conversation_id = '' and title || preview != '' and exists (select 1 from json_each(workspace_uris) where value = ?1) order by last_modified_time desc limit 15`, fmt.tprintf("file://%s", cp.cwd))
		sessions_from(st, proc(st: rawptr) -> time.Time {return time.unix(db_int(st, 3), 0)})
	}
}

// "Gemini Helium (High)": the level has its own line in the panel.
@(private = "file")
agy_model :: proc(name: string) {
	base, level := split_level(name)
	keep(&cp.model, base)
	if level != "" do keep(&cp.set_effort, level)
}

split_level :: proc(name: string) -> (base, level: string) {
	i := strings.last_index(name, " (")
	if i < 0 || !strings.has_suffix(name, ")") do return name, ""
	level = strings.to_lower(name[i + 2:len(name) - 1], context.temp_allocator)
	if effort_level(level) == 0 do return name, ""
	return name[:i], level
}

@(private = "file")
quota_arena: virtual.Arena
// One small arena, emptied by every refresh.
@(private = "file")
panel_quota_alloc :: proc() -> runtime.Allocator {return virtual.arena_allocator(&quota_arena)}

// Models the account can use, asked from the agent itself in a thread (up to 2 s).
Agy_Model :: struct {
	id, base, level: string,
	levels:          []string, // Codex
}
Model_List :: struct {
	mu:      sync.Mutex,
	list:    []Agy_Model, // set once, never freed
	started: bool,
}
model_lists: [Agent_Kind]Model_List

models_load :: proc(kind: Agent_Kind) {
	if model_lists[kind].started do return
	model_lists[kind].started = true
	thread.create_and_start_with_poly_data(kind, proc(kind: Agent_Kind) {
		defer free_all(context.temp_allocator)
		command: []string = {"agy", "models"}
		if kind == .Codex do command = {"codex", "debug", "models"}
		out: [dynamic]u8
		defer delete(out)
		if r, w, perr := os.pipe(); perr == nil {
			p, err := os.process_start({command = command, stdout = w})
			os.close(w)
			buf: [4096]u8
			for err == nil {
				n, rerr := os.read(r, buf[:])
				if n > 0 do append(&out, ..buf[:n])
				if n <= 0 || rerr != nil || len(out) > 16 << 20 do break
			}
			os.close(r)
			if err == nil do _, _ = os.process_wait(p) // gives its handle back
		}
		list := parse_codex_models(out[:]) if kind == .Codex else parse_agy_models(string(out[:]))
		l := &model_lists[kind]
		sync.mutex_lock(&l.mu)
		l.list = list
		l.started = len(list) > 0 // not found or offline: the next time the menu opens tries again
		sync.mutex_unlock(&l.mu)
		push_wake()
	}, context, self_cleanup = true)
}

models_of :: proc(kind: Agent_Kind) -> []Agy_Model {
	l := &model_lists[kind]
	sync.mutex_lock(&l.mu)
	defer sync.mutex_unlock(&l.mu)
	return l.list
}

// `agy models`: lines of "id<TAB>name (Level)".
parse_agy_models :: proc(text: string, allocator := context.allocator) -> []Agy_Model {
	out := make([dynamic]Agy_Model, allocator)
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		i := strings.index_byte(line, '\t')
		if i <= 0 do continue
		base, level := split_level(strings.trim_space(line[i + 1:]))
		append(&out, Agy_Model{strings.clone(line[:i], allocator), strings.clone(base, allocator), strings.clone(level, allocator), nil})
	}
	return out[:]
}

// One entry per model: its id at the current effort level, else the first one listed.
agy_model_menu :: proc() -> [][3]string {
	list := models_of(.Antigravity)
	out := make([dynamic][3]string, context.temp_allocator)
	next: for m in list {
		for &e in out do if e[1] == m.base {
			if m.level == cp.set_effort do e[0] = m.id
			continue next
		}
		append(&out, [3]string{m.id, m.base, ""})
	}
	append(&out, [3]string{"", "その他…", "Antigravity の一覧" if len(list) > 0 || !model_lists[.Antigravity].started else "読み込み中"})
	return out[:]
}

// ---------- Codex ----------

codex_home :: proc() -> string {
	if h := os.get_env("CODEX_HOME", context.temp_allocator); h != "" do return h
	return fmt.tprintf("%s/.codex", home_dir())
}

codex_refresh :: proc() {
	cp.status_on = true // the limits are in the session file: nothing to install
	if cp.model == "" {
		if text, err := os.read_entire_file_from_path(fmt.tprintf("%s/config.toml", codex_home()), context.temp_allocator); err == nil {
			keep(&cp.model, toml_top(string(text), "model"))
			keep(&cp.set_effort, toml_top(string(text), "model_reasoning_effort"))
		}
	}
	// state_5.sqlite today; the number goes up with the schema.
	path: string
	fis, _ := os.read_all_directory_by_path(codex_home(), context.temp_allocator)
	best := -1
	for fi in fis {
		if !strings.has_prefix(fi.name, "state_") || !strings.has_suffix(fi.name, ".sqlite") do continue
		if n, ok := strconv.parse_int(fi.name[6:len(fi.name) - 7]); ok && n > best do best, path = n, fi.fullpath
	}
	if db := db_open(path) if path != "" else nil; db != nil {
		defer sq.close(db)
		// Conversations of the interactive program ("exec" and subagents are not).
		st := db_query(db, `select rollout_path from threads where cwd = ?1 and archived = 0 and source in ('cli', 'vscode') and updated_at >= ?2
			order by updated_at desc limit 1`, cp.cwd, time.time_to_unix(cp.since))
		if db_row(st) do panel_follow(db_str(st, 0))
		sq.finalize(st)
		if cp.page == 2 && app.now - cp.sessions_at > 5 {
			st = db_query(db, `select id, title, coalesce(model,''), updated_at from threads where cwd = ?1 and archived = 0 and source in ('cli', 'vscode')
				order by updated_at desc limit 15`, cp.cwd)
			sessions_from(st, proc(st: rawptr) -> time.Time {return time.unix(db_int(st, 3), 0)})
		}
	}
	panel_read()
}

// key = "value" before the first [table].
toml_top :: proc(text, key: string) -> string {
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		l := strings.trim_space(line)
		if strings.has_prefix(l, "[") do break
		if !strings.has_prefix(l, key) do continue
		l = strings.trim_space(l[len(key):])
		if !strings.has_prefix(l, "=") do continue
		l = strings.trim_space(l[1:])
		if len(l) < 2 || (l[0] != '"' && l[0] != '\'') do continue
		if end := strings.index_byte(l[1:], l[0]); end >= 0 do return l[1:1 + end]
	}
	return ""
}

codex_line :: proc(line: string) {
	wanted := false // most bytes are instructions and tool output: skip them unparsed
	for w in ([?]string{`"type":"turn_context"`, `"type":"token_count"`, `"type":"FileChange"`, `"type":"patch_apply_end"`, `"name":"update_plan"`}) do if strings.contains(line, w) {wanted = true; break}
	if !wanted do return
	v, err := json.parse_string(line, allocator = context.temp_allocator)
	if err != nil do return
	o, _ := v.(json.Object)
	p, _ := o["payload"].(json.Object)
	if jstr(o, "type") == "turn_context" {
		if m := jstr(p, "model"); m != "" do keep(&cp.model, m)
		effort := jstr(p, "effort")
		keep(&cp.set_effort, effort if effort != "" else "default")
		return
	}
	switch jstr(p, "type") {
	case "token_count":
		info, _ := p["info"].(json.Object)
		usage :: proc(info: json.Object, k: string) -> (u: [4]i64, ok: bool) {
			t := info[k].(json.Object) or_return
			cached, written := jnum(t, "cached_input_tokens"), jnum(t, "cache_write_input_tokens")
			return {jnum(t, "input_tokens") - cached - written, cached, written, jnum(t, "output_tokens")}, true // input counts all three
		}
		if u, ok := usage(info, "total_token_usage"); ok do cp.sum = u
		if u, ok := usage(info, "last_token_usage"); ok do cp.last = u
		if n := jnum(info, "model_context_window"); n > 0 do cp.status.ctx_size = n
		limits, _ := p["rate_limits"].(json.Object)
		windows: [2]Named_Window
		n := 0
		for k in ([?]string{"primary", "secondary"}) {
			w, ok := limits[k].(json.Object)
			if !ok do continue
			pct, _ := jfloat(w, "used_percent")
			windows[n] = {window_name(jnum(w, "window_minutes")), Rate_Window{true, pct, jnum(w, "resets_at")}}
			n += 1
		}
		if n == 0 do return
		virtual.arena_free_all(&quota_arena)
		cp.status.quota = slice.clone(windows[:n], panel_quota_alloc())
		for &w in cp.status.quota do w.name = strings.clone(w.name, panel_quota_alloc())
	case "patch_apply_end", "item_completed":
		it := p
		if item, ok := p["item"].(json.Object); ok do it = item
		if jstr(it, "status") == "failed" || jstr(it, "status") == "declined" do return
		changes, _ := it["changes"].(json.Object)
		names, _ := slice.map_keys(changes, context.temp_allocator)
		slice.sort(names)
		for f in names do panel_file(f)
	case "function_call":
		args, aerr := json.parse_string(jstr(p, "arguments"), allocator = context.temp_allocator)
		a, _ := args.(json.Object)
		if aerr == nil do set_todos(a["plan"], "step")
	}
}

@(private = "file")
window_name :: proc(minutes: i64) -> string {
	switch {
	case minutes == 7 * 24 * 60: return "週"
	case minutes > 0 && minutes % (24 * 60) == 0: return fmt.tprintf("%d 日", minutes / (24 * 60))
	case minutes > 0 && minutes % 60 == 0: return fmt.tprintf("%d 時間枠", minutes / 60)
	case minutes > 0: return fmt.tprintf("%d 分枠", minutes)
	}
	return "上限"
}

@(private = "file")
set_todos :: proc(list: json.Value, text: string) {
	arr, ok := list.(json.Array)
	if !ok do return
	clear(&cp.todos)
	for td in arr {
		o, _ := td.(json.Object)
		append(&cp.todos, Todo{"", strings.clone(jstr(o, text), al()), strings.clone(jstr(o, "status"), al())})
	}
}

parse_codex_models :: proc(data: []u8, allocator := context.allocator) -> []Agy_Model {
	v, err := json.parse(data, allocator = context.temp_allocator)
	o, _ := v.(json.Object)
	models, _ := o["models"].(json.Array)
	if err != nil do return nil
	out := make([dynamic]Agy_Model, allocator)
	for x in models {
		m, _ := x.(json.Object)
		if jstr(m, "visibility") != "list" do continue
		levels := make([dynamic]string, allocator)
		ls, _ := m["supported_reasoning_levels"].(json.Array)
		for l in ls {
			lo, _ := l.(json.Object)
			append(&levels, strings.clone(jstr(lo, "effort"), allocator))
		}
		append(&out, Agy_Model{strings.clone(jstr(m, "slug"), allocator), strings.clone(jstr(m, "display_name"), allocator), "", levels[:]})
	}
	return out[:]
}

codex_model_menu :: proc() -> [][3]string {
	list := models_of(.Codex)
	out := make([dynamic][3]string, context.temp_allocator)
	for m in list do append(&out, [3]string{m.id, m.base, ""})
	append(&out, [3]string{"", "その他…", "Codex の一覧" if len(list) > 0 || !model_lists[.Codex].started else "読み込み中"})
	return out[:]
}

// The levels of the current model; some have more than the usual five.
codex_effort_menu :: proc() -> [][3]string {
	for m in models_of(.Codex) {
		if m.id != cp.model || len(m.levels) == 0 do continue
		out := make([dynamic][3]string, context.temp_allocator)
		next: for l in m.levels {
			for e in EFFORTS do if e[0] == l {append(&out, e); continue next}
			append(&out, [3]string{l, l, ""})
		}
		return out[:]
	}
	return EFFORTS[:5]
}

// ---------- Gemini CLI ----------

// shortcut: the layout since projects.json (a folder name per project, *.jsonl); older versions used a hash and one JSON per session.
@(private = "file")
gemini_sessions :: proc() -> []os.File_Info {
	home := fmt.tprintf("%s/.gemini", home_dir())
	text, err := os.read_entire_file_from_path(fmt.tprintf("%s/projects.json", home), context.temp_allocator)
	if err != nil do return nil
	v, _ := json.parse_string(string(text), allocator = context.temp_allocator)
	o, _ := v.(json.Object)
	projects, _ := o["projects"].(json.Object)
	name := jstr(projects, cp.cwd)
	if !valid_session_id(name) do return nil // becomes part of a path
	return jsonl_files(fmt.tprintf("%s/tmp/%s/chats", home, name))
}

gemini_refresh :: proc() {
	if cp.model == "" {
		keep(&cp.model, "auto")
		if text, err := os.read_entire_file_from_path(fmt.tprintf("%s/.gemini/settings.json", home_dir()), context.temp_allocator); err == nil {
			v, _ := json.parse_string(string(text), allocator = context.temp_allocator)
			o, _ := v.(json.Object)
			m, _ := o["model"].(json.Object)
			if n := jstr(m, "name"); n != "" do keep(&cp.model, n)
		}
	}
	fis := gemini_sessions()
	if len(fis) > 0 && time.diff(cp.since, fis[0].modification_time) >= 0 do panel_follow(fis[0].fullpath)
	if cp.page == 2 && app.now - cp.sessions_at > 5 {
		cp.sessions_at = app.now
		clear(&cp.hits) // they point at the old ids
		virtual.arena_free_all(&cp.sess_arena)
		a := virtual.arena_allocator(&cp.sess_arena)
		out := make([dynamic]Claude_Session, a)
		buf := make([]u8, 256 << 10, context.temp_allocator)
		for fi in fis[:min(len(fis), 15)] {
			f, err := os.open(fi.fullpath)
			if err != nil do continue
			n, _ := os.read(f, buf)
			os.close(f)
			title, model := gemini_head(string(buf[:max(n, 0)]))
			if title == "" do continue // opened and left without a word
			append(&out, Claude_Session{strings.clone(strings.trim_suffix(fi.name, ".jsonl"), a), strings.clone(title, a), strings.clone(model, a), fi.modification_time})
		}
		cp.sessions = out[:]
	}
	panel_read()
}

// The first thing the user said and the first model that answered.
gemini_head :: proc(head: string) -> (title, model: string) {
	rest := head
	for line in strings.split_lines_iterator(&rest) {
		if title != "" && model != "" do break
		v, err := json.parse_string(line, allocator = context.temp_allocator)
		o, ok := v.(json.Object)
		if err != nil || !ok do continue
		switch jstr(o, "type") {
		case "gemini":
			if model == "" do model = jstr(o, "model")
		case "user":
			parts, _ := o["content"].(json.Array)
			if title != "" || len(parts) == 0 do continue
			p, _ := parts[0].(json.Object)
			t := strings.trim_space(jstr(p, "text"))
			if strings.has_prefix(t, "<session_context>") do continue
			if i := strings.index_byte(t, '\n'); i >= 0 do t = t[:i]
			title = t
		}
	}
	return
}

gemini_line :: proc(line: string) {
	if !strings.contains(line, `"type":"gemini"`) do return
	v, err := json.parse_string(line, allocator = context.temp_allocator)
	o, _ := v.(json.Object)
	if err != nil || jstr(o, "type") != "gemini" do return
	if m := jstr(o, "model"); m != "" {
		keep(&cp.model, m)
		cp.status.ctx_size = 1 << 20 if strings.has_prefix(m, "gemini-") else 0
	}
	if t, ok := o["tokens"].(json.Object); ok {
		cached := jnum(t, "cached")
		cur := [4]i64{jnum(t, "input") - cached, cached, 0, jnum(t, "output") + jnum(t, "thoughts")} // input counts the cached ones too
		// An answer is written again, with the same id, whenever one of its tools moves on: count it once.
		id := jstr(o, "id")
		if id != "" && id == cp.last_id do cp.sum -= cp.last
		cp.sum += cur
		cp.last = cur
		keep(&cp.last_id, id)
	}
	calls, _ := o["toolCalls"].(json.Array)
	for x in calls {
		c, _ := x.(json.Object)
		if jstr(c, "status") != "success" do continue
		args, _ := c["args"].(json.Object)
		switch jstr(c, "name") {
		case "write_file", "replace": panel_file(jstr(args, "file_path"))
		case "write_todos": set_todos(args["todos"], "description")
		}
	}
}
