package wl

/*
	Bindings for libwayland-client plus the Wayland protocols KTrakker needs:

	  - org_kde_plasma_window_management (KDE-specific):
	      KWin pushes every window to us with its title and state flags
	      (ACTIVE = 0x1). This is how the tracker learns the active window.
	  - ext-idle-notify (v2, staged Wayland protocol):
	      get_input_idle_notification(ms, seat) fires `idled` after the given
	      timeout without keyboard/mouse input, and `resumed` on the next input.

	  Sources of truth for the tables below:
	    /usr/share/wayland-protocols/staging/ext-idle-notify/ext-idle-notify-v1.xml
	    /usr/share/plasma-wayland-protocols/plasma-window-management.xml

	Usage sketch:

	  display, ok := wl.connect()
	  registry    := wl.get_registry(display)
	  wl.add_registry_listener(registry, &reg_listener, nil)

	  // in the registry "global" callback, for each announced global:
	  //   mgr      := wl.bind_global(registry, name, &wl.PWM_INTERFACE,           min(version, 21))
	  //   notifier := wl.bind_global(registry, name, &wl.EXT_IDLE_NOTIFIER_V1_INTERFACE, min(version, 2))
	  //   seat     := wl.bind_global(registry, name, &wl.WL_SEAT_INTERFACE,      min(version, 5))
	  //   wl.add_pwm_listener(mgr, &pwm_listener, nil)
	  //   notif, ok := wl.create_input_idle_notification(notifier, 600_000, seat)
	  //   wl.add_idle_notification_listener(notif, &idle_listener, nil)
	  //
	  //   KWin then sends `window` / `window_with_uuid` events; answer with
	  //   wl.get_window(mgr, id) or wl.get_window_by_uuid(mgr, uuid), then
	  //   wl.add_pw_listener(window, &pw_listener, nil).
	  //
	  // Then loop:  for wl.dispatch_timeout(display, 100_000) != -1 {}
*/

import "core:c"

foreign import lib "system:wayland-client"

// =============================================================================
// Opaque handle types
//
// In C these are opaque forward-declared structs; the library hands you a
// pointer and you hand it back. We never look inside.
// =============================================================================

Wl_Display :: distinct rawptr
Wl_Proxy   :: distinct rawptr

// Timespec matches struct timespec on Linux x86-64 (clock_gettime layout).
Timespec :: struct {
	sec:  i64,
	nsec: i64,
}

// =============================================================================
// Core data structs — these MUST match /usr/include/wayland-util.h exactly,
// because libwayland reads their contents.
//
// Wl_Message.signature alphabet:
//   u = uint32   i = int32   s = string   o = object (proxy)
//   n = new_id   a = array (ptr+len)   h = fd   "" = no arguments
// =============================================================================

Wl_Message :: struct {
	name:      cstring,
	signature: cstring,
	types:     [^]^Wl_Interface,
}

Wl_Interface :: struct {
	name:         cstring,
	version:      c.int,
	method_count: c.int,
	methods:      [^]Wl_Message, // requests, indexed by opcode
	event_count:  c.int,
	events:       [^]Wl_Message, // events, indexed by opcode
}

// =============================================================================
// libwayland-client core API (function list from /usr/include/wayland-client-core.h)
// =============================================================================

WL_MARSHAL_FLAG_DESTROY :: u32(1 << 0)

@(default_calling_convention="c")
foreign lib {
	wl_display_connect          :: proc(name: cstring) -> Wl_Display ---
	wl_display_disconnect       :: proc(display: Wl_Display) ---
	wl_display_dispatch          :: proc(display: Wl_Display) -> c.int ---
	wl_display_dispatch_timeout  :: proc(display: Wl_Display, timeout: ^Timespec) -> c.int ---
	wl_display_roundtrip         :: proc(display: Wl_Display) -> c.int ---
	wl_display_flush             :: proc(display: Wl_Display) -> c.int ---
	wl_display_get_error          :: proc(display: Wl_Display) -> c.int ---

	wl_proxy_marshal_flags :: proc(proxy: Wl_Proxy, opcode: u32,
		iface:   ^Wl_Interface,
		version: u32,
		flags:   u32,
		#c_vararg args: ..any) -> Wl_Proxy ---
	wl_proxy_add_listener  :: proc(proxy: Wl_Proxy, listener: rawptr, data: rawptr) -> c.int ---
	wl_proxy_set_user_data :: proc(proxy: Wl_Proxy, data: rawptr) ---
	wl_proxy_get_user_data :: proc(proxy: Wl_Proxy) -> rawptr ---
	wl_proxy_get_version   :: proc(proxy: Wl_Proxy) -> u32 ---
	wl_proxy_get_interface :: proc(proxy: Wl_Proxy) -> ^Wl_Interface ---
	wl_proxy_destroy       :: proc(proxy: Wl_Proxy) ---
}

// libwayland's own exported interface structs (defined in the library, not
// any installed header we can include) — used when creating the registry.
foreign lib {
	wl_registry_interface: Wl_Interface
}

// =============================================================================
// Request opcodes we actually marshal
// =============================================================================

WL_DISPLAY_GET_REGISTRY :: u32(1) // wl_display request: sync=0, get_registry=1

WL_REGISTRY_BIND :: u32(0)

EXT_IDLE_NOTIFIER_DESTROY                     :: u32(0)
EXT_IDLE_NOTIFIER_GET_IDLE_NOTIFICATION       :: u32(1)
EXT_IDLE_NOTIFIER_GET_INPUT_IDLE_NOTIFICATION :: u32(2) // since v2; input-only

PWM_GET_WINDOW         :: u32(1)
PWM_GET_WINDOW_BY_UUID :: u32(2)

// NOTE: opcodes below are per the wayland-scanner-generated tables, not the
// XML reading order (there is no "highlight" request; close=4, destroy=7).
PW_DESTROY :: u32(7)

// state bits of org_kde_plasma_window.state_changed (flags bitfield)
PWM_STATE_ACTIVE            :: u32(0x1)
PWM_STATE_MINIMIZED         :: u32(0x2)
PWM_STATE_MAXIMIZED         :: u32(0x4)
PWM_STATE_FULLSCREEN        :: u32(0x8)
PWM_STATE_KEEP_ABOVE        :: u32(0x10)
PWM_STATE_KEEP_BELOW        :: u32(0x20)
PWM_STATE_ON_ALL_DESKTOPS  :: u32(0x40)
PWM_STATE_DEMANDS_ATTENTION :: u32(0x80)
PWM_STATE_SKIPTASKBAR       :: u32(0x1000)

// Highest versions our tables below describe; bind with min(advertised, these).
SUPPORTED_PWM_VERSION      :: u32(21)
SUPPORTED_EXT_IDLE_VERSION :: u32(2)
SUPPORTED_SEAT_VERSION     :: u32(5)

// =============================================================================
// Listener types — one proc field per event, in opcode order, exactly
// event_count of them (libwayland indexes this struct as a C array of
// function pointers). Callbacks are invoked via libffi with args matching
// the protocol signature, in the order shown.
// =============================================================================

// wl_registry events
Registry_Listener :: struct {
	global:        #type proc "c" (data: rawptr, registry: Wl_Proxy, name: u32, interface: cstring, version: u32),
	global_remove: #type proc "c" (data: rawptr, registry: Wl_Proxy, name: u32),
}

// ext_idle_notification_v1 events
Idle_Notification_Listener :: struct {
	idled:  #type proc "c" (data: rawptr, notif: Wl_Proxy),
	resumed: #type proc "c" (data: rawptr, notif: Wl_Proxy),
}

// org_kde_plasma_window_management events
Pwm_Listener :: struct {
	show_desktop_changed:        #type proc "c" (data: rawptr, mgr: Wl_Proxy, state: u32),
	window:                      #type proc "c" (data: rawptr, mgr: Wl_Proxy, internal_id: u32),
	stacking_order_changed:      #type proc "c" (data: rawptr, mgr: Wl_Proxy, ids: rawptr, n: u32), // 'a' = ptr+len
	stacking_order_uuid_changed: #type proc "c" (data: rawptr, mgr: Wl_Proxy, uuids: cstring),
	window_with_uuid:            #type proc "c" (data: rawptr, mgr: Wl_Proxy, internal_id: u32, uuid: cstring),
	stacking_order_changed_2:    #type proc "c" (data: rawptr, mgr: Wl_Proxy),
}

// org_kde_plasma_window events
Pw_Listener :: struct {
	title_changed:            #type proc "c" (data: rawptr, win: Wl_Proxy, title: cstring),
	app_id_changed:           #type proc "c" (data: rawptr, win: Wl_Proxy, app_id: cstring),
	state_changed:            #type proc "c" (data: rawptr, win: Wl_Proxy, flags: u32),
	virtual_desktop_changed:  #type proc "c" (data: rawptr, win: Wl_Proxy, number: i32),
	themed_icon_name_changed: #type proc "c" (data: rawptr, win: Wl_Proxy, name: cstring),
	unmapped:                 #type proc "c" (data: rawptr, win: Wl_Proxy),
	initial_state:            #type proc "c" (data: rawptr, win: Wl_Proxy),
	parent_window:            #type proc "c" (data: rawptr, win: Wl_Proxy, parent: Wl_Proxy),
	geometry:                 #type proc "c" (data: rawptr, win: Wl_Proxy, x: i32, y: i32, width: u32, height: u32),
	icon_changed:             #type proc "c" (data: rawptr, win: Wl_Proxy),
	pid_changed:              #type proc "c" (data: rawptr, win: Wl_Proxy, pid: u32),
	virtual_desktop_entered:  #type proc "c" (data: rawptr, win: Wl_Proxy, desktop_id: cstring),
	virtual_desktop_left:     #type proc "c" (data: rawptr, win: Wl_Proxy, desktop_id: cstring),
	application_menu:         #type proc "c" (data: rawptr, win: Wl_Proxy, service_name: cstring, object_path: cstring),
	activity_entered:         #type proc "c" (data: rawptr, win: Wl_Proxy, activity_id: cstring),
	activity_left:            #type proc "c" (data: rawptr, win: Wl_Proxy, activity_id: cstring),
	resource_name_changed:    #type proc "c" (data: rawptr, win: Wl_Proxy, resource_name: cstring),
	client_geometry:          #type proc "c" (data: rawptr, win: Wl_Proxy, x: i32, y: i32, width: u32, height: u32),
	mapped:                   #type proc "c" (data: rawptr, win: Wl_Proxy),
}

// =============================================================================
// Interface tables.
//
// Built at runtime by init() because they reference each other's addresses.
// The wl_registry and real wl_seat tables live inside libwayland itself —
// we use our own WL_SEAT_INTERFACE only where a request signature needs a
// seat interface pointer; no seat request is ever marshaled with it.
// =============================================================================

// request/event arrays (private)
_ext_idle_notification_methods: [1]Wl_Message
_ext_idle_notification_events:  [2]Wl_Message

_wl_seat_methods: [4]Wl_Message
_wl_seat_events:  [2]Wl_Message

_ext_idle_notifier_methods: [3]Wl_Message
_ext_idle_notifier_types:   [2]^Wl_Interface

_pwm_methods: [4]Wl_Message
_pwm_events:  [6]Wl_Message
_pwm_get_window_types: [1]^Wl_Interface

_pw_methods: [15]Wl_Message
_pw_events:  [19]Wl_Message
_pw_parent_window_types: [1]^Wl_Interface

// public interface structs — pass these to bind_global
// (globals are zero-initialized; filled in by init())
EXT_IDLE_NOTIFICATION_V1_INTERFACE: Wl_Interface
EXT_IDLE_NOTIFIER_V1_INTERFACE:      Wl_Interface
WL_SEAT_INTERFACE:                   Wl_Interface
PWM_INTERFACE:                       Wl_Interface
PW_INTERFACE:                        Wl_Interface

_init_done: bool = false

init :: proc() {
	if _init_done {
		return
	}
	_init_done = true

	// ---- ext_idle_notification_v1 ------------------------------------------------
	_ext_idle_notification_methods = {
		{"destroy", "", nil},
	}
	_ext_idle_notification_events = {
		{"idled",  "", nil},
		{"resumed", "", nil},
	}
	EXT_IDLE_NOTIFICATION_V1_INTERFACE = {
		name         = "ext_idle_notification_v1",
		version      = c.int(SUPPORTED_EXT_IDLE_VERSION),
		method_count = 1,
		methods      = cast([^]Wl_Message)&_ext_idle_notification_methods,
		event_count  = 2,
		events       = cast([^]Wl_Message)&_ext_idle_notification_events,
	}

	// ---- wl_seat ------------------------------------------------------------------
	// Only referenced from the idle-notifier request types; no request of it is
	// ever marshaled with this table. Signatures copied from wayland-scanner
	// (leading digits in a signature mean "since version N").
	_wl_seat_methods = {
		{"get_pointer", "n", nil},
		{"get_keyboard", "n", nil},
		{"get_touch",   "n", nil},
		{"release",     "5", nil},
	}
	_wl_seat_events = {
		{"capabilities", "u",  nil},
		{"name",         "2s", nil},
	}
	WL_SEAT_INTERFACE = {
		name         = "wl_seat",
		version      = c.int(SUPPORTED_SEAT_VERSION),
		method_count = 4,
		methods      = cast([^]Wl_Message)&_wl_seat_methods,
		event_count  = 2,
		events       = cast([^]Wl_Message)&_wl_seat_events,
	}

	// ---- ext_idle_notifier_v1 -----------------------------------------------------
	// get_idle_notification / get_input_idle_notification: "nuo" —
	// new_id (ext_idle_notification_v1), uint timeout, object (wl_seat)
	_ext_idle_notifier_types = {
		&EXT_IDLE_NOTIFICATION_V1_INTERFACE,
		&WL_SEAT_INTERFACE,
	}
	_ext_idle_notifier_methods = {
		{"destroy",                     "",    nil},
		{"get_idle_notification",       "nuo", cast([^]^Wl_Interface)&_ext_idle_notifier_types},
		{"get_input_idle_notification", "2nuo", cast([^]^Wl_Interface)&_ext_idle_notifier_types},
	}
	EXT_IDLE_NOTIFIER_V1_INTERFACE = {
		name         = "ext_idle_notifier_v1",
		version      = c.int(SUPPORTED_EXT_IDLE_VERSION),
		method_count = 3,
		methods      = cast([^]Wl_Message)&_ext_idle_notifier_methods,
		event_count  = 0,
		events       = nil,
	}

	// ---- org_kde_plasma_window_management -----------------------------------------
	_pwm_get_window_types = {
		&PW_INTERFACE,
	}
	_pwm_methods = {
		{"show_desktop",       "u",  nil},
		{"get_window",         "nu", cast([^]^Wl_Interface)&_pwm_get_window_types},
		{"get_window_by_uuid", "ns", cast([^]^Wl_Interface)&_pwm_get_window_types},
		{"get_stacking_order", "n",  nil}, // never sent by us
	}
	_pwm_events = {
		{"show_desktop_changed",        "u",  nil},
		{"window",                      "u",  nil},
		{"stacking_order_changed",      "a",  nil},
		{"stacking_order_uuid_changed", "s",  nil},
		{"window_with_uuid",            "us", nil},
		{"stacking_order_changed_2",     "",   nil},
	}
	PWM_INTERFACE = {
		name         = "org_kde_plasma_window_management",
		version      = c.int(SUPPORTED_PWM_VERSION),
		method_count = 4,
		methods      = cast([^]Wl_Message)&_pwm_methods,
		event_count  = 6,
		events       = cast([^]Wl_Message)&_pwm_events,
	}

	// ---- org_kde_plasma_window ------------------------------------------------------
	// Signatures copied verbatim from `wayland-scanner private-code` output on
	// plasma-window-management.xml (leading digits = "since version N"; there
	// is no `highlight` request — it is commented out in the XML).
	_pw_methods = {
		{"set_state",                        "uu",    nil},
		{"set_virtual_desktop",              "u",     nil},
		{"set_minimized_geometry",           "ouuuu", nil},
		{"unset_minimized_geometry",         "o",     nil},
		{"close",                            "",      nil},
		{"request_move",                     "3",     nil},
		{"request_resize",                   "3",     nil},
		{"destroy",                          "4",     nil},
		{"get_icon",                         "7h",    nil},
		{"request_enter_virtual_desktop",    "8s",    nil},
		{"request_enter_new_virtual_desktop", "8",    nil},
		{"request_leave_virtual_desktop",    "8s",    nil},
		{"request_enter_activity",           "14s",   nil},
		{"request_leave_activity",           "14s",   nil},
		{"send_to_output",                   "15o",   nil},
	}
	_pw_parent_window_types = {
		&PW_INTERFACE,
	}
	_pw_events = {
		{"title_changed",            "s",     nil},
		{"app_id_changed",           "s",     nil},
		{"state_changed",            "u",     nil},
		{"virtual_desktop_changed",  "i",     nil},
		{"themed_icon_name_changed", "s",     nil},
		{"unmapped",                 "",      nil},
		{"initial_state",            "4",     nil},
		{"parent_window",            "5?o",   cast([^]^Wl_Interface)&_pw_parent_window_types},
		{"geometry",                 "6iiuu", nil},
		{"icon_changed",             "7",     nil},
		{"pid_changed",              "8u",    nil},
		{"virtual_desktop_entered",  "8s",    nil},
		{"virtual_desktop_left",     "8s",    nil},
		{"application_menu",         "10ss",  nil},
		{"activity_entered",         "14s",   nil},
		{"activity_left",            "14s",   nil},
		{"resource_name_changed",    "16s",   nil},
		{"client_geometry",          "18iiuu", nil},
		{"mapped",                   "21",    nil},
	}
	PW_INTERFACE = {
		name         = "org_kde_plasma_window",
		version      = c.int(SUPPORTED_PWM_VERSION),
		method_count = 15,
		methods      = cast([^]Wl_Message)&_pw_methods,
		event_count  = 19,
		events       = cast([^]Wl_Message)&_pw_events,
	}
}

// =============================================================================
// Convenience wrappers
// =============================================================================

// Connect to the session's Wayland socket. ok is false if there is no
// Wayland session (e.g. running from a TTY/SSH).
connect :: proc() -> (display: Wl_Display, ok: bool) {
	init()
	d := wl_display_connect(nil)
	return d, rawptr(d) != nil
}

// get_registry is a static inline in the C header (not exported by the .so),
// so we replicate it: wl_display.get_registry is request opcode 1 with a
// single new_id argument.
get_registry :: proc(display: Wl_Display) -> Wl_Proxy {
	return wl_proxy_marshal_flags(cast(Wl_Proxy)display, WL_DISPLAY_GET_REGISTRY,
		&wl_registry_interface, wl_proxy_get_version(cast(Wl_Proxy)display), 0,
		nil, // new_id slot
	)
}

// dispatch blocks until at least one event has been handled; false on error.
dispatch :: proc(display: Wl_Display) -> bool {
	return wl_display_dispatch(display) != -1
}

// dispatch_timeout is dispatch with a RELATIVE timeout (seconds+nanoseconds);
// returns false only on connection error (a timeout with no events is not an
// error). NOTE: dispatch_timeout does NOT flush the output buffer — call
// wl_display_flush yourself in the loop.
dispatch_timeout :: proc(display: Wl_Display, timeout: ^Timespec) -> bool {
	return wl_display_dispatch_timeout(display, timeout) != -1
}

// Bind a global announced by the registry. Pass the interface table you want
// the new proxy to have and the version to bind (use min(advertised, max)).
bind_global :: proc(registry: Wl_Proxy, name: u32, iface: ^Wl_Interface, version: u32) -> Wl_Proxy {
	return wl_proxy_marshal_flags(registry, WL_REGISTRY_BIND, iface, version, 0,
		name,          // u32: global name
		iface.name,    // string: interface name
		version,       // u32: version
		nil,           // new_id slot — proxy is created from `iface` param
	)
}

// create_input_idle_notification fires `idled` after timeout_ms without
// keyboard/mouse input (ignores idle inhibitors on v2+), `resumed` on the
// next input. Falls back to get_idle_notification on a v1 compositor.
create_input_idle_notification :: proc(notifier: Wl_Proxy, timeout_ms: u32, seat: Wl_Proxy) -> (notif: Wl_Proxy, ok: bool) {
	ver := wl_proxy_get_version(notifier)
	opcode: u32 = EXT_IDLE_NOTIFIER_GET_IDLE_NOTIFICATION
	if ver >= 2 {
		opcode = EXT_IDLE_NOTIFIER_GET_INPUT_IDLE_NOTIFICATION
	}
	n := wl_proxy_marshal_flags(notifier, opcode, &EXT_IDLE_NOTIFICATION_V1_INTERFACE, ver, 0,
		nil,         // new_id slot
		timeout_ms,  // u32
		seat,        // object
	)
	return n, rawptr(n) != nil
}

// Ask KWin for the org_kde_plasma_window proxy of an internal window id
// (from the manager's `window` event).
get_window :: proc(mgr: Wl_Proxy, internal_id: u32) -> Wl_Proxy {
	return wl_proxy_marshal_flags(mgr, PWM_GET_WINDOW, &PW_INTERFACE, wl_proxy_get_version(mgr), 0,
		nil, // new_id slot
		internal_id,
	)
}

// Same, by uuid string (from the manager's `window_with_uuid` event).
get_window_by_uuid :: proc(mgr: Wl_Proxy, uuid: cstring) -> Wl_Proxy {
	return wl_proxy_marshal_flags(mgr, PWM_GET_WINDOW_BY_UUID, &PW_INTERFACE, wl_proxy_get_version(mgr), 0,
		nil, // new_id slot
		uuid,
	)
}

// destroy_window sends the org_kde_plasma_window.destroy destructor request
// and destroys the client-side proxy. Call it when a window is unmapped.
destroy_window :: proc(win: Wl_Proxy) {
	wl_proxy_marshal_flags(win, PW_DESTROY, nil, 0, WL_MARSHAL_FLAG_DESTROY)
}

// listener installers (typed per interface)

add_registry_listener :: proc(registry: Wl_Proxy, listener: ^Registry_Listener, data: rawptr) -> bool {
	return wl_proxy_add_listener(registry, cast(rawptr)listener, data) == 0
}

add_idle_notification_listener :: proc(notif: Wl_Proxy, listener: ^Idle_Notification_Listener, data: rawptr) -> bool {
	return wl_proxy_add_listener(notif, cast(rawptr)listener, data) == 0
}

add_pwm_listener :: proc(mgr: Wl_Proxy, listener: ^Pwm_Listener, data: rawptr) -> bool {
	return wl_proxy_add_listener(mgr, cast(rawptr)listener, data) == 0
}

add_pw_listener :: proc(win: Wl_Proxy, listener: ^Pw_Listener, data: rawptr) -> bool {
	return wl_proxy_add_listener(win, cast(rawptr)listener, data) == 0
}

// set_user_data hangs your own record pointer off a proxy (per-window state).
set_user_data :: proc(proxy: Wl_Proxy, data: rawptr) {
	wl_proxy_set_user_data(proxy, data)
}

user_data :: proc(proxy: Wl_Proxy) -> rawptr {
	return wl_proxy_get_user_data(proxy)
}

proxy_version :: proc(proxy: Wl_Proxy) -> u32 {
	return wl_proxy_get_version(proxy)
}
