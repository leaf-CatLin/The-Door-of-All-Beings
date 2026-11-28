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

## 常驻状态栏：严格复刻 HTML #status（v1.8：面板关时左上角显示「去头像」精简进度条；
## 面板开时整个左上角隐藏，改由卡片内的完整 #status 接管）。
var _life_root: Control
var _life_panel: Control          ## 整个 #status 横排容器（v1.8：不含头像，即「去头像」精简条）
var _ui_open := false             ## E 面板是否打开（打开时左上角状态条让位给卡片内状态条）
var _bar_stamina: Dictionary      ## {root, fill} —— 体力
var _bar_mana: Dictionary         ## 技能蓝
var _bar_hp: Dictionary           ## 血量
var _bar_spirit: Dictionary       ## 灵力（升级进度）
var _digits_row: HBoxContainer    ## 等级数字（用素材库的 nums/*.svg）
## 右上角在线人数（HTML #online）：图标 + 数字行。
var _online_row: PanelContainer    ## 整个 #online 玻璃条（PanelContainer 自动按内容撑开）
var _online_digits: HBoxContainer ## 在线人数的数字图标行
## 红名徽标（§12）：只有 state.red 为真时才露面。
var _red_label: Label
## 濒死 / 旁观的中央提示（大字）。
var _death_label: Label
## 战斗提示（命中 / 未命中）的一条短提示。
var _toast_label: Label
var _toast_tween: Tween

## 数字图标的缓存：key = "0".."9" -> Texture2D
const NUM_DIR := "res://assets/icons/nums/"
const HUD_ICON_DIR := "res://assets/icons/buttons/hud/"
static var _num_cache: Dictionary = {}
static var _hud_icon_cache: Dictionary = {}

## 卡片内完整状态条（头像 + 四条 + LV）：由 world_base 装配面板后调用
## attach_card_status() 注入。数据与左上精简条同源（set_life 一起刷）。
var _card_stamina: Dictionary = {}
var _card_mana: Dictionary = {}
var _card_hp: Dictionary = {}
var _card_spirit: Dictionary = {}
var _card_digits: HBoxContainer
var _last_life: Dictionary = {}    ## 最近一次 set_life 参数缓存，attach_card_status 时重放，保证两处条瞬间同源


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
	# v1.7：首帧就用 HTML 原型的 DEFAULTS 显示角色信息（离线 / 未连服务器也能看到），
	# 等服务端 state 来了再由 world_base 覆盖成真实数值。
	_set_life_defaults()


## 运行时构建常驻状态栏与中央死亡提示（不改 .tscn，避免和现有布局打架）。
##
## v1.7：**严格复刻 HTML #status**（reference/ui/hud_demo.html）：
##   * 左上 (22, 20)，头像 74×74 淡黄圆 + ren 图标 62% 居中；
##   * 四条进度条：210 / 192 / 174 / 156 宽、11 高、圆角 6、gap 6；
##   * LV 标签 13px + 等级数字图标 27 高；
##   * **常驻显示**：E 面板打开时不隐藏（HTML 里 #status 与页面 overlay 互不影响）。
## 顺带把右上角「在线人数」#online 也按 HTML 建出来（30px 图标 + 19px 数字）。
func _build_life_ui() -> void:
	_life_root = Control.new()
	_life_root.name = "LifeRoot"
	_life_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_life_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_life_root)

	# #status：左上 (22, 20)，横排 = 条列（v1.8：**不含头像** → 面板关闭时左上角
	# 显示的就是「HTML #status 去掉头像」的样子，条列直接从 x=22 开始；
	# 头像只出现在 E 面板卡片内的完整状态条里，见 attach_card_status()）
	var status := HBoxContainer.new()
	status.name = "Status"
	status.position = Vector2(22.0, 20.0)
	status.add_theme_constant_override("separation", 12)
	status.mouse_filter = Control.MOUSE_FILTER_IGNORE
	status.visible = false          # 等第一次 set_life 再露面
	_life_panel = status
	_life_root.add_child(status)

	# #bars：左侧一列（体力 / 技能蓝 / 血量 / 灵力），HTML 原宽 210/192/174/156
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

	# #online：右上 (right 24, top 24)，玻璃条 = 30px 图标 + 19px 数字（HTML 原样）
	# PanelContainer：自动按「content margin + 子节点」撑开，等价 HTML 内边距撑开模型
	var online := PanelContainer.new()
	online.name = "Online"
	online.position = Vector2(1280 - 24 - 160, 24)
	online.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var online_style := StyleBoxFlat.new()
	online_style.bg_color = Color(1, 1, 1, 0.10)
	online_style.border_color = Color(1, 1, 1, 0.28)
	online_style.set_border_width_all(1)
	online_style.set_corner_radius_all(22)
	online_style.content_margin_left = 7
	online_style.content_margin_right = 15
	online_style.content_margin_top = 7
	online_style.content_margin_bottom = 7
	online.add_theme_stylebox_override("panel", online_style)
	_online_row = online
	_life_root.add_child(online)

	var online_box := HBoxContainer.new()
	online_box.add_theme_constant_override("separation", 7)
	online_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	online.add_child(online_box)

	var online_icon := _load_hud_icon("counter/online_counter")
	if online_icon != null:
		var icon_img := TextureRect.new()
		icon_img.texture = online_icon
		icon_img.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon_img.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		icon_img.custom_minimum_size = Vector2(30, 30)
		icon_img.size = Vector2(30, 30)
		icon_img.mouse_filter = Control.MOUSE_FILTER_IGNORE
		online_box.add_child(icon_img)

	_online_digits = HBoxContainer.new()
	_online_digits.name = "Digits"
	_online_digits.add_theme_constant_override("separation", 1)
	_online_digits.mouse_filter = Control.MOUSE_FILTER_IGNORE
	online_box.add_child(_online_digits)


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


## 加载 HUD 图标（buttons/hud 下），带缓存。
func _load_hud_icon(rel_path: String) -> Texture2D:
	if _hud_icon_cache.has(rel_path):
		return _hud_icon_cache[rel_path]
	var path := HUD_ICON_DIR + rel_path + ".svg"
	var tex: Texture2D = null
	if ResourceLoader.exists(path):
		tex = load(path) as Texture2D
	_hud_icon_cache[rel_path] = tex
	return tex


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
	# v1.8：左上角精简进度条——面板关时显示；面板开时隐藏（由卡片内状态条接管）。
	# 这里只保证「面板关时可见」，开/关切换由 set_panel_open 统一控制。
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


## v1.8：E 面板开合时切换左上角状态条的"精简 / 全隐藏"。
## 面板关 → 左上角显示去头像进度条；面板开 → 左上角隐藏，卡片内完整状态条接管。
func set_panel_open(open_now: bool) -> void:
	_ui_open = open_now
	if _life_panel != null:
		_life_panel.visible = not open_now


## v1.8：把卡片内完整状态条挂到面板内容根上（world_base 装配好面板后调用一次）。
## 左上角精简条（四条 + LV）与卡片内完整条（头像 + 四条 + LV）共用 set_life 的数据源，
## 避免两处数值不同步。
func attach_card_status(host: Control) -> void:
	if host == null or _life_panel == null:
		return
	# 复用左上角状态条的构建骨架：头像显示 + 四条 + LV，挂到卡片根上
	var status := HBoxContainer.new()
	status.name = "CardStatus"
	status.position = Vector2(22.0, 20.0)
	status.add_theme_constant_override("separation", 12)
	status.mouse_filter = Control.MOUSE_FILTER_IGNORE
	host.add_child(status)

	# 头像：完整版里显示
	var avatar := Panel.new()
	avatar.name = "Avatar"
	avatar.custom_minimum_size = Vector2(74, 74)
	avatar.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	avatar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var av_style := StyleBoxFlat.new()
	av_style.bg_color = Color(0.984, 0.953, 0.608, 1.0)
	av_style.border_color = Color(1, 1, 1, 0.72)
	av_style.set_border_width_all(2)
	av_style.set_corner_radius_all(9999)
	av_style.shadow_color = Color(0.651, 0.769, 0.580, 0.28)
	av_style.shadow_size = 3
	avatar.add_theme_stylebox_override("panel", av_style)
	status.add_child(avatar)
	var ren_tex := _load_hud_icon("counter/ren")
	if ren_tex != null:
		var ren_img := TextureRect.new()
		ren_img.texture = ren_tex
		ren_img.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		ren_img.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		ren_img.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		ren_img.offset_left = 14.0
		ren_img.offset_right = -14.0
		ren_img.offset_top = 14.0
		ren_img.offset_bottom = -14.0
		ren_img.modulate = Color(1, 1, 1, 0.82)
		ren_img.mouse_filter = Control.MOUSE_FILTER_IGNORE
		avatar.add_child(ren_img)

	var bars := VBoxContainer.new()
	bars.add_theme_constant_override("separation", 6)
	bars.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var bars_pad := MarginContainer.new()
	bars_pad.add_theme_constant_override("margin_top", 6)
	bars_pad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bars_pad.add_child(bars)
	status.add_child(bars_pad)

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
	set_online(103521)
	_show_online(true)


## 设置右上角在线人数（HTML #online 的数字，带千分位逗号）。
func set_online(value: int) -> void:
	if _online_digits == null:
		return
	var text := str(value)
	# 千分位：从右往左每 3 位插一个分隔点
	var formatted := ""
	var count := 0
	for i in range(text.length() - 1, -1, -1):
		formatted = text[i] + formatted
		count += 1
		if count % 3 == 0 and i > 0:
			formatted = "," + formatted
	_set_digit_icons(_online_digits, formatted, 19.0)


## 右上角在线条显隐（数据到达后再露面）。
func _show_online(show: bool) -> void:
	if _online_row != null:
		_online_row.visible = show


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
		# v1.8：尊重面板开合——面板开时左上精简条隐藏（卡片内完整条接管）
		_life_panel.visible = not _ui_open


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

