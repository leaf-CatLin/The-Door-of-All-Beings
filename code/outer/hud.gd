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

## 常驻状态栏（v1.6：**去掉头像、整体缩小**，E 面板打开时整条隐藏，由面板内卡片重绘）。
var _life_root: Control
var _life_panel: Control          ## 整个 #status 横排容器（头像清掉后的条列）
var _bar_stamina: Dictionary      ## {root, fill} —— 体力
var _bar_mana: Dictionary         ## 技能蓝
var _bar_hp: Dictionary           ## 血量
var _bar_spirit: Dictionary       ## 灵力（升级进度）
var _digits_row: HBoxContainer    ## 等级数字（用素材库的 nums/*.svg）
## 状态栏显隐强制开关：-1 = 跟随数据（第一次 set_life 即显示）；
## 0 = 强制隐藏（E 面板打开时）；1 = 强制显示。set_life 每 0.1s 会把 visible 拉回 true，
## 所以必须用这个标志压住它，而不是直接改 visible。
var _status_forced := -1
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


## 运行时构建常驻状态栏与中央死亡提示（不改 .tscn，避免和现有布局打架）。
##
## v1.5：左上角按 reference/ui/hud_demo.html 的样式重做——
## **不再是文字卡片**，而是「圆形头像 + 四条颜色进度条 + 等级数字」：
##   自上而下：体力 / 技能蓝 / 血量 / 灵力（升级进度）
## 进度条宽度、配色、圆角、内外阴影都对齐 HTML 的 .bar / #avatar / #level。
## v1.6：**去掉头像**（E 面板里的状态卡会重绘它），整体缩小一档：
##   条宽 210/192/174/156 → 150/138/125/112，等级数字 27px → 20px 高。
func _build_life_ui() -> void:
	_life_root = Control.new()
	_life_root.name = "LifeRoot"
	_life_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_life_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_life_root)

	# #status：左上 (22, 20)，一行条列（v1.6 去掉了头像）
	var status := HBoxContainer.new()
	status.name = "Status"
	status.position = Vector2(22.0, 20.0)
	status.add_theme_constant_override("separation", 8)
	status.mouse_filter = Control.MOUSE_FILTER_IGNORE
	status.visible = false          # 等第一次 set_life 再露面
	_life_panel = status
	_life_root.add_child(status)

	# #bars：左侧一列（体力 / 技能蓝 / 血量 / 灵力），宽度比 v1.5 缩一档
	var bars := VBoxContainer.new()
	bars.name = "Bars"
	bars.add_theme_constant_override("separation", 4)
	bars.mouse_filter = Control.MOUSE_FILTER_IGNORE
	# #bars 有 padding-top: 6px（缩小后取 4）
	var bars_pad := MarginContainer.new()
	bars_pad.add_theme_constant_override("margin_top", 4)
	bars_pad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bars_pad.add_child(bars)
	status.add_child(bars_pad)

	_bar_stamina = _make_bar("Stamina", 150.0, Color(0.498, 0.682, 0.424),
		Color(0.784, 0.902, 0.690))
	bars.add_child(_bar_stamina["root"])
	_bar_mana = _make_bar("Mana", 138.0, Color(0.310, 0.573, 0.784),
		Color(0.624, 0.816, 0.933))
	bars.add_child(_bar_mana["root"])
	_bar_hp = _make_bar("Hp", 125.0, Color(0.851, 0.329, 0.235),
		Color(1.0, 0.604, 0.478))
	bars.add_child(_bar_hp["root"])
	_bar_spirit = _make_bar("Spirit", 112.0, Color(0.875, 0.663, 0.235),
		Color(0.984, 0.953, 0.608))
	bars.add_child(_bar_spirit["root"])

	# #level：LV + 数字图（数字用素材库的 nums/*.svg，缩小到 20px 高）
	var level_row := HBoxContainer.new()
	level_row.name = "Level"
	level_row.add_theme_constant_override("separation", 2)
	level_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	level_row.custom_minimum_size = Vector2(0, 22)

	var lv_tag := Label.new()
	lv_tag.text = "LV"
	lv_tag.add_theme_font_size_override("font_size", 11)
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
		img.custom_minimum_size = Vector2(13.0, 20.0)
		img.size = Vector2(13.0, 20.0)
		img.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_digits_row.add_child(img)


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
	# E 面板打开时（_status_forced == 0）左上角整条隐藏，由面板内卡片重绘；
	# 其余情况照常显示（第一次 set_life 露面）。
	_life_panel.visible = (_status_forced != 0)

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


## 状态栏显隐（E 面板打开时 world_base 会调它）。
## visible=true 解除强制隐藏（后续 set_life 照常显示）；
## visible=false 强制隐藏左上角状态栏，直到再次调 true 或 world_base 重新喂数据。
func set_status_visible(value: bool) -> void:
	_status_forced = -1 if value else 0
	if _life_panel != null:
		_life_panel.visible = (_status_forced != 0)


func _format_seconds(total: float) -> String:
	var seconds := int(ceil(maxf(total, 0.0)))
	return "%02d:%02d" % [seconds / 60, seconds % 60]


## 自身红名徽标（§12，state 响应的 `red`）。world_base 每 0.1 秒喂一次，幂等。
## 红名只是服务端给的标记：客户端负责把它显示出来，规则本身（击杀触发 / 死亡解除）全在服务端。
func set_red(value: bool) -> void:
	if _red_label == null:
		return
	_red_label.visible = value and (_status_forced != 0)
	_red_label.text = "红名 · 可被无限制攻击"
	if value and _life_panel != null and _status_forced != 0:
		# 红名可能先于生命数据到达（刚登录那几帧）：别让徽标藏在隐藏的面板里
		_life_panel.visible = true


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

