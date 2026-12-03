extends Node
## HUD HTML 实机验证场景（godot_wry + Godot 4.7.2 + D3D12）。
##
## 目的：在真实游戏窗口里加载 game/ui/hud.html，用假数据填充，
## 供外部抓屏检查 HUD 版面（左上昵称+四条+LV / 右侧竖排 / 左下横排）。
##
## 键盘：1 = 填充假数据；2 = 打开面板遮罩；3 = 关闭面板；ESC = 退出。

const HUD_HTML := "res://ui/hud.html"

var _web: Control = null
var _ready_page := false


func _ready() -> void:
	print("[HUDTEST] 启动")
	if not ClassDB.class_exists("WebView"):
		print("[HUDTEST][FAIL] WebView 类不存在")
		get_tree().quit(1)
		return
	var node: Object = ClassDB.instantiate("WebView")
	if node == null or not node is Control:
		print("[HUDTEST][FAIL] 实例化失败")
		get_tree().quit(1)
		return
	_web = node
	_web.name = "HudWebView"
	# —— 属性必须在 add_child 之前 ——
	_web.set("full_window_size", true)
	_web.set("transparent", true)
	# devtools 必须 false：为 true 时 Chromium 的右键菜单会多出「检查」项，
	# 在游戏 HUD 里是破口。调试期如需 DevTools，临时改这一行为 true。
	_web.set("devtools", false)
	_web.set("forward_input_events", true)
	_web.set("url", HUD_HTML)
	_web.connect("ipc_message", Callable(self, "_on_ipc"))
	_web.connect("page_load_finished", Callable(self, "_on_loaded"))
	add_child(_web)
	print("[HUDTEST] WebView 已加载 ", HUD_HTML)

	# 给外部脚本留 120s 抓屏时间
	get_tree().create_timer(120.0).timeout.connect(func() -> void:
		print("[HUDTEST] 120s 超时退出")
		get_tree().quit(0)
	)


func _on_loaded(url: String) -> void:
	print("[HUDTEST] 页面加载完成: ", url)


func _on_ipc(message: String) -> void:
	print("[HUDTEST] ipc: ", message)
	if message.contains("hud_ready"):
		_ready_page = true
		# 页面就绪后填假数据，模拟真实游戏状态
		_fill_demo.call_deferred()


func _fill_demo() -> void:
	var state := {
		"nickname": "测试玩家",
		"stamina": 78,
		"mana": 55,
		"hp": 91,
		"spirit": 34,
		"level": 27,
		"red": false,
	}
	var js := "if(window.hud){window.hud.setState(%s);}else{console.warn('hud 未定义')}" % JSON.stringify(state)
	if _web:
		_web.call("eval", js)
	print("[HUDTEST] 已下发假数据: ", state)


func _input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.pressed:
		return
	match event.keycode:
		KEY_1:
			_fill_demo()
		KEY_2:
			if _web: _web.call("eval", "window.hud && window.hud.setPanel('bag')")
			print("[HUDTEST] 打开面板 bag")
		KEY_3:
			if _web: _web.call("eval", "window.hud && window.hud.setPanel('')")
			print("[HUDTEST] 关闭面板")
		KEY_ESCAPE:
			get_tree().quit(0)