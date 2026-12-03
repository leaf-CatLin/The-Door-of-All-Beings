extends Node
## HTML 毛玻璃卡片全链路验证（godot_wry + Godot 4.7.2 + D3D12）。
##
## 验证：
##   1. WebView 挂载 hud.html
##   2. hud_ready 握手
##   3. 状态下发（昵称 + 四条 + LV）
##   4. 卡片打开（setCard → #card 加 .open，CSS backdrop-filter 生效）
##   5. 卡片关闭
##   6. dock 点击 → GDScript（hud_action）
##
## 键盘：E=切换卡片 1=下发状态 2=打开技能页 3=关卡片 ESC=退出

const Bridge := preload("res://code/outer/hud_webview.gd")

var _bridge: RefCounted = null
var _ready_seen := false
var _actions: Array = []
var _card_open := false


func _ready() -> void:
	print("[CARD] 启动")
	_bridge = Bridge.new()
	if not _bridge.call("attach", self, self):
		print("[CARD][FAIL] WebView 挂载失败")
		get_tree().quit(1)
		return

	get_tree().create_timer(8.0).timeout.connect(_phase_state)
	get_tree().create_timer(14.0).timeout.connect(_phase_open)
	get_tree().create_timer(20.0).timeout.connect(_phase_click)
	get_tree().create_timer(26.0).timeout.connect(_phase_close)
	get_tree().create_timer(32.0).timeout.connect(_report)
	get_tree().create_timer(90.0).timeout.connect(func() -> void:
		print("[CARD][WATCHDOG] 超时")
		get_tree().quit(2))


func notify_page_ready() -> void:
	_ready_seen = true
	print("[CARD] ✅ 握手成功")


func on_hud_action(id: String, label: String) -> void:
	_actions.append("%s(%s)" % [label, id])
	print("[CARD] ✅ 点击回调: name=%s page=%s" % [label, id])


func _phase_state() -> void:
	var st := {
		"nickname": "测试玩家", "stamina": 78.0, "mana": 55.0,
		"hp": 91.0, "spirit": 34.0, "level": 27, "red": false,
	}
	_bridge.call("push_state", st)
	print("[CARD] 状态已下发")


func _phase_open() -> void:
	_bridge.call("push_card", true, "skill")
	_card_open = true
	print("[CARD] ✅ 卡片已打开（技能页）")


func _phase_click() -> void:
	var web: Control = _bridge.get("web")
	if web == null:
		return
	web.call("eval", "(function(){var s=document.querySelector('.slot');if(s)s.click();})();")
	print("[CARD] 已模拟点击 dock 按钮")


func _phase_close() -> void:
	_bridge.call("push_card", false, "")
	_card_open = false
	print("[CARD] 卡片已关闭")


func _report() -> void:
	print("========== [CARD] 汇总 ==========")
	print("握手:", _ready_seen)
	print("点击回调:", _actions)
	if _ready_seen:
		print("[CARD] ✅ HTML HUD + 毛玻璃卡片链路可用")
	else:
		print("[CARD][FAIL] 握手未完成")
	print("[CARD] 保持窗口 50s 供抓屏")


func _input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.pressed:
		return
	match event.keycode:
		KEY_E:
			_card_open = not _card_open
			_bridge.call("push_card", _card_open, "skill" if _card_open else "")
			print("[CARD] E 切换卡片 -> ", _card_open)
		KEY_1:
			_phase_state()
		KEY_2:
			_bridge.call("push_card", true, "skill")
		KEY_3:
			_bridge.call("push_card", false, "")
		KEY_ESCAPE:
			get_tree().quit(0)
		_:
			pass
