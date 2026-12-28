package main

import "core:c"
import "core:fmt"
import "core:os"
import "core:time"
import "monitor"
import rl "vendor:raylib"

THEME_DEFAULT_BG :: rl.Color{41, 44, 51, 255}
THEME_DEFAULT_TEXT :: rl.Color{194, 200, 208, 255}
THEME_PRESSED_BG :: rl.Color{172, 60, 60, 255}
THEME_PRESSED_TEXT :: rl.Color{222, 222, 222, 255}

FONT_RAW :: #load("./fonts/NerdwandMono-Regular.ttf")
STYLE_RAW :: #load("./styles/genesis/style_genesis.rgs")

Menu_State :: enum {
	TRACKER,
	INFO,
}

main :: proc() {
	rl.InitWindow(640, 360, "KTrakker")

	rl.SetTargetFPS(60)

	rl.SetExitKey(nil)

	style_bytes: []u8 = STYLE_RAW
	rl.GuiLoadStyleFromMemory(&style_bytes[0], c.int(len(style_bytes)))

	font_bytes: []u8 = FONT_RAW

	cps := make([]rune, 0x25FF - 32 + 1)
	for i in 0 ..< len(cps) {
		cps[i] = rune(32 + i)
	}
	font := rl.LoadFontFromMemory(
		".ttf",
		&font_bytes[0],
		c.int(len(font_bytes)),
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

	monitor.start(monitor.IDLE_DEFAULT_MS)

	e: monitor.Entry
	seen := 0
	win_title_buf: []u8

	list_rec := rl.Rectangle{5, 30, 630, 280}
	list_cstring := make([dynamic]cstring, 0, monitor.MAX_ENTRIES)
	list_index: i32 = 0
	list_active: i32 = 0
	list_focus: i32 = 0

	home_folder := os.get_env("HOME", context.allocator)
	dir := create_ktrakker_dir()
	date_buf: [12]u8
	unix_now := time.time_to_unix(time.now())
	today := monitor.format_date(unix_now, date_buf[:])
	file := create_todays_tracking_file(dir, today)

	menu_state: Menu_State = .TRACKER

	for !rl.WindowShouldClose() {
		hovering := false

		entry_count := monitor.entry_count()
		for i in seen ..< entry_count {
			if !monitor.entry(i, &e) {
				continue
			}
			time_buf: [16]u8
			title := "AFK" if e.kind == .AFK else string(e.title[:e.title_len])
			time_formatted := monitor.format_time(e.unix_time, time_buf[:])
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

		if menu_state == .TRACKER {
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
					rl.Vector2{5, 40},
					16,
					2,
					THEME_DEFAULT_TEXT,
				)
			}

			if list_active >= 0 && list_active < i32(entry_count) {
				if gui_button(
					rl.Rectangle{5, 320, 120, 30},
					rl.GuiIconText(.ICON_FILE_COPY, "Clipboard"),
					&hovering,
					font,
					"Copy selected list item",
				) {
					rl.SetClipboardText(list_cstring[list_active])
				}
			}

			if gui_button(
				rl.Rectangle{f32(rl.GetScreenWidth() - 120 - 6), 320, 120, 30},
				rl.GuiIconText(.ICON_INFO, "INFO"),
				&hovering,
				font,
			) {
				menu_state = .INFO
			}
		} else {
			if gui_button(
				rl.Rectangle{f32(rl.GetScreenWidth() - 76), 5, 70, 40},
				rl.GuiIconText(.ICON_EXIT, "Back"),
				&hovering,
				font,
			) {
				menu_state = .TRACKER
			}
			rl.DrawTextEx(font, "Info", rl.Vector2{5, 5}, 16, 2, THEME_DEFAULT_TEXT)

			rl.DrawTextEx(
				font,
				fmt.caprintf("Activity files are saved at {}/.local/share/ktrakker/", home_folder),
				rl.Vector2{5, 65},
				16,
				2,
				THEME_DEFAULT_TEXT,
			)

			if gui_button(
				rl.Rectangle{5, 95, 200, 40},
				rl.GuiIconText(.ICON_FILE_SAVE_CLASSIC, "Open activities folder"),
				&hovering,
				font,
			) {
				_, process_err2 := os.process_start(os.Process_Desc{command = {"xdg-open", dir}})
				if process_err2 != nil {
					fmt.eprintln("Could not open file: ", process_err2)
				}
			}

			if gui_button(
				rl.Rectangle{5, 145, 80, 40},
				rl.GuiIconText(.ICON_LINK_BOXES, "Github"),
				&hovering,
				font,
				"https://github.com/mikekoder/ktrakker",
			) {
				_, process_err1 := os.process_start(
					os.Process_Desc {
						command = {"xdg-open", "https://github.com/mikekoder/ktrakker"},
					},
				)
				if process_err1 != nil {
					fmt.eprintln("Could not open link: ", process_err1)
				}
			}
		}

		rl.SetMouseCursor(hovering ? .POINTING_HAND : .DEFAULT)
		rl.EndDrawing()
	}

	monitor.stop()

	rl.CloseWindow()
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

gui_button :: proc(
	bounds: rl.Rectangle,
	text: cstring,
	hovering: ^bool,
	font: rl.Font,
	hover_message: cstring = "",
) -> bool {
	result := rl.GuiButton(bounds, text)
	if rl.CheckCollisionPointRec(rl.GetMousePosition(), bounds) {
		hovering^ = true
		if len(hover_message) > 0 {
			text_size := rl.MeasureTextEx(font, hover_message, 16, 2)
			mouse_pos := rl.GetMousePosition()
			tooltip_posx := mouse_pos.x - 50
			if mouse_pos.x < 60 {
				tooltip_posx = 5
			} else if mouse_pos.x > 580 {
				tooltip_posx = 640 - (text_size.x + 25)
			}
			tooltip_rect := rl.Rectangle {
				tooltip_posx,
				mouse_pos.y - 30,
				text_size.x + 20,
				text_size.y + 10,
			}
			rl.DrawRectangleRec(tooltip_rect, THEME_PRESSED_BG)
			rl.DrawTextEx(
				font,
				hover_message,
				rl.Vector2{tooltip_rect.x + 10, tooltip_rect.y + 5},
				16,
				2,
				THEME_PRESSED_TEXT,
			)
		}
	}
	return result
}
