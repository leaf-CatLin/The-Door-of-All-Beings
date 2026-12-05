extends Node
## v4.2 客户端冒烟B：world_base 接线（聊天面板 / 断线覆盖层 / 联机层信号）。
## 验证 _setup_net_sync() 把 net_sync ↔ hud ↔ world_base 三向信号接对：
##   * hud.chat_visibility_changed → 锁/解锁玩家输入
##   * hud.chat_send_requested → 联机层发送，失败弹 toast（无账号时离线直接失败）
##   * net_sync.chat_updated → hud.chat_append_messages
##   * net_sync.connection_lost / connection_restored → 覆盖层显隐 + 锁/解锁
##   * 断线覆盖显示时键盘全让路（Enter 也不开聊天）
##   * hud.disconnect_retry_requested → 联机层 retry_connection（未登录时被守卫挡住，安全）
## 全离线：不写账号 → login_with_saved_account 秒失败，绝不碰网络。
## 运行：Godot --headless --path <game> --scene res://tests/smoke_world_base_chat.tscn --quit-after 300
## 退出码：0=全部通过；1=断言失败；3=看门狗超时。

const WorldBase := preload("res://code/outer/world_base.gd")
const FakeHud := preload("res://tests/fake_hud.gd")
const FakePlayer := preload("res://tests/fake_player.gd")

var _failed: Array[String] = []
var _world = null
var _hud = null
var _player = null
var _net_sync = null


func _ready() -> void:
	get_tree().create_timer(30.0).timeout.connect(func():
		print("[WATCHDOG] 30s 未完成，异常退出")
		get_tree().quit(3)
	)
	_run()


func _run() -> void:
	_world = WorldBase.new()
	add_child(_world)
	_hud = FakeHud.new()
	_hud.name = "HUD"
	_world.add_child(_hud)
	_player = FakePlayer.new()
	_player.name = "Player"
	_world.add_child(_player)
	_world.set("_player", _player)
	_world.set("_hud", _hud)
	# 模拟 inner_main._ready 的联机层装配（不写账号 → login 秒失败，纯离线）
	_world.call("_setup_net_sync")
	_net_sync = _world.net_sync()
	await get_tree().process_frame
	_check(_net_sync != null, "_setup_net_sync 建了联机层")

	# ---- 聊天面板开合 → 输入锁 ----
	_hud.toggle_chat()
	_check(_player.input_locked, "聊天打开 → 锁玩家输入")
	_hud.toggle_chat()
	_check(not _player.input_locked, "聊天关闭 → 解锁")
	_hud.set_chat_open(true)
	_check(_player.input_locked, "set_chat_open(true) → 锁定")
	_hud.set_chat_open(false)
	_check(not _player.input_locked, "set_chat_open(false) → 解锁")

	# ---- 发送失败 → toast（未登录，离线路径）----
	_hud.chat_send_requested.emit("你好")
	await get_tree().process_frame
	_check(_hud.toast_log.size() >= 1 and str(_hud.toast_log[-1]).contains("聊天发送失败"),
		"发送失败弹 toast（含 聊天发送失败）= " + str(_hud.toast_log[-1] if _hud.toast_log.size() > 0 else ""))

	# ---- 联机层新消息 → hud.chat_append_messages ----
	_net_sync.emit_signal("chat_updated", [{"id": 9, "sender_name": "张三", "body": "hi"}])
	_check(_hud.appended_rows.size() == 1 and _hud.appended_rows[0].get("id") == 9,
		"chat_updated → hud.chat_append_messages")

	# ---- open_chat：开面板 + 补拉历史（离线给空）+ 锁定 ----
	await _world.open_chat()
	_check(_hud.chat_open, "open_chat 打开聊天面板")
	await get_tree().process_frame
	_check(_player.input_locked, "open_chat 后玩家锁定")
	_check(typeof(_hud.history_rows) == TYPE_ARRAY, "open_chat 补拉历史（离线=空数组）")

	# ---- 断线：关聊天 + 覆盖层 + 锁玩家；键盘全让路 ----
	_hud.set_chat_open(false)
	_net_sync.emit_signal("connection_lost")
	_check(_hud.overlay, "connection_lost → 覆盖层显示")
	_check(_player.input_locked, "断线 → 锁玩家（禁止游玩）")
	# 覆盖层显示时按回车也不该开聊天
	var enter := InputEventKey.new()
	enter.physical_keycode = KEY_ENTER
	enter.pressed = true
	_world._unhandled_input(enter)
	_check(not _hud.chat_open, "断线覆盖时回车不打开聊天")

	# ---- 恢复：覆盖层收回 + 解锁 ----
	_net_sync.emit_signal("connection_restored")
	_check(not _hud.overlay, "connection_restored → 覆盖层收回")
	_check(not _player.input_locked, "恢复 → 解锁玩家")

	# ---- 重新连接按钮 → retry_connection（未登录守卫挡住，不炸不重连）----
	_hud.disconnect_retry_requested.emit()
	await get_tree().process_frame
	_check(_world.net_sync() == _net_sync, "重试按钮触发后联机层实例不变（守卫挡住）")

	_finish()


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("  ok  ", msg)
	else:
		push_error("FAIL " + msg)
		_failed.append(msg)


func _finish() -> void:
	if _failed.is_empty():
		print("SMOKE_OK world_base 接线（聊天 + 断线覆盖）通过")
	else:
		print("SMOKE_FAIL 失败: " + str(_failed.size()) + " 项 -> " + ", ".join(_failed))
	get_tree().quit(0 if _failed.is_empty() else 1)