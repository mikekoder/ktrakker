package monitor

/*
	Desktop activity monitor for KDE Plasma Wayland (KWin).

	This package hides all Wayland/protocol details. It:
	  - connects to the Wayland session and binds the KWin protocols,
	  - runs a background thread that watches the active window, and
	  - watches keyboard/mouse idleness via ext-idle-notify-v2.

	It keeps an append-only log of events, readable from your GUI thread:
	  - an .Window entry whenever the active window changes,
	  - an .AFK entry when there has been no input for idle_timeout_ms,
	  - an .Window entry when activity resumes.

	Usage from main.odin:

	    import "monitor"

	    if !monitor.start(monitor.IDLE_DEFAULT_MS) { /* no Wayland session */ }

	    // once per frame:
	    afk := monitor.is_afk()
	    buf: [256]u8
	    n   := monitor.active_window(buf[:])
	    title := string(buf[:n])

	    count := monitor.entry_count()
	    e: monitor.Entry
	    for i in 0..<count {
	        if !monitor.entry(i, &e) { continue }
	        // e.kind (.Window / .AFK), string(e.title[:e.title_len]),
	        // e.unix_time — format with monitor.format_time(e.unix_time, tb[:])
	    }

	    monitor.stop() // optional; only needed for a clean shutdown
*/

import wl "../wl"
import "base:runtime"
import "core:c"
import "core:c/libc"
import "core:sync"
import "core:sys/posix"
import "core:time"

IDLE_DEFAULT_MS :: u32(600_000) // 10 minutes

MAX_TITLE :: 256
MAX_ENTRIES :: 4096
MAX_WINDOWS :: 512

Entry_Kind :: enum {
	Window,
	AFK,
}

// One row of the activity log. Copied out via entry(); the title is stored
// inline so entries never dangle.
Entry :: struct {
	title:     [MAX_TITLE]u8,
	title_len: int,
	unix_time: i64, // unix seconds
	kind:      Entry_Kind,
}

// =============================================================================
// shared state (everything under g.mtx is written by the monitor thread and
// read by your GUI thread)
// =============================================================================

Shared :: struct {
	mtx:              sync.Mutex,
	running:          bool,
	stop_requested:   bool,
	afk:              bool,
	active_title:     [MAX_TITLE]u8,
	active_title_len: int,
	entries:          [MAX_ENTRIES]Entry,
	entry_head:       int, // index of the oldest entry (ring buffer)
	entry_count:      int,
	debug_iters:      i64,
	debug_last_rc:    c.int,
	debug_err:        c.int,
}

g: Shared

// wayland handles — touched only by start/stop (sequentially) and then by the
// dispatch thread; not under the mutex.
g_display: wl.Wl_Display
g_thread: posix.pthread_t
g_registry: wl.Wl_Proxy
g_mgr: wl.Wl_Proxy
g_notifier: wl.Wl_Proxy
g_seat: wl.Wl_Proxy
g_idle_notif: wl.Wl_Proxy
g_idle_ms: u32 = IDLE_DEFAULT_MS

// per-window bookkeeping — dispatch thread only
Window_Rec :: struct {
	proxy:     wl.Wl_Proxy,
	title:     [MAX_TITLE]u8,
	title_len: int,
	active:    bool,
}
g_windows: [MAX_WINDOWS]Window_Rec
g_seen_ids: [4096]u32
g_seen_count: int

// =============================================================================
// public API
// =============================================================================

// start connects to the Wayland session and spawns the monitor thread.
// Returns false if there is no Wayland session. Safe to call twice; the second
// call is a no-op that returns true.
start :: proc(idle_timeout_ms: u32 = IDLE_DEFAULT_MS) -> bool {
	sync.mutex_lock(&g.mtx)
	already := g.running
	g.stop_requested = false
	sync.mutex_unlock(&g.mtx)
	if already {
		return true
	}

	display, ok := wl.connect()
	if !ok {
		return false
	}
	g_idle_ms = idle_timeout_ms

	registry := wl.get_registry(display)
	wl.add_registry_listener(registry, &registry_listener, nil)

	// roundtrip 1: registry globals arrive, our callbacks bind KWin's globals;
	// roundtrip 2: pushes those binds to KWin and lets its window list come
	// back so listeners are in place before the thread takes over.
	wl.wl_display_roundtrip(display)
	wl.wl_display_flush(display)
	wl.wl_display_roundtrip(display)

	g_display = display
	g_registry = registry

	sync.mutex_lock(&g.mtx)
	g.running = true
	sync.mutex_unlock(&g.mtx)

	if posix.pthread_create(&g_thread, nil, dispatch_thread, nil) != posix.Errno(0) {
		sync.mutex_lock(&g.mtx)
		g.running = false
		sync.mutex_unlock(&g.mtx)
		wl.wl_display_disconnect(display)
		g_display = wl.Wl_Display(nil)
		return false
	}
	return true
}

// stop ends the monitor thread and disconnects. Optional — process exit works
// too.
stop :: proc() {
	sync.mutex_lock(&g.mtx)
	g.stop_requested = true
	sync.mutex_unlock(&g.mtx)

	if g_thread != 0 {
		posix.pthread_join(g_thread)
		g_thread = 0
	}
	if rawptr(g_display) != nil {
		wl.wl_display_disconnect(g_display)
		g_display = wl.Wl_Display(nil)
	}

	sync.mutex_lock(&g.mtx)
	g.running = false
	sync.mutex_unlock(&g.mtx)
}

// is_afk is true while the user has had no keyboard/mouse input for
// idle_timeout_ms (until the next input).
is_afk :: proc() -> bool {
	sync.mutex_lock(&g.mtx)
	afk := g.afk
	sync.mutex_unlock(&g.mtx)
	return afk
}

// active_window copies the title of the currently active window into dst and
// returns its length (0 if none). The string view is valid until your next call.
active_window :: proc(dst: []u8) -> int {
	sync.mutex_lock(&g.mtx)
	n := copy(dst, g.active_title[:g.active_title_len])
	sync.mutex_unlock(&g.mtx)
	return n
}

// entry_count is the number of log entries (oldest first).
entry_count :: proc() -> int {
	sync.mutex_lock(&g.mtx)
	n := g.entry_count
	sync.mutex_unlock(&g.mtx)
	return n
}

// entry copies log entry `index` (0 = oldest) into dst.
entry :: proc(index: int, dst: ^Entry) -> bool {
	sync.mutex_lock(&g.mtx)
	ok := 0 <= index && index < g.entry_count
	if ok {
		dst^ = g.entries[(g.entry_head + index) % MAX_ENTRIES]
	}
	sync.mutex_unlock(&g.mtx)
	return ok
}

// format_time renders unix seconds as a local-time "HH:MM:SS" string into buf.
// Call it from one thread only (localtime uses a static buffer).
format_time :: proc(unix_time: i64, buf: []u8) -> string {
	if len(buf) == 0 {
		return ""
	}
	t := libc.time_t(unix_time)
	ltp := libc.localtime(&t)
	if rawptr(ltp) == nil {
		return ""
	}
	n := libc.strftime(cast([^]c.char)&buf[0], libc.size_t(len(buf)), "%H:%M:%S", ltp)
	return string(buf[:int(n)])
}

format_date :: proc(unix_time: i64, buf: []u8) -> string {
	if len(buf) == 0 {
		return ""
	}
	t := libc.time_t(unix_time)
	ltp := libc.localtime(&t)
	if rawptr(ltp) == nil {
		return ""
	}
	n := libc.strftime(cast([^]c.char)&buf[0], libc.size_t(len(buf)), "%Y-%m-%d", ltp)
	return string(buf[:int(n)])
}

// =============================================================================
// monitor thread
// =============================================================================

dispatch_thread :: proc "c" (arg: rawptr) -> rawptr {
	context = runtime.default_context()
	poll_timeout: wl.Timespec = {
		sec  = 0,
		nsec = 100_000_000,
	} // 100ms
	for {
		wl.wl_display_flush(g_display)
		rc := wl.wl_display_dispatch_timeout(g_display, &poll_timeout)
		sync.mutex_lock(&g.mtx)
		g.debug_iters += 1
		g.debug_last_rc = rc
		if rc == -1 {
			g.debug_err = wl.wl_display_get_error(g_display)
		}
		stop := g.stop_requested
		sync.mutex_unlock(&g.mtx)
		if rc == -1 || stop {
			break
		}
	}
	return nil
}

// debug_info exposes the dispatch thread heartbeat (temporary; for diagnosing).
debug_info :: proc() -> (iters: i64, last_rc: c.int, err: c.int) {
	sync.mutex_lock(&g.mtx)
	iters, last_rc, err = g.debug_iters, g.debug_last_rc, g.debug_err
	sync.mutex_unlock(&g.mtx)
	return
}

// =============================================================================
// internal helpers (dispatch thread side)
// =============================================================================

copy_title :: proc(dst: ^[MAX_TITLE]u8, src: cstring) -> int {
	if src == nil {
		return 0
	}
	n := int(libc.strlen(src))
	if n > MAX_TITLE - 1 {
		n = MAX_TITLE - 1
	}
	mem_copy(dst, src, n)
	return n
}

mem_copy :: proc(dst: ^[MAX_TITLE]u8, src: cstring, n: int) {
	p := cast([^]u8)src
	for i in 0 ..< n {
		dst[i] = p[i]
	}
}

now_unix :: proc() -> i64 {
	return time.time_to_unix(time.now())
}

// append_log adds an entry (caller holds no lock; takes it).
append_log :: proc(kind: Entry_Kind, title: ^[MAX_TITLE]u8, title_len: int) {
	sync.mutex_lock(&g.mtx)
	idx := (g.entry_head + g.entry_count) % MAX_ENTRIES
	e := &g.entries[idx]
	for i in 0 ..< MAX_TITLE {
		e.title[i] = 0
	}
	if title != nil {
		check_title := string(title[:title_len])
		if check_title == "plasmashell" || check_title == "KTrakker" {
			sync.mutex_unlock(&g.mtx)
			return
		}
		for i in 0 ..< title_len {
			e.title[i] = title[i]
		}
	}
	e.title_len = title_len
	e.unix_time = now_unix()
	e.kind = kind

	if g.entry_count < MAX_ENTRIES {
		g.entry_count += 1
	} else {
		g.entry_head = (g.entry_head + 1) % MAX_ENTRIES
	}
	sync.mutex_unlock(&g.mtx)
}

// publish_active updates the shared "current window" state and logs the change.
publish_active :: proc(rec: ^Window_Rec) {
	sync.mutex_lock(&g.mtx)
	for i in 0 ..< rec.title_len {
		g.active_title[i] = rec.title[i]
	}
	g.active_title_len = rec.title_len
	sync.mutex_unlock(&g.mtx)
	append_log(.Window, &rec.title, rec.title_len)
}

clear_active_if :: proc(rec: ^Window_Rec) {
	if rec.active {
		rec.active = false
		sync.mutex_lock(&g.mtx)
		g.active_title_len = 0
		sync.mutex_unlock(&g.mtx)
	}
}

window_rec_for :: proc(proxy: wl.Wl_Proxy) -> ^Window_Rec {
	for i in 0 ..< MAX_WINDOWS {
		if g_windows[i].proxy == proxy {
			return &g_windows[i]
		}
	}
	for i in 0 ..< MAX_WINDOWS {
		if rawptr(g_windows[i].proxy) == nil {
			g_windows[i] = {}
			g_windows[i].proxy = proxy
			return &g_windows[i]
		}
	}
	return nil
}

mark_seen :: proc(id: u32) -> bool {
	for i in 0 ..< g_seen_count {
		if g_seen_ids[i] == id {
			return false
		}
	}
	if g_seen_count < len(g_seen_ids) {
		g_seen_ids[g_seen_count] = id
		g_seen_count += 1
	}
	return true
}

// =============================================================================
// Wayland callbacks (dispatch thread / start's roundtrips)
// =============================================================================

registry_global :: proc "c" (
	data: rawptr,
	registry: wl.Wl_Proxy,
	name: u32,
	interface: cstring,
	version: u32,
) {
	context = runtime.default_context()

	if libc.strcmp(interface, "org_kde_plasma_window_management") == 0 {
		g_mgr = wl.bind_global(
			registry,
			name,
			&wl.PWM_INTERFACE,
			min(version, wl.SUPPORTED_PWM_VERSION),
		)
		wl.add_pwm_listener(g_mgr, &pwm_listener, nil)
	} else if libc.strcmp(interface, "ext_idle_notifier_v1") == 0 {
		g_notifier = wl.bind_global(
			registry,
			name,
			&wl.EXT_IDLE_NOTIFIER_V1_INTERFACE,
			min(version, wl.SUPPORTED_EXT_IDLE_VERSION),
		)
	} else if libc.strcmp(interface, "wl_seat") == 0 {
		g_seat = wl.bind_global(
			registry,
			name,
			&wl.WL_SEAT_INTERFACE,
			min(version, wl.SUPPORTED_SEAT_VERSION),
		)
	}

	if rawptr(g_notifier) != nil && rawptr(g_seat) != nil && rawptr(g_idle_notif) == nil {
		ok := false
		g_idle_notif, ok = wl.create_input_idle_notification(g_notifier, g_idle_ms, g_seat)
		if ok {
			wl.add_idle_notification_listener(g_idle_notif, &idle_listener, nil)
		}
	}
}

registry_global_remove :: proc "c" (data: rawptr, registry: wl.Wl_Proxy, name: u32) {}

idle_idled :: proc "c" (data: rawptr, notif: wl.Wl_Proxy) {
	context = runtime.default_context()
	sync.mutex_lock(&g.mtx)
	g.afk = true
	sync.mutex_unlock(&g.mtx)
	afk_title: [MAX_TITLE]u8
	n := copy_title(&afk_title, "AFK")
	append_log(.AFK, &afk_title, n)
}

idle_resumed :: proc "c" (data: rawptr, notif: wl.Wl_Proxy) {
	context = runtime.default_context()
	sync.mutex_lock(&g.mtx)
	g.afk = false
	active := g.active_title
	active_len := g.active_title_len
	sync.mutex_unlock(&g.mtx)
	append_log(.Window, &active, active_len)
}

pwm_show_desktop_changed :: proc "c" (data: rawptr, mgr: wl.Wl_Proxy, state: u32) {}
pwm_stacking_order_changed :: proc "c" (data: rawptr, mgr: wl.Wl_Proxy, ids: rawptr, n: u32) {}
pwm_stacking_order_uuid_changed :: proc "c" (data: rawptr, mgr: wl.Wl_Proxy, uuids: cstring) {}
pwm_stacking_order_changed_2 :: proc "c" (data: rawptr, mgr: wl.Wl_Proxy) {}

pwm_window :: proc "c" (data: rawptr, mgr: wl.Wl_Proxy, internal_id: u32) {
	context = runtime.default_context()
	if mark_seen(internal_id) {
		win := wl.get_window(mgr, internal_id)
		wl.add_pw_listener(win, &pw_listener, nil)
	}
}

pwm_window_with_uuid :: proc "c" (
	data: rawptr,
	mgr: wl.Wl_Proxy,
	internal_id: u32,
	uuid: cstring,
) {
	context = runtime.default_context()
	if mark_seen(internal_id) {
		win := wl.get_window_by_uuid(mgr, uuid)
		wl.add_pw_listener(win, &pw_listener, nil)
	}
}

pw_title_changed :: proc "c" (data: rawptr, win: wl.Wl_Proxy, title: cstring) {
	context = runtime.default_context()
	rec := window_rec_for(win)
	if rec == nil {
		return
	}
	rec.title_len = copy_title(&rec.title, title)
	if rec.active {
		// update the "current window" display, but do not spam the log
		sync.mutex_lock(&g.mtx)
		for i in 0 ..< rec.title_len {
			g.active_title[i] = rec.title[i]
		}
		g.active_title_len = rec.title_len
		sync.mutex_unlock(&g.mtx)
		append_log(.Window, &rec.title, rec.title_len)
	}
}

pw_app_id_changed :: proc "c" (data: rawptr, win: wl.Wl_Proxy, app_id: cstring) {
	context = runtime.default_context()
	rec := window_rec_for(win)
	if rec != nil && rec.title_len == 0 {
		rec.title_len = copy_title(&rec.title, app_id)
	}
}

pw_state_changed :: proc "c" (data: rawptr, win: wl.Wl_Proxy, flags: u32) {
	context = runtime.default_context()
	rec := window_rec_for(win)
	if rec == nil {
		return
	}
	was_active := rec.active
	rec.active = (flags & wl.PWM_STATE_ACTIVE) != 0
	if rec.active && !was_active {
		// exactly one window is active at a time
		for i in 0 ..< MAX_WINDOWS {
			if &g_windows[i] != rec {
				g_windows[i].active = false
			}
		}
		if rec.title_len == 0 {
			rec.title_len = copy_title(&rec.title, "(no title)")
		}
		publish_active(rec)
	}
}

pw_unmapped :: proc "c" (data: rawptr, win: wl.Wl_Proxy) {
	context = runtime.default_context()
	rec := window_rec_for(win)
	if rec != nil {
		clear_active_if(rec)
	}
	wl.destroy_window(win)
	if rec != nil {
		rec^ = {}
	}
}

pw_virtual_desktop_changed :: proc "c" (data: rawptr, win: wl.Wl_Proxy, number: i32) {}
pw_themed_icon_name_changed :: proc "c" (data: rawptr, win: wl.Wl_Proxy, name: cstring) {}
pw_initial_state :: proc "c" (data: rawptr, win: wl.Wl_Proxy) {}
pw_parent_window :: proc "c" (data: rawptr, win: wl.Wl_Proxy, parent: wl.Wl_Proxy) {}
pw_geometry :: proc "c" (
	data: rawptr,
	win: wl.Wl_Proxy,
	x: i32,
	y: i32,
	width: u32,
	height: u32,
) {}
pw_icon_changed :: proc "c" (data: rawptr, win: wl.Wl_Proxy) {}
pw_pid_changed :: proc "c" (data: rawptr, win: wl.Wl_Proxy, pid: u32) {}
pw_virtual_desktop_entered :: proc "c" (data: rawptr, win: wl.Wl_Proxy, desktop_id: cstring) {}
pw_virtual_desktop_left :: proc "c" (data: rawptr, win: wl.Wl_Proxy, desktop_id: cstring) {}
pw_application_menu :: proc "c" (
	data: rawptr,
	win: wl.Wl_Proxy,
	service_name: cstring,
	object_path: cstring,
) {}
pw_activity_entered :: proc "c" (data: rawptr, win: wl.Wl_Proxy, activity_id: cstring) {}
pw_activity_left :: proc "c" (data: rawptr, win: wl.Wl_Proxy, activity_id: cstring) {}
pw_resource_name_changed :: proc "c" (data: rawptr, win: wl.Wl_Proxy, resource_name: cstring) {}
pw_client_geometry :: proc "c" (
	data: rawptr,
	win: wl.Wl_Proxy,
	x: i32,
	y: i32,
	width: u32,
	height: u32,
) {}
pw_mapped :: proc "c" (data: rawptr, win: wl.Wl_Proxy) {}

// =============================================================================
// listener structs (field order == event opcode order)
// =============================================================================

registry_listener := wl.Registry_Listener {
	global        = registry_global,
	global_remove = registry_global_remove,
}

idle_listener := wl.Idle_Notification_Listener {
	idled   = idle_idled,
	resumed = idle_resumed,
}

pwm_listener := wl.Pwm_Listener {
	show_desktop_changed        = pwm_show_desktop_changed,
	window                      = pwm_window,
	stacking_order_changed      = pwm_stacking_order_changed,
	stacking_order_uuid_changed = pwm_stacking_order_uuid_changed,
	window_with_uuid            = pwm_window_with_uuid,
	stacking_order_changed_2    = pwm_stacking_order_changed_2,
}

pw_listener := wl.Pw_Listener {
	title_changed            = pw_title_changed,
	app_id_changed           = pw_app_id_changed,
	state_changed            = pw_state_changed,
	virtual_desktop_changed  = pw_virtual_desktop_changed,
	themed_icon_name_changed = pw_themed_icon_name_changed,
	unmapped                 = pw_unmapped,
	initial_state            = pw_initial_state,
	parent_window            = pw_parent_window,
	geometry                 = pw_geometry,
	icon_changed             = pw_icon_changed,
	pid_changed              = pw_pid_changed,
	virtual_desktop_entered  = pw_virtual_desktop_entered,
	virtual_desktop_left     = pw_virtual_desktop_left,
	application_menu         = pw_application_menu,
	activity_entered         = pw_activity_entered,
	activity_left            = pw_activity_left,
	resource_name_changed    = pw_resource_name_changed,
	client_geometry          = pw_client_geometry,
	mapped                   = pw_mapped,
}
