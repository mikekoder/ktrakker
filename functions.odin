package main

import "core:fmt"
import "core:os"
import rl "vendor:raylib"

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
