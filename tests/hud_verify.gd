extends Node
## HUD 桥接实机验证（godot_wry + Godot 4.7.2 + D3D12）。
##
## 验证 game/code/outer/hud_webview.gd + game/ui/hud.html 的完整链路：
##   1. WebView 挂载、res://ui/hud.html 加载
##   2. hud_ready 握手
##   3. GDScript → HTML 状态下发（昵称 / 四条 / LV / 红名）
##   4. HTML → GDScript 点击回调（hud_action）
##   5. 右键菜单被屏蔽（contextmenu preventDefault，肉眼/日志确认）
##
## 本节点自己就是宿主（实现 on_hud_action），bridge 把点击回调到这里。
## 键盘：1=下发状态 2=开面板 3=关面板 4=红名 ESC=退出

const Bridge := preload("res://code/outer/hud_webview.gd")

var _bridge: RefCounted = null
var _ready_seen := false
var _action_seen := false
var _action_log: Array = []


func _ready() -> void:
	print("[HUDVERIFY] 启动")
	_bridge = Bridge.new()
	if not _bridge.call("attach", self, self):
		print("[HUDVERIFY][FAIL] WebView 挂载失败")
		get_tree().quit(1)
		return

	# 12 秒后自动填状态并模拟一次点击，然后汇总
	get_tree().create_timer(12.0).timeout.connect(_evaluate)
	get_tree().create_timer(70.0).timeout.connect(func() -> void:
		print("[HUDVERIFY][WATCHDOG] 70s 超时")
		get_tree().quit(2)
	)


## 宿主回调：HTML 按钮点击经 bridge 转到这里。
func on_hud_action(id: String, label: String) -> void:
	_action_seen = true
	_action_log.append("%s(%s)" % [label, id])
	print("[HUDVERIFY] ✅ 收到点击: name=%s page=%s" % [label, id])


func _evaluate() -> void:
	print("========== [HUDVERIFY] 评估 ==========")
	print("握手(hud_ready): ", _ready_seen)
	_send_state()
	# 稍等再模拟点击，让状态先落地
	await get_tree().create_timer(1.0).timeout
	_simulate_click()
	await get_tree().create_timer(1.5).timeout
	print("点击回调(hud_action): ", _action_seen, " 记录=", _action_log)
	if _ready_seen and _action_seen:
		print("[HUDVERIFY] ✅ 双向链路全通（HTML ↔ GDScript）")
	else:
		print("[HUDVERIFY] ⚠ 链路不完整")
	print("[HUDVERIFY] 保持窗口 40s 供抓屏…")


func _on_page_ready() -> void:
	_ready_seen = true
	print("[HUDVERIFY] ✅ 握手成功 hud_ready")


func _send_state() -> void:
	var state := {
		"nickname": "测试玩家", "stamina": 78.0, "mana": 55.0,
		"hp": 91.0, "spirit": 34.0, "level": 27, "red": false,
	}
	_bridge.call("push_state", state)
	print("[HUDVERIFY] 已下发状态: ", state)


func _simulate_click() -> void:
	var web: Control = _bridge.get("web")
	if web == null:
		return
	web.call("eval", "(function(){var s=document.querySelector('.dock .slot');if(s)s.click();})();")
	print("[HUDVERIFY] 已模拟点击第一个 dock 按钮")


## bridge 在收到 hud_ready 时会调宿主这个方法（如果存在）。
func notify_page_ready() -> void:
	_on_page_ready()


func _input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.pressed:
		return
	match event.keycode:
		KEY_1:
			_send_state()
		KEY_2:
			_bridge.call("push_panel", "bag")
		KEY_3:
			_bridge.call("push_panel", "")
		KEY_4:
			_bridge.call("push_state", {"red": true})
		KEY_ESCAPE:
			get_tree().quit(0)
		_:
			pass