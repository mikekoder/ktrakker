package main

import "core:c"
import "core:fmt"
import "core:os"
import "core:time"
import "core:time/datetime"
import "core:time/timezone"
import "monitor"
import rl "vendor:raylib"

THEME_DEFAULT_BG :: rl.Color{41, 44, 51, 255}
THEME_DEFAULT_TEXT :: rl.Color{194, 200, 208, 255}

main :: proc() {
	rl.InitWindow(640, 640, "KTrakker")

	rl.SetTargetFPS(60)

	rl.SetExitKey(nil)

	rl.GuiLoadStyle(cstring("./styles/genesis/style_genesis.rgs"))

	cps := make([]rune, 0x25FF - 32 + 1)
	for i in 0 ..< len(cps) {
		cps[i] = rune(32 + i)
	}
	font := rl.LoadFontEx(
		"./fonts/NerdwandMono-Regular.ttf",
		16,
		cast([^]rune)raw_data(cps),
		c.int(len(cps)),
	)
	rl.GuiSetFont(font)
	rl.GuiSetStyle(.DEFAULT, c.int(rl.GuiDefaultProperty.TEXT_SIZE), 16)
	rl.GuiSetStyle(
		.LISTVIEW,
		c.int(rl.GuiControlProperty.TEXT_ALIGNMENT),
		c.int(rl.GuiTextAlignment.TEXT_ALIGN_LEFT),
	)
	rl.GuiSetStyle(
		.STATUSBAR,
		c.int(rl.GuiDefaultProperty.TEXT_WRAP_MODE),
		c.int(rl.GuiTextWrapMode.TEXT_WRAP_WORD),
	)

	monitor.start(monitor.IDLE_DEFAULT_MS)

	e: monitor.Entry
	seen := 0
	win_title_buf: []u8

	list_rec := rl.Rectangle{5, 30, 600, 280}
	list_cstring := make([dynamic]cstring, 0, monitor.MAX_ENTRIES)
	list_index: i32 = 0
	list_active: i32 = 0
	list_focus: i32 = 0

	dir := create_ktrakker_dir()
	date_buf: [12]u8
	unix_now := time.time_to_unix(time.now())
	today := monitor.format_date(unix_now, date_buf[:])
	file := create_todays_tracking_file(dir, today)

	for !rl.WindowShouldClose() {
		entry_count := monitor.entry_count()
		for i in seen ..< entry_count {
			if !monitor.entry(i, &e) {
				continue
			}
			time_buf: [16]u8
			time_formatted := monitor.format_time(e.unix_time, time_buf[:])
			title := "AFK" if e.kind == .AFK else string(e.title[:e.title_len])
			list_item := fmt.caprintf("%s: %s", time_formatted, title)
			if file != nil {
				os.write_string(file, string(list_item))
				os.write_string(file, "\n")
			}
			append(&list_cstring, list_item)
		}
		seen = max(seen, entry_count)

		rl.BeginDrawing()
		rl.ClearBackground(THEME_DEFAULT_BG)

		rl.DrawTextEx(font, "Time Tracking", rl.Vector2{5, 5}, 16, 2, THEME_DEFAULT_TEXT)

		if len(list_cstring) > 0 {
			rl.GuiListViewEx(
				list_rec,
				&list_cstring[0],
				i32(entry_count),
				&list_index,
				&list_active,
				&list_focus,
			)
		} else {
			rl.DrawTextEx(
				font,
				"Waiting for activity...",
				rl.Vector2{10, 40},
				16,
				2,
				THEME_DEFAULT_TEXT,
			)
		}

		if list_active >= 0 && len(list_cstring) > 0 {
			draw_status_bar(list_cstring[list_active], font)
		}

		rl.EndDrawing()
	}

	monitor.stop()

	rl.CloseWindow()
}

draw_status_bar :: proc(active_item: cstring, font: rl.Font) {
	rl.GuiSetStyle(
		.DEFAULT,
		c.int(rl.GuiDefaultProperty.TEXT_WRAP_MODE),
		c.int(rl.GuiTextWrapMode.TEXT_WRAP_WORD),
	)
	rl.GuiSetStyle(
		.DEFAULT,
		c.int(rl.GuiDefaultProperty.TEXT_ALIGNMENT_VERTICAL),
		c.int(rl.GuiTextAlignmentVertical.TEXT_ALIGN_TOP),
	)
	status_bar_width := f32(rl.GetScreenWidth()) - 40
	text_size := rl.MeasureTextEx(font, active_item, 16, 2)
	lines := max(1, int(text_size.x / (status_bar_width - 12)) + 1)
	status_bar_height := f32(lines) * (text_size.y + 2) + 22
	rl.GuiStatusBar(rl.Rectangle{5, 320, status_bar_width, status_bar_height}, active_item)
	rl.GuiSetStyle(
		.DEFAULT,
		c.int(rl.GuiDefaultProperty.TEXT_ALIGNMENT_VERTICAL),
		c.int(rl.GuiTextAlignmentVertical.TEXT_ALIGN_MIDDLE),
	)
	rl.GuiSetStyle(
		.DEFAULT,
		c.int(rl.GuiDefaultProperty.TEXT_WRAP_MODE),
		c.int(rl.GuiTextWrapMode.TEXT_WRAP_NONE),
	)
}

create_ktrakker_dir :: proc() -> string {
	data := os.get_env("XDG_DATA_HOME", context.allocator)
	if data == "" {
		home := os.get_env("HOME", context.allocator)
		data = fmt.aprintf("{}/.local/share", home)
	}
	dir := fmt.aprintf("{}/ktrakker", data)
	os.make_directory_all(dir)
	return dir
}

create_todays_tracking_file :: proc(dir, today: string) -> ^os.File {
	file_path := fmt.tprintf("{}/{}.txt", dir, today)
	fmt.println("file_path", file_path)
	file, file_err := os.open(file_path, os.O_RDWR | os.O_APPEND | os.O_CREATE)
	if file_err != nil {
		fmt.eprintln("could not open log: ", file_err)
	}
	return file
}
