extends Node
## v4.2 客户端冒烟A：真实 hud.tscn 烘焙的聊天面板 + 断线覆盖层。
## 验节点路径（@onready）、开合 / 渲染 / 输入 / 信号，覆盖层显隐与按钮信号。
## 运行：Godot --headless --path <game> --scene res://tests/smoke_chat_ui.tscn --quit-after 300
## 退出码：0=全部通过；1=断言失败；3=看门狗超时。

var _failed: Array[String] = []
var _last_visibility := -1
var _sent_text := ""
var _retry_count := 0


func _ready() -> void:
	get_tree().create_timer(30.0).timeout.connect(func():
		print("[WATCHDOG] 30s 未完成，异常退出")
		get_tree().quit(3)
	)
	_run()


func _run() -> void:
	var hud: CanvasLayer = (load("res://Scenes/outer/hud.tscn") as PackedScene).instantiate()
	add_child(hud)
	await get_tree().process_frame
	await get_tree().process_frame

	hud.chat_visibility_changed.connect(func(open: bool) -> void:
		_last_visibility = 1 if open else 0
	)
	hud.chat_send_requested.connect(func(text: String) -> void:
		_sent_text = text
	)
	hud.disconnect_retry_requested.connect(func() -> void:
		_retry_count += 1
	)

	# ---- 初始隐藏 ----
	_check(not hud.chat_open, "聊天面板初始关闭")
	var chat_panel: Control = hud.get_node_or_null("ChatPanel")
	_check(chat_panel != null and not chat_panel.visible, "ChatPanel 节点存在且隐藏")
	var overlay: Control = hud.get_node_or_null("DisconnectOverlay")
	_check(overlay != null and not overlay.visible, "DisconnectOverlay 节点存在且隐藏")

	# ---- 开合 + 信号 ----
	hud.toggle_chat()
	_check(hud.chat_open and chat_panel.visible, "toggle_chat 打开面板")
	_check(_last_visibility == 1, "chat_visibility_changed(open=true) 已发")
	hud.toggle_chat()
	_check(not hud.chat_open and not chat_panel.visible, "toggle_chat 关闭面板")
	_check(_last_visibility == 0, "chat_visibility_changed(open=false) 已发")

	# ---- 打开时清空输入框 ----
	var input: LineEdit = hud.get_node_or_null("ChatPanel/ChatBox/VBox/InputRow/Input")
	if input != null:
		input.text = "草稿残留"
	hud.set_chat_open(true)
	_check(hud.chat_open, "set_chat_open(true)")
	_check(input == null or input.text == "", "打开时输入框被清空")

	# ---- 追加消息渲染 ----
	hud.chat_append_messages([
		{"id": 1, "sender_name": "张三", "body": "你好啊"},
		{"id": 2, "sender_name": "李四", "body": "[测试]看看b]这种"},
	])
	var rows: Array = hud.get("_chat_rows")
	_check(rows.size() == 2, "chat_append_messages 收了 2 行")
	_check(rows[0].get("sender_name") == "张三" and rows[0].get("body") == "你好啊",
		"第 1 行发送者与正文原样入列")
	# headless 下 RichTextLabel 不触发 draw 通知，解析是延迟的，_text 读不到；
	# 渲染正确性改由数据层 + 转义函数断言（真机上由 Godot 绘制）。
	var escaped: String = str(hud._tag_text("a[1]b"))
	print("  diag  _tag_text('a[1]b') = '", escaped, "'")
	_check(escaped == "a[lb]1[rb]b", "bbcode 转义 [ ] → [lb] [rb]")

	# ---- 历史替换 + 超限截断 ----
	var many: Array = []
	for i in 220:
		many.append({"id": i + 10, "sender_name": "玩家%d" % i, "body": "消息%d" % i})
	hud.chat_set_history(many)
	_check(hud.get("_chat_rows").size() == 200, "历史超 200 条被截到 200")

	# ---- 发送按钮 / 回车（直接调用内部逻辑：真实场景里按钮信号也接这俩）----
	if input != null:
		input.text = "测试消息"
	hud._on_chat_send_pressed()
	_check(_sent_text == "测试消息", "发送按钮发出 chat_send_requested")
	_check(input == null or input.text == "", "发送后输入框清空")
	hud._on_chat_text_submitted("回车消息")
	_check(_sent_text == "回车消息", "回车发出 chat_send_requested")
	# 空白不发
	_sent_text = ""
	hud._on_chat_text_submitted("   ")
	_check(_sent_text == "", "空白消息不发出")

	# ---- Esc 关聊天（hud._input 抢在 GUI 前）----
	hud.set_chat_open(true)
	var esc := InputEventKey.new()
	esc.physical_keycode = KEY_ESCAPE
	esc.pressed = true
	hud._input(esc)
	_check(not hud.chat_open, "聊天打开时 Esc 关闭面板")
	# 聊天关着时 hud._input 不干预（Esc 留给 world_base 的角色面板）
	hud._input(esc)
	_check(not hud.chat_open, "聊天关闭时 Esc 不改变状态")

	# ---- 断线覆盖层 ----
	hud.show_disconnect_overlay()
	_check(hud.is_disconnect_overlay_visible(), "覆盖层显示")
	_check(overlay.visible, "DisconnectOverlay 节点可见")
	hud._on_disconnect_retry_pressed()
	_check(_retry_count == 1, "重新连接按钮发出 disconnect_retry_requested")
	hud.hide_disconnect_overlay()
	_check(not hud.is_disconnect_overlay_visible() and not overlay.visible, "覆盖层收回")
	hud.hide_disconnect_overlay()  # 幂等：重复 hide 不炸
	_check(not hud.is_disconnect_overlay_visible(), "重复 hide 幂等")

	_finish()


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("  ok  ", msg)
	else:
		push_error("FAIL " + msg)
		_failed.append(msg)


func _finish() -> void:
	if _failed.is_empty():
		print("SMOKE_OK 聊天面板 + 断线覆盖 UI 通过")
	else:
		print("SMOKE_FAIL 失败: " + str(_failed.size()) + " 项 -> " + ", ".join(_failed))
	get_tree().quit(0 if _failed.is_empty() else 1)