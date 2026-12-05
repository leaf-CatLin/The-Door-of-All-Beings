extends CanvasLayer
## 测试替身：模拟 hud.gd 在 world_base 里被调用的方法（最小实现，足够链路跑通）。
## v4.2 扩展：聊天面板 / 断线覆盖层 / 提示条的调用记录与信号（world_base 接线的
## `_hud.has_signal(...)` 需要这些信号真实存在才能连上，所以不能省）。

signal chat_send_requested(text: String)
signal chat_visibility_changed(open: bool)
signal disconnect_retry_requested

## 聊天面板当前开合（toggle_chat / set_chat_open 会翻转并广播信号）。
var chat_open := false
## 断线覆盖层当前是否可见。
var overlay := false
## show_toast 收到的文案（按序）。
var toast_log: Array = []
## chat_append_messages 收到的行（按序追加）。
var appended_rows: Array = []
## chat_set_history 最后一次收到的行。
var history_rows: Array = []


func set_hint(text: String) -> void:
	pass

func set_panel_open(open: bool) -> void:
	pass

func attach_card_status(content: Control) -> void:
	pass

func is_debug_visible() -> bool:
	return false

func set_fps(v: float) -> void:
	pass

func set_latency(v: float) -> void:
	pass

func set_speed(v: float) -> void:
	pass

func set_coords(v: Vector3) -> void:
	pass

func set_facing(v: float) -> void:
	pass

func flash_white() -> void:
	pass

func set_life(hp: float, hp_max: float, spirit: float, level: int, kills: int, deaths: int,
		dying_remaining: float, spectator_remaining: float) -> void:
	pass

func set_red(red: bool) -> void:
	pass

func set_user_name(name: String) -> void:
	pass


# ---------------------------------------------------------------- v4.2 聊天 / 断线

func toggle_chat() -> void:
	chat_open = not chat_open
	chat_visibility_changed.emit(chat_open)


func set_chat_open(open: bool) -> void:
	if chat_open == open:
		return
	chat_open = open
	chat_visibility_changed.emit(open)


func is_chat_open() -> bool:
	return chat_open


func chat_append_messages(rows: Array) -> void:
	appended_rows.append_array(rows)


func chat_set_history(rows: Array) -> void:
	history_rows = rows.duplicate()


func show_toast(text: String, good: bool) -> void:
	toast_log.append(text)


func show_disconnect_overlay() -> void:
	overlay = true


func hide_disconnect_overlay() -> void:
	overlay = false


func is_disconnect_overlay_visible() -> bool:
	return overlay