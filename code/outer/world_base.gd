extends Node3D
## 门外大厅 / 门内世界两个场景共享的编排基类。
##
## 拆场景后，world.gd 里那些「与在哪个世界无关」的逻辑都归拢到这里：
## 输入兜底、触屏控制层、鼠标捕获、掉落保护、复位、调试面板刷新、联机层启动、战斗反馈。
## 子类（lobby.gd / inner_main.gd）只负责各自的节点引用与入口逻辑。
##
## 坐标基准（v1.4 / §11.1）：本类只用**脚底**坐标（掉落保护 FALL_LIMIT / 复位落点），
## 头部基准的换算全在 player_fp 与 net_sync 里，别在这里加减 1.65。
##
## 约定：两个场景里玩家节点都叫 $Player、HUD 都叫 $HUD（hud.tscn 的实例）、
## 本界落点节点都叫 $Spawn，基类据此取用，子类 _ready 里赋值。

## 方案B 触屏控制层脚本（运行时构建，不进 .tscn；键鼠平台不实例化）。
const TouchControlsScript := preload("res://code/outer/touch_controls.gd")

## 传送后的冷却时间（秒）：防止落地瞬间又被感应区触发一次。
const TELEPORT_COOLDOWN := 1.2
## 没有地形时的绝对掉落线（门外大厅沿用；门内已改用地形相对判据，见 _process）。
const FALL_LIMIT := -40.0
## 比「当地地面」再低这么多米就算掉出去了（门内 30km 地形用这个判据）。
## 给足容差：地形起伏大，站在悬崖边短暂腾空是正常的，不能一腾空就判掉落。
const FALL_BELOW_GROUND := 250.0

const HINT_TEXT := "WASD 移动   ·   Shift 疾行   ·   空格 跳跃   ·   左键 攻击   ·   Q 复活濒死者   ·   E 角色面板   ·   走近光柱进入门内世界（单向）   ·   Esc 释放鼠标   ·   R 复位   ·   F3 调试面板   ·   F4 碰撞箱   ·   H 关闭本说明"
## 触屏平台的提示文案（与键鼠不同源，没有 Esc / F3 / H 这些键盘操作）。
const HINT_TEXT_TOUCH := "左侧拖动移动（推到底疾行）　·　右侧拖动转向　·　右下跳跃　·   轻点屏幕 攻击　·　走近光柱入门（单向）"

## 万一 project.godot 里的输入动作丢了，运行时补一份，保证一定操作得起来。
const FALLBACK_ACTIONS := {
	"move_forward": [KEY_W, KEY_UP],
	"move_back": [KEY_S, KEY_DOWN],
	"move_left": [KEY_A, KEY_LEFT],
	"move_right": [KEY_D, KEY_RIGHT],
	"jump": [KEY_SPACE],
	"sprint": [KEY_SHIFT],
	"reset_player": [KEY_R],
	"toggle_debug": [KEY_F3],
	"toggle_help": [KEY_H],
	"toggle_hitbox": [KEY_F4],
}

## 故意不写类型标注：player_fp.gd / hud.gd 上是自定义方法，
## 一旦静态类型成 Node3D / CanvasLayer，调用 teleport_to_point() / set_hint() 就会报“找不到成员”。
var _player = null
var _hud = null
## 本界落点（掉落保护 / 按 R 复位时送回去），子类在 _ready 里指认。
var _spawn_point = null
## 方案B 触屏控制层（仅触屏设备创建，否则 null）。故意不写类型标注。
var _touch = null
## 联机同步层（code/net/net_sync.gd）。用代码挂上来而不是改场景文件；
## 只有门内世界会调用 _setup_net_sync()，门外保持 null（纯离线等待界面）。
## 故意不写类型标注：net_sync.gd 上是自定义脚本，静态类型成 Node 会报找不到成员。
var _net_sync = null
## 角色面板（code/outer/character_panel.gd），E 键展开。同样用代码挂。
var _panel = null
## v1.13：HTML 模式下卡片是否打开（Godot 面板不存在时用这个记状态）。
var _panel_open_html := false

var _cooldown: float = 0.0
var _speed_accum: float = 0.0


func _process(delta: float) -> void:
	_cooldown = maxf(_cooldown - delta, 0.0)

	# 掉落保护：地形改成 30km 真实尺度后，绝对高度不再有意义（峰高 3000m、
	# 谷底可能在海平面以下），所以判据改成「比**当地地面**低这么多」才算掉出去。
	# 没有地形时（大厅 / 地图未加载）退回旧的绝对判据。
	if _player != null and not bool(_player.spectating):
		var limit := FALL_LIMIT
		var wm = _world_map()
		if wm != null and wm.has_method("ground_y_at_global"):
			var ground := float(wm.call("ground_y_at_global", _player.global_position))
			if is_finite(ground):
				# 注意是**减**：低于地面 250m 才算掉出去。
				# （早期误写成 ground + FALL_BELOW_GROUND，导致玩家在空中时
				#   y 永远小于「地面+250」，每帧被判掉落、反复传送回出生点。）
				limit = ground - FALL_BELOW_GROUND
		if _player.global_position.y < limit:
			_respawn()

	# 调试面板的读数每 0.1 秒刷一次就够了，别每帧都拼字符串。
	# 面板隐藏时干脆不算，省掉无意义的字符串拼接（帧率取的是 Engine 的统计值，代价极低）。
	_speed_accum += delta
	if _speed_accum >= 0.1 and _hud != null and _player != null:
		_speed_accum = 0.0
		if _hud.is_debug_visible():
			_hud.set_fps(Engine.get_frames_per_second())
			_hud.set_latency(_latency_ms())
			_hud.set_speed(_player.get_horizontal_speed())
			_hud.set_coords(_player.global_position)
			_hud.set_facing(_player.get_yaw_degrees())
		_refresh_life_hud()


## 取本界的地形加载器（门内世界才有，门外大厅返回 null）。
## 用属性名探测而不是类型标注：InnerWorld 的自定义成员在静态类型 Node3D 上不存。
func _world_map():
	var world := get_node_or_null("InnerWorld")
	if world == null:
		return null
	return world.get("world_map")


## 把服务端权威的血量 / 灵力 / 等级 / 生死倒计时刷到 HUD。
## v1.4 §12：顺带把自身红名标记刷到 HUD 的徽标上（state 响应的 `red`）。
func _refresh_life_hud() -> void:
	if _net_sync == null or _hud == null or not _hud.has_method("set_life"):
		return
	if not _net_sync.has_method("self_state"):
		return
	var st: Dictionary = _net_sync.call("self_state")
	if st.is_empty():
		return
	_hud.call(
		"set_life",
		float(st.get("hp", 0.0)), float(st.get("hp_max", 100.0)),
		float(st.get("spirit", 0.0)), int(st.get("level", 1)),
		int(st.get("kills", 0)), int(st.get("deaths", 0)),
		float(st.get("dying_remaining", 0.0)), float(st.get("spectator_remaining", 0.0))
	)
	if _hud.has_method("set_red"):
		_hud.call("set_red", bool(st.get("red", false)))
	# v1.12：昵称同源推送（服务端权威 user_name → player_name；set_user_name 幂等，
	# 值没变就是 no-op，0.1s 一推无压力）。
	if _hud.has_method("set_user_name") and _net_sync.has_method("user_name"):
		_hud.call("set_user_name", str(_net_sync.call("user_name")))
	# v1.8：面板卡片内的完整状态条由 HUD 构建并挂在面板 _root 下（attach_card_status），
	# 数据与本 HUD 左上精简条同源——上面的 set_life 会同步刷新两者，无需再喂面板。


## 战斗反馈（net_sync 的 combat_message）：命中给「部位 × 倍率 伤害」，未命中给原因。
## 只是屏幕下方一条短提示，不参与任何结算（判定全在服务端，见 protocol.md §11.3）。
func _on_combat_message(text: String, good: bool) -> void:
	if _hud != null and _hud.has_method("show_toast"):
		_hud.call("show_toast", text, good)


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		# 面板开着时 Esc 只关面板，不释放鼠标（避免「关面板 = 丢视角」）
		if _panel != null and _panel.has_method("is_open") and bool(_panel.call("is_open")):
			toggle_panel()
		else:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		get_viewport().set_input_as_handled()
		return

	if event is InputEventMouseButton:
		# 触屏平台不做鼠标捕获（触摸会被模拟成鼠标点击，误触发捕获）。
		if _touch == null:
			var click := event as InputEventMouseButton
			if click.pressed:
				# 面板展开时不接攻击 / 不抢鼠标：鼠标要留给按钮点击
				if _panel != null and _panel.has_method("is_open") and bool(_panel.call("is_open")):
					return
				if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
					if click.button_index == MOUSE_BUTTON_LEFT:
						_try_attack()
						get_viewport().set_input_as_handled()
				else:
					Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
					get_viewport().set_input_as_handled()
		return

	if event is InputEventKey:
		var key := event as InputEventKey
		# Q = 复活最近的濒死者（v1.5 从 E 挪过来，E 让给面板）
		if key.pressed and not key.echo and key.physical_keycode == KEY_Q:
			_try_revive()
			get_viewport().set_input_as_handled()
			return
		# E = 展开 / 收起角色面板（v1.5）
		if key.pressed and not key.echo and key.physical_keycode == KEY_E:
			toggle_panel()
			get_viewport().set_input_as_handled()
			return

	if event.is_action_pressed("reset_player"):
		_respawn()
		get_viewport().set_input_as_handled()


## 当前网络延迟（毫秒，平滑值）。未联机 / 联机层缺失时返回 -1，HUD 会显示“未连接”。
func _latency_ms() -> float:
	if _net_sync == null or not _net_sync.has_method("latency_ms"):
		return -1.0
	return float(_net_sync.call("latency_ms"))


## 左键攻击最近的玩家（濒死 / 旁观时不允许行动）。
func _try_attack() -> void:
	if _net_sync == null or _player == null:
		return
	if bool(_player.frozen) or bool(_player.spectating):
		return
	if _net_sync.has_method("attack_nearest"):
		_net_sync.call("attack_nearest")


## E 复活最近的濒死玩家（5 秒窗口内）。
func _try_revive() -> void:
	if _net_sync == null or _player == null:
		return
	if bool(_player.frozen) or bool(_player.spectating):
		return
	if _net_sync.has_method("revive_nearest"):
		_net_sync.call("revive_nearest")


## 送回本界落点（掉出去或按 R 时用）。子类可通过覆写 _respawn 改成“按坐标落点”。
func _respawn() -> void:
	if _player == null:
		return
	if _spawn_point != null:
		_player.teleport_to(_spawn_point)
	_cooldown = TELEPORT_COOLDOWN
	if _hud != null:
		_hud.flash_white()


## 联机同步层只启动一次（门内世界进入时调用）；门外等待期永不调用，_net_sync 保持 null。
func _setup_net_sync() -> void:
	if _net_sync != null:
		return
	var script: Variant = load("res://code/net/net_sync.gd")
	if script == null:
		push_warning("未找到 net_sync.gd，联机同步已关闭")
		return
	_net_sync = script.new()
	_net_sync.name = "NetSync"
	add_child(_net_sync)
	# 战斗反馈（命中部位 / 伤害 / 未命中原因）从联机层一路弹到 HUD 下方的一条短提示。
	if _net_sync.has_signal("combat_message"):
		_net_sync.connect("combat_message", _on_combat_message)
	_net_sync.setup(_player, self)


## 联机同步层（可能为 null）。net_sync.gd 内部会回调它取当前世界 / 玩家等信息。
func net_sync():
	return _net_sync


## 角色面板（可能为 null）。HUD / 联机层要往里喂数据时用。
func character_panel():
	return _panel


## 角色面板：v1.13 起由 HUD 的 HTML 层（毛玻璃卡片）承担，
## 不再实例化 Godot 版 character_panel.tscn（那套约 1000 行的控件布局已废弃，
## 但文件保留以便 USE_HTML_HUD=false 时回退）。
func _setup_character_panel() -> void:
	if _panel != null or _hud == null:
		return
	# HTML HUD 可用 → 面板交给 HTML，不建 Godot 面板。
	if _hud.get("_html_hud") != null:
		return
	var scene: Variant = load("res://Scenes/outer/character_panel.tscn")
	if scene == null:
		push_warning("未找到 character_panel.tscn，E 面板已关闭")
		return
	_panel = scene.instantiate()
	_panel.name = "CharacterPanel"
	_hud.add_child(_panel)
	# v1.8：把卡片内容根交给 HUD——HUD 把「完整 #status(头像+四条+LV)」挂进卡片，
	# 面板打开时左上角精简条隐藏、由卡片内完整条接管。
	if _hud.has_method("attach_card_status") and _panel.has_method("get_card_content_root"):
		var content: Control = _panel.call("get_card_content_root")
		_hud.call("attach_card_status", content)
	if _panel.has_signal("panel_visibility_changed"):
		_panel.connect("panel_visibility_changed", _on_panel_visibility_changed, CONNECT_DEFERRED)
	# 初始同步一次（面板默认关闭，但要确保 HUD 左上角精简条处于可见状态）
	_on_panel_visibility_changed(false)


## 面板开合：展开时释放鼠标（要能点按钮），收起时恢复捕获（回到第一人称）。
## v1.13：HTML 模式下由 HUD 的毛玻璃卡片承载，这里只同步鼠标模式。
func _on_panel_visibility_changed(open_now: bool) -> void:
	if _hud != null and _hud.has_method("set_panel_open"):
		_hud.call("set_panel_open", open_now)
	if _touch != null:
		return
	Input.mouse_mode = (Input.MOUSE_MODE_VISIBLE if open_now
		else Input.MOUSE_MODE_CAPTURED)


## E 键：展开 / 收起角色面板。
func toggle_panel() -> void:
	# HTML 模式：不经过 Godot 面板，直接翻转 HUD 的卡片状态。
	if _panel == null and _hud != null and _hud.get("_html_hud") != null:
		var now_open: bool = bool(_panel_open_html)
		_panel_open_html = not now_open
		_on_panel_visibility_changed(not now_open)
		return
	if _panel == null:
		_setup_character_panel()
	if _panel == null:
		return
	if _panel.has_method("toggle_open"):
		_panel.call("toggle_open")


## 触屏 / 移动平台：运行时构建方案B 控制层并交给 player 轮询；键鼠平台直接返回（_touch 保持 null）。
## 用 HUD（CanvasLayer）当父节点：控件直接叠在游戏画面之上，且不影响世界坐标。
func _setup_touch_controls() -> void:
	var use_touch := OS.has_feature("mobile") or DisplayServer.is_touchscreen_available()
	if not use_touch:
		_hud.set_hint(HINT_TEXT)
		return
	_touch = TouchControlsScript.new()
	_touch.name = "TouchControls"
	_hud.add_child(_touch)
	if _player != null:
		_player.touch_controls = _touch
	_hud.set_hint(HINT_TEXT_TOUCH)


## 键鼠平台：捕获鼠标做视角；触屏平台不捕获，视角交给拖拽手势。
## 顺便把角色面板挂上（两个场景都会走到这里，门内门外都能按 E）。
func _setup_mouse() -> void:
	_setup_character_panel()
	if _touch == null:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _register_fallback_actions() -> void:
	for action_name in FALLBACK_ACTIONS.keys():
		if InputMap.has_action(action_name):
			continue
		InputMap.add_action(action_name)
		for keycode in FALLBACK_ACTIONS[action_name]:
			var key_event := InputEventKey.new()
			key_event.physical_keycode = keycode
			InputMap.action_add_event(action_name, key_event)
