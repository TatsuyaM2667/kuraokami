package kuraokami

// Panel data of the agents other than Claude Code.
//   opencode:    its SQLite database (read-only; the library is loaded when first needed)
//   Antigravity: the JSON it hands to its statusLine command (`kuraokami agy-status`), its SQLite list
//                of conversations and `agy models`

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

PANEL_KINDS :: bit_set[Agent_Kind]{.Claude, .Opencode, .Antigravity}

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
		todos, ok := v.(json.Array)
		if err != nil || !ok do continue
		clear(&cp.todos)
		for td in todos {
			o, _ := td.(json.Object)
			append(&cp.todos, Todo{"", strings.clone(jstr(o, "content"), al()), strings.clone(jstr(o, "status"), al())})
		}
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

// Models of the account, from `agy models` (it asks the server, about 2 s): lines of "id<TAB>name (Level)".
Agy_Model :: struct {
	id, base, level: string,
}
agy_models: struct {
	mu:      sync.Mutex,
	list:    []Agy_Model, // set once, never freed
	started: bool,
}

agy_models_load :: proc() {
	if agy_models.started do return
	agy_models.started = true
	thread.create_and_start(proc() {
		r, w, perr := os.pipe()
		if perr != nil do return
		_, err := os.process_start({command = {"agy", "models"}, stdout = w})
		os.close(w)
		out: [dynamic]u8
		defer delete(out)
		buf: [4096]u8
		for err == nil {
			n, rerr := os.read(r, buf[:])
			if n > 0 do append(&out, ..buf[:n])
			if n <= 0 || rerr != nil || len(out) > 1 << 20 do break
		}
		os.close(r)
		list := parse_agy_models(string(out[:]))
		sync.mutex_lock(&agy_models.mu)
		agy_models.list = list
		agy_models.started = len(list) > 0 // not found or offline: the next time the menu opens tries again
		sync.mutex_unlock(&agy_models.mu)
		push_wake()
	}, context, self_cleanup = true)
}

parse_agy_models :: proc(text: string, allocator := context.allocator) -> []Agy_Model {
	out := make([dynamic]Agy_Model, allocator)
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		i := strings.index_byte(line, '\t')
		if i <= 0 do continue
		base, level := split_level(strings.trim_space(line[i + 1:]))
		append(&out, Agy_Model{strings.clone(line[:i], allocator), strings.clone(base, allocator), strings.clone(level, allocator)})
	}
	return out[:]
}

// One entry per model: its id at the current effort level, else the first one listed.
agy_model_menu :: proc() -> [][3]string {
	sync.mutex_lock(&agy_models.mu)
	list := agy_models.list
	sync.mutex_unlock(&agy_models.mu)
	out := make([dynamic][3]string, context.temp_allocator)
	next: for m in list {
		for &e in out do if e[1] == m.base {
			if m.level == cp.set_effort do e[0] = m.id
			continue next
		}
		append(&out, [3]string{m.id, m.base, ""})
	}
	append(&out, [3]string{"", "その他…", "Antigravity の一覧" if len(list) > 0 || !agy_models.started else "読み込み中"})
	return out[:]
}
