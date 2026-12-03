extends RefCounted
## HUD 的 HTML 层桥接（godot_wry WebView）。
##
## 职责：把 game/ui/hud.html 装进 WebView，并把 GDScript 侧的状态（昵称、四条、
## LV、红名、面板开关）下发给页面；页面里的点击经 ipc_message 回到这里，
## 由 _on_action 分发到宿主（hud.gd）的回调。
##
## 关键实现约束（实测得出，改这里前先读）：
##   1. WebView 的 url / transparent / full_window_size 必须在 add_child **之前**设。
##      原生窗口在进树瞬间创建并立即开始首次导航，后设 url 会兜底去加载作者主页
##      （github 慢 → 白屏），这是最容易踩的坑。
##   2. 页面运行在 CSS 逻辑像素里：Windows 125% DPI 下 innerWidth=922 对应
##      物理 1152。HUD 的尺寸一律按 CSS px 写，不要折算。
##   3. devtools 必须 false —— 为 true 时 Chromium 右键菜单会多出「检查」项，
##      游戏 HUD 里属于破口（右键菜单本身也在 JS 里 preventDefault 了）。

const HUD_HTML := "res://ui/hud.html"

## 宿主（hud.gd），用于把点击转回游戏逻辑。
var _host: Node = null
## WebView 节点；创建失败时为 null（调用方据此降级到 Godot 控件 HUD）。
var web: Control = null
## 页面是否已就绪（收到 hud_ready）。未就绪前的状态先缓存，就绪后一次性补发。
var _page_ready := false
## 待补发的状态（页面就绪前收到的 set_life / set_user_name）。
var _pending: Dictionary = {}
## 最近一次摘要，避免 0.1s 一次的 tick 反复 eval 相同内容（省 CPU）。
var _last_json := ""


## 创建并挂载 WebView。失败返回 false，调用方应降级。
func attach(host: Node, parent: Node) -> bool:
	if host == null or parent == null:
		return false
	if not ClassDB.class_exists("WebView"):
		push_warning("[HUD-BRIDGE] WebView 类不存在：addons/godot_wry 未安装或未启用")
		return false
	var node: Object = ClassDB.instantiate("WebView")
	if node == null or not node is Control:
		push_warning("[HUD-BRIDGE] WebView 实例化失败")
		return false

	_host = host
	web = node
	web.name = "HudWebView"

	# —— 所有属性必须在 add_child 之前设置（见文件头约束 1）——
	web.set("full_window_size", true)
	web.set("transparent", true)
	web.set("devtools", false)          # 见文件头约束 3
	web.set("forward_input_events", true)  # WebView 捕获的事件透传回游戏
	web.set("url", HUD_HTML)
	web.connect("ipc_message", Callable(self, "_on_ipc_message"))
	web.connect("page_load_finished", Callable(self, "_on_page_finished"))

	parent.add_child(web)
	return true


## 页面就绪后把整套状态补发一次（进游戏时的首帧状态）。
func flush() -> void:
	if not _page_ready or web == null:
		return
	if not _pending.is_empty():
		push_state(_pending)
		_pending.clear()


## 下发一条状态。state 支持键：
##   nickname:String  stamina/mana/hp/spirit:float(0-100)  level:int  red:bool
## 页面未就绪时先缓存，等 hud_ready 再发。
func push_state(state: Dictionary) -> void:
	if web == null:
		return
	if not _page_ready:
		_pending.merge(state, true)
		return
	var payload := {"action": "set_state", "state": state}
	# JSON 相同就不重复 eval（set_life 每 0.1s 调一次，值常常不变）
	var js_payload := JSON.stringify(payload)
	if js_payload == _last_json:
		return
	_last_json = js_payload
	web.call("eval", "window.hud && window.hud.dispatch(%s);" % js_payload)


## 卡片开关（E 键唤出的毛玻璃卡片）。page 为空 = 关闭，否则打开并落到该页。
## page 取值：skill / map / friends / bag / quest / chat / help / setting
func push_card(open_now: bool, page: String = "") -> void:
	if web == null or not _page_ready:
		return
	var js := "window.hud && window.hud.setCard(%s, %s);" % [
		"true" if open_now else "false", JSON.stringify(page)]
	web.call("eval", js)


## 列表数据下行（好友 / 背包 / 任务）。
## groups 形如 [{ "title": "在线", "rows": [{"name":"小黑","sub":"巨树之森","online":true}] }]
func push_list(kind: String, groups: Array) -> void:
	if web == null or not _page_ready:
		return
	var js := "window.hud && window.hud.setList(%s, %s);" % [
		JSON.stringify(kind), JSON.stringify(groups)]
	web.call("eval", js)


## 追加一条聊天消息（who=说话人，mine=是否自己发的）。
func push_chat(who: String, text: String, mine: bool = false) -> void:
	if web == null or not _page_ready:
		return
	var js := "window.hud && window.hud.pushChat(%s, %s, %s);" % [
		JSON.stringify(who), JSON.stringify(text), "true" if mine else "false"]
	web.call("eval", js)


## 释放 WebView（切场景 / 退出时调用，避免原生窗口泄漏）。
func detach() -> void:
	if web != null and is_instance_valid(web):
		web.queue_free()
	web = null
	_page_ready = false
	_pending.clear()
	_last_json = ""


func _on_page_finished(url: String) -> void:
	if url == "":
		return
	# 加载完成后才认为可下发（hud_ready 也会置位，这里兜底）
	if not _page_ready:
		_page_ready = true
		flush()


func _on_ipc_message(message: String) -> void:
	var data: Variant = JSON.parse_string(message)
	if not data is Dictionary:
		return
	var d: Dictionary = data
	match str(d.get("type", "")):
		"hud_ready":
			_page_ready = true
			_last_json = ""
			flush()
			if _host != null and _host.has_method("notify_page_ready"):
				_host.call("notify_page_ready")
		"hud_action":
			_on_action(str(d.get("id", "")), str(d.get("name", "")))
		_:
			pass


## HUD 按钮点击 → 宿主回调。id 来自 HTML 的 data-page（help/bag/quest/...）。
func _on_action(id: String, label: String) -> void:
	if _host != null and _host.has_method("on_hud_action"):
		_host.call("on_hud_action", id, label)