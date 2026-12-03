extends CanvasLayer
## 平视显示：穿界白光（由远及近的擦除）、按 H 显示的按键说明、按 F3 显示的调试面板。
## 全部节点的 mouse_filter 都是 IGNORE，绝不抢鼠标事件（否则鼠标视角会被面板吃掉）。
##
## 默认状态是一块干净的画面，没有任何常驻文字：
##   F3 —— 显示 / 隐藏调试面板（独立顶层 CanvasLayer，永远压在 E 角色面板之上；
##         内容：帧率、延迟、速度、坐标、朝向 + 生命 / 灵力 / 等级等原始数值）
##   H  —— 显示 / 隐藏顶部按键说明
##
## 运行时构建的两块信息（v1.4）：
##   生命面板 —— 生命 / 灵力 / 等级 / 击杀 / 死亡；
##     §12 红名时面板里多一行「红名」徽标（state 响应的 red，由 world_base 每 0.1s 喂进来）；
##   战斗提示 —— 屏幕下方一条短提示（命中部位 × 倍率 伤害 / 未命中原因），1.8 秒后淡出。
##
## 这层上有两块白：
##   Flash —— 传统的整体白闪（现在是按 R 复位时闪一下）；
##   Wipe  —— 穿界过场：用 white_wipe.gdshader 让白色从画面中心向四周铺开。

## 本地账号（离线兜底昵称）：进世界后由 world_base 喂服务端 user_name 覆盖。
const AccountStore = preload("res://code/StartCreen/account_store.gd")

## v1.13：常驻视觉层改由 HTML（godot_wry WebView）渲染。
## true  → 用 game/ui/hud.html（CSS 布局，浏览器里可调，避免 Godot 容器对齐问题）
## false → 回退到旧的 Godot 控件版状态条（保留一套可对比 / 出问题可秒切）
const USE_HTML_HUD := true

## 八个方位名，从正北开始顺时针。正北 = -Z。
const COMPASS_NAMES := ["北", "东北", "东", "东南", "南", "西南", "西", "西北"]

## 读数的三档颜色：正常 / 偏坏 / 很坏。
## 显式给定颜色，而不是“删掉 override”——加了 override 之后不指定颜色是不行的。
const COLOR_NORMAL := Color(0.76, 0.86, 0.96, 0.72)
const COLOR_WARN := Color(1.0, 0.84, 0.42, 0.9)
const COLOR_BAD := Color(1.0, 0.46, 0.42, 0.95)
## 红名（§12）专用色：比 COLOR_BAD 更饱和，和「濒死」区分开。
const COLOR_RED_NAME := Color(1.0, 0.33, 0.3, 1.0)

## 战斗提示默认停留时长（秒），之后淡出。
const TOAST_HOLD := 1.8
## 淡出时长（秒）。
const TOAST_FADE := 0.35

@onready var _flash: ColorRect = $Flash
@onready var _wipe: ColorRect = $Wipe
@onready var _hint: Label = $HintLabel
@onready var _info_panel: PanelContainer = $DebugLayer/InfoPanel
@onready var _fps_label: Label = $DebugLayer/InfoPanel/VBox/Fps
@onready var _latency_label: Label = $DebugLayer/InfoPanel/VBox/Latency
@onready var _speed_label: Label = $DebugLayer/InfoPanel/VBox/Speed
@onready var _coords_label: Label = $DebugLayer/InfoPanel/VBox/Coords
@onready var _facing_label: Label = $DebugLayer/InfoPanel/VBox/Facing
@onready var _life_label: Label = $DebugLayer/InfoPanel/VBox/Life
@onready var _spirit_label: Label = $DebugLayer/InfoPanel/VBox/Spirit
@onready var _level_label: Label = $DebugLayer/InfoPanel/VBox/Level
@onready var _kd_label: Label = $DebugLayer/InfoPanel/VBox/Kd

var _flash_tween: Tween
var _wipe_material: ShaderMaterial
## 按键说明的正文与显隐开关分开存：H 只切开关，不会把文本丢掉。
var _hint_text := ""
var _hint_shown := false

## 常驻状态栏：严格复刻 HTML #status（HTML 里它位于 #stage 卡内、随卡缩放）。
## Godot 屏上 **同一时刻只有一处** #status：
##   * E 面板关：屏幕左上条显示（昵称 + 四条 + LV，hud.gd 构建）；
##   * E 面板开：屏幕左上条隐藏，卡内完整 #status（attach_card_status 注入面板）
##     接管显示，数值同源（都走 set_life）。
var _life_root: Control
var _life_panel: Control          ## 屏幕左上 #status 横排容器（昵称 + 四条 + LV，HTML 原样）
var _ui_open := false             ## E 面板是否打开（开 → 左上条隐藏、卡内条接管）
var _bar_stamina: Dictionary      ## {root, fill} —— 体力
var _bar_mana: Dictionary         ## 技能蓝
var _bar_hp: Dictionary           ## 血量
var _bar_spirit: Dictionary       ## 灵力（升级进度）
var _digits_row: HBoxContainer    ## 等级数字（用素材库的 nums/*.svg）
## 红名徽标（§12）：只有 state.red 为真时才露面。
var _red_label: Label
## 濒死 / 旁观的中央提示（大字）。
var _death_label: Label
## 战斗提示（命中 / 未命中）的一条短提示。
var _toast_label: Label
var _toast_tween: Tween

## 数字图标的缓存：key = "0".."9" -> Texture2D
const NUM_DIR := "res://assets/icons/nums/"
static var _num_cache: Dictionary = {}

## 卡片内完整状态条（昵称 + 四条 + LV）：由 world_base 装配面板后调用
## attach_card_status() 注入。数据与左上精简条同源（set_life 一起刷）。
var _card_stamina: Dictionary = {}
var _card_mana: Dictionary = {}
var _card_hp: Dictionary = {}
var _card_spirit: Dictionary = {}
var _card_digits: HBoxContainer
var _last_life: Dictionary = {}    ## 最近一次 set_life 参数缓存，attach_card_status 时重放，保证两处条瞬间同源
## 昵称标签（屏幕左上精简条用；卡内状态条由 attach_card_status 另建并共享 _nickname 文本）。
var _nickname_label: Label
## 卡内状态条的昵称标签（面板开时接管显示，数据同一份）。
var _card_nickname_label: Label
## 当前昵称（左上条与卡内状态条共用同一份；set_user_name 幂等更新）。
var _nickname := ""

## v1.13：HTML HUD 的桥接对象（hud_webview.gd）。为 null 表示走旧 Godot 控件版。
var _html_hud: RefCounted = null
## 最近一次下发给 HTML 的完整状态，避免 0.1s tick 反复拼 JSON 做无用功。
var _html_state: Dictionary = {}
## 当前打开的卡片页（"" = 卡片关着）。用于「再点同一个按钮 = 收起」。
var _hud_page := ""


func _ready() -> void:
	_flash.color = Color(1.0, 1.0, 1.0, 0.0)
	_wipe_material = _wipe.material as ShaderMaterial
	set_wipe_progress(0.0)
	set_wipe_fade(0.0)
	# 开场什么都不显示：调试面板与按键说明都先藏起来。
	_info_panel.visible = false
	_hint_shown = false
	_apply_hint()
	_build_life_ui()
	# v1.13：常驻视觉层改用 HTML（godot_wry WebView）。挂载成功后把旧的 Godot
	# 控件版状态条藏起来（保留节点，USE_HTML_HUD=false 时可秒切回来对比）。
	if USE_HTML_HUD:
		_attach_html_hud()
	# v1.7：首帧就用 HTML 原型的 DEFAULTS 显示角色信息（离线 / 未连服务器也能看到），
	# 等服务端 state 来了再由 world_base 覆盖成真实数值。
	_set_life_defaults()
	# v1.12：昵称先用本地账号兜底（进世界后 world_base 每 0.1s 喂服务端 user_name 覆盖）。
	var account := AccountStore.read_account()
	if not account.is_empty():
		set_user_name(str(account.get("UserName", "")))


## 挂载 HTML HUD（game/ui/hud.html）。失败则保持 Godot 控件版不变（自动降级）。
func _attach_html_hud() -> void:
	var bridge := preload("res://code/outer/hud_webview.gd").new()
	if not bridge.attach(self, self):
		push_warning("[HUD] HTML HUD 挂载失败，回退到 Godot 控件版")
		return
	_html_hud = bridge
	# WebView 是原生覆盖层，不需要也不应参与 Godot 的控件层级；
	# 旧的 Godot 状态条随即隐藏，避免与 HTML 版重复显示。
	if _life_root != null:
		_life_root.visible = false


## HTML HUD 菜单点击回调（由 hud_webview.gd 的 ipc_message 分发过来）。
## id 来自 HTML 的 data-page：help / bag / quest / setting / chat / friends / map / skill / -
##
## 语义对齐原型的 openPage：点同一个按钮 = 收起，点「退出」= 收起。
func on_hud_action(id: String, label: String) -> void:
	if id == "" or id == "-":
		# 退出 / 无页面：收起卡片
		if _html_hud != null:
			_html_hud.call("push_card", false, "")
		return
	# 再点同一个页面 = 收起
	if id == _hud_page and _ui_open:
		_hud_page = ""
		if _html_hud != null:
			_html_hud.call("push_card", false, "")
		return
	_hud_page = id
	if _html_hud != null:
		_html_hud.call("push_card", true, id)


## 运行时构建常驻状态栏与中央死亡提示（不改 .tscn，避免和现有布局打架）。
##
## v1.11：**严格复刻 HTML #status**（reference/ui/hud_demo.html）：
##   * 屏上仅一处 #status：面板关 → 左上条（(22,20)，昵称 16px + 四条 + LV）；
##     面板开 → 左上条隐藏、卡内条接管（同一份数据）。
##   * 四条进度条：210 / 192 / 174 / 156 宽、11 高、圆角 6、gap 6；
##   * LV 标签 13px + 等级数字图标 27 高。
func _build_life_ui() -> void:
	_life_root = Control.new()
	_life_root.name = "LifeRoot"
	_life_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_life_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_life_root)

	# #status：左上 (22, 20)，横排 = 昵称 + 条列（HTML 原样；v1.12 去头像，昵称放条上面）。
	var status := HBoxContainer.new()
	status.name = "Status"
	status.position = Vector2(22.0, 20.0)
	status.add_theme_constant_override("separation", 12)
	status.mouse_filter = Control.MOUSE_FILTER_IGNORE
	status.visible = false          # 等第一次 set_life 再露面
	_life_panel = status
	_life_root.add_child(status)

	# #bars：左侧一列（昵称在最上 + 体力 / 技能蓝 / 血量 / 灵力），HTML 原宽 210/192/174/156
	var bars := VBoxContainer.new()
	bars.name = "Bars"
	bars.add_theme_constant_override("separation", 6)
	bars.mouse_filter = Control.MOUSE_FILTER_IGNORE
	# #bars 有 padding-top: 6px
	var bars_pad := MarginContainer.new()
	bars_pad.add_theme_constant_override("margin_top", 6)
	bars_pad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bars_pad.add_child(bars)
	status.add_child(bars_pad)

	# #nickname：当前用户昵称，4 条进度条正上方（v1.12 删除头像后改为显示昵称）。
	# 样式对齐 LV 标签：13px 淡色 + 深色描边（昵称可含字母数字，稍加字号让可读性更好）。
	_nickname_label = Label.new()
	_nickname_label.name = "Nickname"
	_nickname_label.text = ""
	_nickname_label.add_theme_font_size_override("font_size", 16)
	_nickname_label.add_theme_color_override("font_color", Color(0.933, 0.965, 0.886, 0.95))
	_nickname_label.add_theme_constant_override("outline_size", 3)
	_nickname_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.55))
	_nickname_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bars.add_child(_nickname_label)

	_bar_stamina = _make_bar("Stamina", 210.0, Color(0.498, 0.682, 0.424),
		Color(0.784, 0.902, 0.690))
	bars.add_child(_bar_stamina["root"])
	_bar_mana = _make_bar("Mana", 192.0, Color(0.310, 0.573, 0.784),
		Color(0.624, 0.816, 0.933))
	bars.add_child(_bar_mana["root"])
	_bar_hp = _make_bar("Hp", 174.0, Color(0.851, 0.329, 0.235),
		Color(1.0, 0.604, 0.478))
	bars.add_child(_bar_hp["root"])
	_bar_spirit = _make_bar("Spirit", 156.0, Color(0.875, 0.663, 0.235),
		Color(0.984, 0.953, 0.608))
	bars.add_child(_bar_spirit["root"])

	# #level：LV 标签 + 数字图（27 高），HTML 原样
	var level_row := HBoxContainer.new()
	level_row.name = "Level"
	level_row.add_theme_constant_override("separation", 2)
	level_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	level_row.custom_minimum_size = Vector2(0, 30)

	var lv_tag := Label.new()
	lv_tag.text = "LV"
	lv_tag.add_theme_font_size_override("font_size", 13)
	lv_tag.add_theme_color_override("font_color", Color(0.933, 0.965, 0.886, 0.8))
	lv_tag.add_theme_constant_override("outline_size", 3)
	lv_tag.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.55))
	level_row.add_child(lv_tag)

	_digits_row = HBoxContainer.new()
	_digits_row.name = "Digits"
	_digits_row.add_theme_constant_override("separation", 1)
	_digits_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	level_row.add_child(_digits_row)

	bars.add_child(level_row)

	# 红名徽标（§12）：保留，但不是卡片，是一行小字，压在条下面
	_red_label = _make_label(12, COLOR_RED_NAME)
	_red_label.name = "RedName"
	_red_label.visible = false
	bars.add_child(_red_label)

	_death_label = _make_label(30, COLOR_BAD)
	_death_label.name = "DeathLabel"
	_death_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_death_label.anchor_left = 0.5
	_death_label.anchor_right = 0.5
	_death_label.offset_left = -420.0
	_death_label.offset_right = 420.0
	_death_label.offset_top = 120.0
	_death_label.offset_bottom = 210.0
	_death_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_death_label.visible = false
	_life_root.add_child(_death_label)

	# 战斗提示：屏幕下方一条短提示，命中 / 未命中都往这里丢（不抢鼠标）。
	_toast_label = _make_label(20, COLOR_NORMAL)
	_toast_label.name = "CombatToast"
	_toast_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_toast_label.anchor_left = 0.5
	_toast_label.anchor_right = 0.5
	_toast_label.anchor_top = 1.0
	_toast_label.anchor_bottom = 1.0
	_toast_label.offset_left = -420.0
	_toast_label.offset_right = 420.0
	_toast_label.offset_top = -150.0
	_toast_label.offset_bottom = -110.0
	_toast_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_toast_label.visible = false
	_life_root.add_child(_toast_label)


func _make_label(size: int, color: Color) -> Label:
	var label := Label.new()
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	label.add_theme_color_override("font_shadow_color", Color(0.0, 0.0, 0.0, 0.65))
	label.add_theme_constant_override("shadow_offset_x", 1)
	label.add_theme_constant_override("shadow_offset_y", 1)
	return label


## 造一条状态条（对齐 HTML 的 .bar）：
##   外层：固定宽、11 高、圆角 6、深底 + 1px 亮边 + 内阴影
##   内层：按比例填充，中间调纯色 + 左暗右亮的水平渐变覆盖（仿 HTML 90deg 渐变），
##         带 8px 的同色外发光
## 返回 {root, fill}，fill 是 Panel，改它的 size.x 即改比例（渐变覆盖层用锚点跟随）。
func _make_bar(bar_name: String, width: float, from_color: Color, to_color: Color) -> Dictionary:
	var track := Panel.new()
	track.name = bar_name
	track.custom_minimum_size = Vector2(width, 11.0)
	track.size = Vector2(width, 11.0)
	# 放进 VBox 后不要被父容器拉宽：保持自己的 210/192/174/156 参差宽度
	track.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	track.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var track_style := StyleBoxFlat.new()
	track_style.bg_color = Color(0, 0, 0, 0.30)
	track_style.border_color = Color(1, 1, 1, 0.32)
	track_style.set_border_width_all(1)
	track_style.set_corner_radius_all(6)
	track_style.shadow_color = Color(0, 0, 0, 0.28)
	track_style.shadow_size = 2
	track_style.shadow_offset = Vector2(0, 1)
	track.add_theme_stylebox_override("panel", track_style)

	# 填充条：中间调纯色打底（渐变靠上面的覆盖层）
	var fill := Panel.new()
	fill.name = "Fill"
	fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	fill.position = Vector2(0, 0)
	fill.size = Vector2(width, 11.0)

	var fill_style := StyleBoxFlat.new()
	fill_style.bg_color = from_color.lerp(to_color, 0.5)
	fill_style.set_corner_radius_all(5)
	fill_style.shadow_color = Color(from_color.r, from_color.g, from_color.b, 0.45)
	fill_style.shadow_size = 8
	fill.add_theme_stylebox_override("panel", fill_style)

	# 水平渐变覆盖层：左透明 → 右 34% 白，模拟 HTML 的 `linear-gradient(90deg, #7fae6c, #c8e6b0)` 那种左暗右亮。
	# 锚定到 fill 全矩形（内缩 2/2/1/1），fill 宽度变化（tween）时自动跟随。
	var grad := Gradient.new()
	grad.colors = PackedColorArray([Color(1, 1, 1, 0.0), Color(1, 1, 1, 0.34)])
	var grad_tex := GradientTexture2D.new()
	grad_tex.gradient = grad
	grad_tex.width = 64
	grad_tex.height = 8
	grad_tex.fill_from = Vector2(0, 0)
	grad_tex.fill_to = Vector2(1, 0)

	var shine := TextureRect.new()
	shine.name = "Shine"
	shine.texture = grad_tex
	shine.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	shine.stretch_mode = TextureRect.STRETCH_SCALE
	shine.mouse_filter = Control.MOUSE_FILTER_IGNORE
	shine.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	shine.offset_left = 2.0
	shine.offset_right = -2.0
	shine.offset_top = 1.0
	shine.offset_bottom = -1.0
	fill.add_child(shine)

	track.add_child(fill)
	return {"root": track, "fill": fill, "width": width}


## 设置某条状态条的比例（0..1），并做一次宽度过渡。
func _set_bar_ratio(bar: Dictionary, ratio: float) -> void:
	if bar.is_empty():
		return
	var fill: Panel = bar.get("fill", null)
	if fill == null:
		return
	var w: float = float(bar.get("width", 100.0))
	var target := clampf(ratio, 0.0, 1.0) * w
	if is_equal_approx(fill.size.x, target):
		return
	# 用一个短 tween 让变化不突兀（HTML 里是 .22s 的 width 过渡）
	if fill.has_meta("tween"):
		var old: Tween = fill.get_meta("tween")
		if old != null and old.is_valid():
			old.kill()
	var tw := create_tween()
	tw.tween_property(fill, "size", Vector2(target, 11.0),
		float(_bar_transition_sec()))
	fill.set_meta("tween", tw)


## 状态条过渡时长（脚本内可调；避免每帧 new 常量）。
var BAR_TRANSITION := 0.22
func _bar_transition_sec() -> float:
	return BAR_TRANSITION


## 加载数字图标（nums/0..9.svg），带缓存。
func _load_num_icon(digit: String) -> Texture2D:
	if _num_cache.has(digit):
		return _num_cache[digit]
	var path := NUM_DIR + digit + ".svg"
	var tex: Texture2D = null
	if ResourceLoader.exists(path):
		tex = load(path) as Texture2D
	_num_cache[digit] = tex
	return tex


## 把等级数字重建成一排图标（HTML 里 #level 的做法）。
func _set_level_digits(level: int) -> void:
	if _digits_row == null:
		return
	# 等级没变就别重建（这个函数每 0.1 秒会被调用一次）
	if _digits_row.has_meta("level") and int(_digits_row.get_meta("level")) == level:
		return
	_digits_row.set_meta("level", level)
	# 先 remove_child 再 queue_free：queue_free 要到帧末才生效，
	# 只调它的话这一帧里新数字会和旧数字并排叠出来（会看到 "31" 这种）。
	for child in _digits_row.get_children():
		_digits_row.remove_child(child)
		child.queue_free()
	for ch in str(level):
		var tex := _load_num_icon(ch)
		if tex == null:
			# 素材缺失就退化成文字，不让数字整体消失
			var lbl := Label.new()
			lbl.text = ch
			lbl.add_theme_font_size_override("font_size", 16)
			lbl.add_theme_color_override("font_color", Color(0.984, 0.953, 0.608))
			_digits_row.add_child(lbl)
			continue
		var img := TextureRect.new()
		img.texture = tex
		img.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		img.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		img.custom_minimum_size = Vector2(18.0, 27.0)
		img.size = Vector2(18.0, 27.0)
		img.size_flags_vertical = Control.SIZE_SHRINK_CENTER   # 保持 27 高（HTML .level img），行内上下居中
		img.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_digits_row.add_child(img)


## v1.8：卡片内等级数字刷新（与左上精简条同源，镜像 _set_level_digits）。
func _set_card_level(level: int) -> void:
	if _card_digits == null:
		return
	if _card_digits.has_meta("level") and int(_card_digits.get_meta("level")) == level:
		return
	_card_digits.set_meta("level", level)
	for child in _card_digits.get_children():
		_card_digits.remove_child(child)
		child.queue_free()
	for ch in str(level):
		var tex := _load_num_icon(ch)
		if tex == null:
			var lbl := Label.new()
			lbl.text = ch
			lbl.add_theme_font_size_override("font_size", 16)
			lbl.add_theme_color_override("font_color", Color(0.984, 0.953, 0.608))
			_card_digits.add_child(lbl)
			continue
		var img := TextureRect.new()
		img.texture = tex
		img.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		img.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		img.custom_minimum_size = Vector2(18.0, 27.0)
		img.size = Vector2(18.0, 27.0)
		img.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		img.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_card_digits.add_child(img)


## 刷新左上角状态栏（v1.5：四条进度条 + 等级数字，不再是文字卡片）。
## world_base 每 0.1 秒喂一次，所以内部要尽量轻：数字没变就不重建。
##
## 参数：体力 / 技能蓝 / 血量（各带上限）、灵力（等级内的升级进度）、等级。
## 注意：服务端 state 目前只权威下发 hp / spirit / level，
## 体力与技能蓝暂时按 hp 的比例给个占位值，等协议补字段再接。
## v1.6：顺带把原始数值（生命 x/上限、灵力、等级、击杀/死亡）刷进 F3 调试面板。
func set_life(
	hp: float, hp_max: float, spirit: float, level: int,
	kills: int, deaths: int, dying_remaining: float, spectator_remaining: float,
	stamina: float = -1.0, stamina_max: float = -1.0,
	mana: float = -1.0, mana_max: float = -1.0,
) -> void:
	if _life_panel == null:
		return
	_last_life = {
		"hp": hp, "hp_max": hp_max, "spirit": spirit, "level": level,
		"kills": kills, "deaths": deaths,
		"dying_remaining": dying_remaining, "spectator_remaining": spectator_remaining,
		"stamina": stamina, "stamina_max": stamina_max,
		"mana": mana, "mana_max": mana_max,
	}
	# 屏幕左上条：面板关时显示（此时卡片不存在、卡内 #status 也不显示）。
	# 面板开时由卡内完整 #status 接管，避免重复。
	_life_panel.visible = not _ui_open

	# F3 调试面板的原始数值（生命 123/150、灵力、等级、击杀/死亡）
	if _life_label != null:
		_life_label.text = "生命 %.0f / %.0f" % [hp, maxf(hp_max, 1.0)]
	if _spirit_label != null:
		_spirit_label.text = "灵力 %.0f（本级 %.0f/%d）" % [
			maxf(spirit, 0.0), fmod(maxf(spirit, 0.0), float(maxi(level + 1, 1))), maxi(level + 1, 1)]
	if _level_label != null:
		_level_label.text = "等级 %d" % level
	if _kd_label != null:
		_kd_label.text = "击杀 %d · 死亡 %d" % [kills, deaths]

	var hp_cap := maxf(hp_max, 1.0)
	_set_bar_ratio(_bar_hp, hp / hp_cap)

	# 体力 / 技能蓝：没数据就先给个稳定的占位（不跟着血条乱跳）
	if stamina_max > 0.0:
		_set_bar_ratio(_bar_stamina, stamina / stamina_max)
	else:
		_set_bar_ratio(_bar_stamina, 0.64)
	if mana_max > 0.0:
		_set_bar_ratio(_bar_mana, mana / mana_max)
	else:
		_set_bar_ratio(_bar_mana, 0.41)

	# 灵力条表示「本级升到下一级的进度」。
	# 等级规则：level N -> N+1 需 N+1 点；这里拿不到余量，就用 level 自身做个近似显示，
	# 等协议补 `spirit_rest` / `spirit_need` 再换成真值。
	var need := float(maxi(level + 1, 1))
	_set_bar_ratio(_bar_spirit, clampf(fmod(maxf(spirit, 0.0), need) / need, 0.0, 1.0))

	# v1.13：把同一份数值下发给 HTML HUD（百分比口径与 Godot 控件版一致）。
	# 体力 / 技能蓝无权威数据时沿用上面的占位（0.64 / 0.41），保证两版显示一致。
	var html_state := {
		"stamina": (stamina / stamina_max * 100.0) if stamina_max > 0.0 else 64.0,
		"mana": (mana / mana_max * 100.0) if mana_max > 0.0 else 41.0,
		"hp": hp / hp_cap * 100.0,
		"spirit": clampf(fmod(maxf(spirit, 0.0), need) / need, 0.0, 1.0) * 100.0,
		"level": level,
	}
	_push_html_state(html_state)

	_set_level_digits(level)
	# v1.8：卡片内状态条与左上精简条同源刷新
	if _card_hp != {}:
		_set_bar_ratio(_card_hp, hp / hp_cap)
	if stamina_max > 0.0 and _card_stamina != {}:
		_set_bar_ratio(_card_stamina, stamina / stamina_max)
	if mana_max > 0.0 and _card_mana != {}:
		_set_bar_ratio(_card_mana, mana / mana_max)
	if _card_spirit != {}:
		_set_bar_ratio(_card_spirit, clampf(fmod(maxf(spirit, 0.0), need) / need, 0.0, 1.0))
	if _card_digits != null:
		_set_card_level(level)

	if dying_remaining > 0.0:
		_death_label.visible = true
		_death_label.add_theme_color_override("font_color", COLOR_BAD)
		_death_label.text = "濒死 · %.1f 秒内需要复活治疗" % dying_remaining
	elif spectator_remaining > 0.0:
		_death_label.visible = true
		_death_label.add_theme_color_override("font_color", COLOR_NORMAL)
		_death_label.text = "旁观中 · 剩余 %s\n灵力与背包将在死亡 30 分钟后清空" % _format_seconds(spectator_remaining)
	else:
		_death_label.visible = false


## 把一段状态合并进 HTML HUD 的缓存面板并下发（幂等：值没变不重复 eval）。
func _push_html_state(patch: Dictionary) -> void:
	if _html_hud == null:
		return
	_html_state.merge(patch, true)
	_html_hud.call("push_state", _html_state)


## E 面板开关。
## HTML 模式（USE_HTML_HUD）：弹出居中的毛玻璃卡片（CSS backdrop-filter 真模糊，
## Godot 的 StyleBoxFlat 做不到）。Godot 控件版面板由 world_base 控制显隐，
## 这里只负责把「开/关」同步给 HTML，并让左上状态条让位。
func set_panel_open(open_now: bool) -> void:
	_ui_open = open_now
	if not open_now:
		_hud_page = ""
	if _life_panel != null:
		_life_panel.visible = not open_now
	if _html_hud != null:
		_html_hud.call("push_card", open_now, _hud_page)


## v1.8：把卡片内完整状态条挂到面板内容根上（world_base 装配好面板后调用一次）。
## 左上角精简条（昵称 + 四条 + LV）与卡片内完整条（昵称 + 四条 + LV）共用
## set_life / set_user_name 的数据源，避免两处数值不同步。
func attach_card_status(host: Control) -> void:
	if host == null or _life_panel == null:
		return
	# 复用左上角状态条的构建骨架：昵称 + 四条 + LV，挂到卡片根上
	var status := HBoxContainer.new()
	status.name = "CardStatus"
	status.position = Vector2(22.0, 20.0)
	status.add_theme_constant_override("separation", 12)
	status.mouse_filter = Control.MOUSE_FILTER_IGNORE
	host.add_child(status)

	var bars := VBoxContainer.new()
	bars.add_theme_constant_override("separation", 6)
	bars.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var bars_pad := MarginContainer.new()
	bars_pad.add_theme_constant_override("margin_top", 6)
	bars_pad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bars_pad.add_child(bars)
	status.add_child(bars_pad)

	# 卡内昵称：4 条进度条正上方（与左上精简条同一份文本，set_user_name 一起刷）
	_card_nickname_label = Label.new()
	_card_nickname_label.name = "CardNickname"
	_card_nickname_label.text = _nickname
	_card_nickname_label.add_theme_font_size_override("font_size", 16)
	_card_nickname_label.add_theme_color_override("font_color", Color(0.933, 0.965, 0.886, 0.95))
	_card_nickname_label.add_theme_constant_override("outline_size", 3)
	_card_nickname_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.55))
	_card_nickname_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_card_nickname_label.visible = _nickname != ""
	bars.add_child(_card_nickname_label)

	_card_stamina = _make_bar("Stamina", 210.0, Color(0.498, 0.682, 0.424),
		Color(0.784, 0.902, 0.690))
	bars.add_child(_card_stamina["root"])
	_card_mana = _make_bar("Mana", 192.0, Color(0.310, 0.573, 0.784),
		Color(0.624, 0.816, 0.933))
	bars.add_child(_card_mana["root"])
	_card_hp = _make_bar("Hp", 174.0, Color(0.851, 0.329, 0.235),
		Color(1.0, 0.604, 0.478))
	bars.add_child(_card_hp["root"])
	_card_spirit = _make_bar("Spirit", 156.0, Color(0.875, 0.663, 0.235),
		Color(0.984, 0.953, 0.608))
	bars.add_child(_card_spirit["root"])

	var level_row := HBoxContainer.new()
	level_row.add_theme_constant_override("separation", 2)
	level_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	level_row.custom_minimum_size = Vector2(0, 30)
	var lv_tag := Label.new()
	lv_tag.text = "LV"
	lv_tag.add_theme_font_size_override("font_size", 13)
	lv_tag.add_theme_color_override("font_color", Color(0.933, 0.965, 0.886, 0.8))
	lv_tag.add_theme_constant_override("outline_size", 3)
	lv_tag.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.55))
	level_row.add_child(lv_tag)
	_card_digits = HBoxContainer.new()
	_card_digits.add_theme_constant_override("separation", 1)
	_card_digits.mouse_filter = Control.MOUSE_FILTER_IGNORE
	level_row.add_child(_card_digits)
	bars.add_child(level_row)

	# v1.8：重放最近一次 set_life——挂载时卡片条立即与左上精简条同源，
	# 不必等下一个 0.1s 数据 tick（离线默认值也在这里被还原）。
	if not _last_life.is_empty():
		set_life(
			float(_last_life.get("hp", 0.0)), float(_last_life.get("hp_max", 100.0)),
			float(_last_life.get("spirit", 0.0)), int(_last_life.get("level", 1)),
			int(_last_life.get("kills", 0)), int(_last_life.get("deaths", 0)),
			float(_last_life.get("dying_remaining", 0.0)), float(_last_life.get("spectator_remaining", 0.0)),
			float(_last_life.get("stamina", -1.0)), float(_last_life.get("stamina_max", -1.0)),
			float(_last_life.get("mana", -1.0)), float(_last_life.get("mana_max", -1.0)),
		)


## 状态栏显隐（历史接口：v1.6 时 E 面板要隐藏左上角；v1.8 由 set_panel_open 统一控制，
## 面板关时左上精简条可见、面板开时隐藏。保留此方法只为外部兼容）。
func set_status_visible(value: bool) -> void:
	if _life_panel != null:
		_life_panel.visible = (not _ui_open) and value


## 首帧显示 HTML 原型的默认角色信息（离线也能看到；等服务器数据来了再覆盖）。
func _set_life_defaults() -> void:
	# HTML DEFAULTS：hp 82/100、stamina 64/100、mana 41/100、spiritTotal 0 → level 0
	set_life(82.0, 100.0, 0.0, 0, 0, 0, 0.0, 0.0, 64.0, 100.0, 41.0, 100.0)


## 退出时释放 WebView 的原生窗口（godot_wry 是 OS 级子窗口，不主动销毁会残留在桌面上）。
func _exit_tree() -> void:
	if _html_hud != null:
		_html_hud.call("detach")
		_html_hud = null


## 把一串字符（可含逗号）渲染成一排数字图标，高度统一。
func _set_digit_icons(row: HBoxContainer, text: String, height: float) -> void:
	for child in row.get_children():
		row.remove_child(child)
		child.queue_free()
	for ch in text:
		if ch == ",":
			var sep := ColorRect.new()
			sep.color = Color(0.984, 0.953, 0.608, 0.9)
			sep.custom_minimum_size = Vector2(4, 4)
			sep.size = Vector2(4, 4)
			sep.size_flags_vertical = Control.SIZE_SHRINK_CENTER   # 保持 4×4 圆点（否则会被行高拉成竖条）
			sep.mouse_filter = Control.MOUSE_FILTER_IGNORE
			row.add_child(sep)
			continue
		var tex := _load_num_icon(ch)
		if tex == null:
			var lbl := Label.new()
			lbl.text = ch
			lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			lbl.add_theme_font_size_override("font_size", 16)
			lbl.add_theme_color_override("font_color", Color(0.984, 0.953, 0.608))
			row.add_child(lbl)
			continue
		var img := TextureRect.new()
		img.texture = tex
		img.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		img.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		img.custom_minimum_size = Vector2(height * 0.67, height)
		img.size = Vector2(height * 0.67, height)
		img.size_flags_vertical = Control.SIZE_SHRINK_CENTER   # 保持 height 高（HTML 27px），行内上下居中
		img.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_child(img)


func _format_seconds(total: float) -> String:
	var seconds := int(ceil(maxf(total, 0.0)))
	return "%02d:%02d" % [seconds / 60, seconds % 60]


## 自身红名徽标（§12，state 响应的 `red`）。world_base 每 0.1 秒喂一次，幂等。
## 红名只是服务端给的标记：客户端负责把它显示出来，规则本身（击杀触发 / 死亡解除）全在服务端。
func set_red(value: bool) -> void:
	if _red_label == null:
		return
	_red_label.visible = value
	_red_label.text = "红名 · 可被无限制攻击"
	if value and _life_panel != null:
		# 红名不改显隐：面板开/关由 set_panel_open 统一控制（任何时候只显一处 #status）
		_life_panel.visible = not _ui_open
	_push_html_state({"red": value})


## v1.12：设置当前用户昵称（显示在 4 条进度条正上方）。world_base 每 0.1 秒喂一次，幂等：
## 值没变就什么都不做（避免每帧重建 Label）。面板开时卡内状态条接管显示，文本同一份。
func set_user_name(name: String) -> void:
	var clean := name.strip_edges()
	if clean == _nickname:
		return
	_nickname = clean
	if _nickname_label != null:
		_nickname_label.text = clean
		_nickname_label.visible = clean != ""
	if _card_nickname_label != null:
		_card_nickname_label.text = clean
		_card_nickname_label.visible = clean != ""
	_push_html_state({"nickname": clean})


## 弹一条战斗短提示（命中 / 未命中 / 复活）。good=false 用告警色，其余用正常色。
## 同一条提示会被后来的覆盖（不排队），连点攻击时不会堆一屏字。
func show_toast(text: String, good: bool = true, duration: float = TOAST_HOLD) -> void:
	if _toast_label == null:
		return
	var body := text.strip_edges()
	if body == "":
		return
	_toast_label.text = body
	_toast_label.add_theme_color_override("font_color", COLOR_NORMAL if good else COLOR_WARN)
	_toast_label.modulate = Color(1.0, 1.0, 1.0, 1.0)
	_toast_label.visible = true
	if _toast_tween != null and _toast_tween.is_valid():
		_toast_tween.kill()
	_toast_tween = create_tween()
	_toast_tween.tween_interval(maxf(duration, 0.2))
	_toast_tween.tween_property(_toast_label, "modulate:a", 0.0, TOAST_FADE)
	_toast_tween.tween_callback(_hide_toast)


func _hide_toast() -> void:
	if _toast_label != null:
		_toast_label.visible = false


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("toggle_debug"):
		_info_panel.visible = not _info_panel.visible
		get_viewport().set_input_as_handled()
		return
	if event.is_action_pressed("toggle_help"):
		_hint_shown = not _hint_shown
		_apply_hint()
		get_viewport().set_input_as_handled()


## 设置按键说明的正文（按 H 才看得到；正文为空则无论如何都隐藏）。
func set_hint(text: String) -> void:
	_hint_text = text
	_apply_hint()


## 调试面板当前是否可见。外部可据此决定要不要每帧算坐标。
func is_debug_visible() -> bool:
	return _info_panel.visible


func _apply_hint() -> void:
	if _hint == null:
		return
	_hint.text = _hint_text
	_hint.visible = _hint_shown and _hint_text != ""


## 调试面板：帧率（Engine 给的是上一秒的平均值）。
## 低于 30 标黄、低于 20 标红，一眼就能看出掉帧。
func set_fps(value: int) -> void:
	_fps_label.text = "帧率 %d FPS" % value
	if value < 20:
		_fps_label.add_theme_color_override("font_color", COLOR_BAD)
	elif value < 30:
		_fps_label.add_theme_color_override("font_color", COLOR_WARN)
	else:
		_fps_label.add_theme_color_override("font_color", COLOR_NORMAL)


## 调试面板：网络往返耗时（毫秒）。
## 传 -1（未连接 / 还没测到）时显示一个破折号，不要把 -1ms 这种数字给玩家看。
func set_latency(milliseconds: float) -> void:
	if milliseconds < 0.0:
		_latency_label.text = "延迟 —（未连接）"
		_latency_label.add_theme_color_override("font_color", COLOR_NORMAL)
		return
	_latency_label.text = "延迟 %.0f ms" % milliseconds
	if milliseconds > 200.0:
		_latency_label.add_theme_color_override("font_color", COLOR_BAD)
	elif milliseconds > 80.0:
		_latency_label.add_theme_color_override("font_color", COLOR_WARN)
	else:
		_latency_label.add_theme_color_override("font_color", COLOR_NORMAL)


## 调试面板：水平速度（m/s）。
func set_speed(value: float) -> void:
	_speed_label.text = "速度 %.1f m/s" % value


## 调试面板：世界坐标。
func set_coords(position: Vector3) -> void:
	_coords_label.text = "坐标 X %.1f   Y %.1f   Z %.1f" % [position.x, position.y, position.z]


## 调试面板：面对方向（方位 + 方位角，0° = 正北 = -Z）。
func set_facing(yaw_degrees: float) -> void:
	var bearing := fposmod(-yaw_degrees, 360.0)
	var index := int(floor((bearing + 22.5) / 45.0)) % COMPASS_NAMES.size()
	_facing_label.text = "朝向 %s（%.0f°）" % [COMPASS_NAMES[index], bearing]


## 穿界白光：progress 从 0 涨到 1.6。
## 白色先从画面中心（= 远处的光柱 / 地平线）出现，再向四周扩散，直到盖满整屏。
func set_wipe_progress(value: float) -> void:
	if _wipe_material != null:
		_wipe_material.set_shader_parameter("progress", value)


## 盖满之后的整体淡出：1 = 全白，0 = 完全透明（此时玩家已经在门内世界了）。
func set_wipe_fade(value: float) -> void:
	if _wipe_material != null:
		_wipe_material.set_shader_parameter("fade", value)


## 复位时的白光闪一下：先把白色推到全不透明，再 tween 回透明。
func flash_white(duration: float = 0.8) -> void:
	if _flash_tween != null and _flash_tween.is_valid():
		_flash_tween.kill()
	_flash.color = Color(1.0, 1.0, 1.0, 1.0)
	_flash_tween = create_tween()
	_flash_tween.tween_property(_flash, "color:a", 0.0, duration)

