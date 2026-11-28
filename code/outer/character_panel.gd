extends CanvasLayer
## 角色面板（按 E 展开 / 收起）—— HTML 原型的 Godot 移植。
##
## 设计来源：reference/ui/hud_demo.html（那版是浏览器里的交互原型）。
## 这里按同样的视觉语言实现：
##   * **v1.6 卡片底板**：内容不再直接渲染在 3D 场景上——后面垫一块圆角玻璃卡片
##     （用户要求「做成卡片样式」，有意偏离原型的无底板设计）；
##   * **纯图标 + 几何化**：按钮不写字，位置固定；
##   * **半透明**：所有控件只占很低的底色，透过卡片仍能看见背后的场景。
##
## 布局（与原型一致）：
##   右上竖排  帮助 / 退出 / 道具 / 任务 / 设置 / 聊天
##   左下横排  好友 / 地图 / 技能点
##   底部      消息发送框（常驻）
##   页面      技能(五角星+雷达) / 地图(八边形) / 列表×4 / 帮助 / 设置
##
## 键盘：
##   E 展开 / 收起；Esc 关闭当前页；F3 调试面板（在独立顶层 CanvasLayer，永远盖在面板之上）。
##   面板展开时**吃掉**鼠标与移动输入，避免视角乱转、人物乱走。
##
## 数据来源：
##   * 技能页的能力等级 ← state 响应（见 set_skills）；
##   * 灵力等级 → 能力上限，公式在 skill_cap_by_spirit()；
##   * 好友 / 道具 / 任务列表目前是占位数据（set_list_rows 可替换）。

## 与 HTML 原型一致的三色（取自 assets/图片/icons/buttons/hud/*.svg）。
const COLOR_LEAF := Color(0.651, 0.769, 0.580)   # #a6c494 灰绿
const COLOR_PALE := Color(0.984, 0.953, 0.608)   # #fbf39b 淡黄
const COLOR_AMBER := Color(1.0, 0.812, 0.435)    # #ffcf6f 琥珀
const COLOR_MANA := Color(0.498, 0.690, 0.847)   # #7fb0d8 技能蓝
const COLOR_HP := Color(0.851, 0.329, 0.235)     # #d9543c 红

## 面板底色（很低的不透明度：要能看见背后的场景）。
const GLASS := Color(1, 1, 1, 0.10)
const GLASS_STRONG := Color(1, 1, 1, 0.17)
const GLASS_DARK := Color(0.047, 0.086, 0.063, 0.54)
const LINE_SOFT := Color(1, 1, 1, 0.28)
const LINE := Color(1, 1, 1, 0.58)

## 五个物种能力（与原型 SKILLS 一致）。
const SKILL_KEYS := ["fire", "water", "wood", "metal", "earth"]
const SKILL_NAMES := ["火", "水", "木", "金", "土"]

## 图标路径（资源母本在根 assets/，游戏内是 res://assets/...）。
const ICON_DIR := "res://assets/icons/buttons/hud/"
## 数字图标（nums/0..9.svg，与 HUD 顶部状态栏同源）。
const NUM_DIR := "res://assets/icons/nums/"
static var _num_cache: Dictionary = {}

## 缩放：原型按 1280×720 设计，这里按当前视口等比缩放整个面板根节点。
const DESIGN_SIZE := Vector2(1280, 720)

signal panel_visibility_changed(visible_now: bool)

## 当前页面 key（"" = 全部关闭）。
var _current_page := ""
## 当前高亮的按钮（与页面无关，是「点哪个亮哪个」）。
var _current_slot := ""
## 上一次关闭时停留的页面：重新打开要回到这里。
## 本期启动还没打开过时保持 ""，入选时回落到 DEFAULT_PAGE。
var _last_page := ""
## 首次打开且没有历史时落到哪一页。
const DEFAULT_PAGE := "chat"

## 各能力的当前等级（1..N）。
var _skills := {"fire": 2.0, "water": 1.0, "wood": 3.0, "metal": 1.0, "earth": 2.0}
## 灵力等级（决定能力上限）。
var _spirit_level := 0

## 列表数据（占位；接服务端后用 set_list_rows 换掉）。
var _lists := {
	"friends": [
		{"title": "在线", "rows": [
			{"name": "小黑", "sub": "灵质空间 · 巨树之森", "online": true},
			{"name": "小白", "sub": "会馆据点", "online": true},
			{"name": "无限", "sub": "荒野", "online": true},
		]},
		{"title": "离线", "rows": [
			{"name": "风息", "sub": "3 小时前", "online": false},
			{"name": "老君", "sub": "昨天", "online": false},
		]},
	],
	"bag": [
		{"title": "关键物品", "rows": [
			{"name": "妖灵会馆令牌", "sub": "不可丢弃", "tag": "×1"},
		]},
		{"title": "消耗品", "rows": [
			{"name": "治疗药草", "sub": "回复 30 生命", "tag": "×5"},
		]},
	],
	"quest": [
		{"title": "进行中", "rows": [
			{"name": "门槛任务", "sub": "限时 · 20 分钟内无法脱战", "tag": "19:42"},
		]},
		{"title": "已完成", "rows": [
			{"name": "会馆试炼", "sub": "通过三门试炼", "tag": "✓"},
		]},
	],
}

## 聊天消息（占位）。
var _chat: Array = [
	{"who": "小黑", "text": "巨树之森这边刷了只荒野 BOSS", "mine": false},
	{"who": "小白", "text": "我们三个在会馆据点，要不要组个势力", "mine": false},
	{"who": "我", "text": "好，等我过去", "mine": true},
]

# ---------------------------------------------------------------- 节点
var _root: Control            ## 整块面板的根（随之缩放）
var _slot_bar: Control        ## 右侧 + 左下按钮区
var _page_root: Control       ## 页面容器
var _page_nodes := {}         ## key -> Control
var _slot_nodes := {}         ## key -> Button
var _open := false

## 技能页用到的图形节点（每次重建太浪费，建一次、之后只改形状）。
var _radar_now: Polygon2D
var _radar_cap: Polygon2D
var _star_buttons: Array = []

## v1.6 卡片样式：底板 + 卡片内状态区（E 打开时左上角状态栏隐藏，由这里重绘同份数据）。
var _card_bg: Panel              ## 卡片底板（圆角玻璃，裱住页面区；用户要求「卡片样式」）
var _status_header: Panel        ## 卡片顶部的状态区（小头像 + 四条迷你条 + 等级数字）
var _bar_stamina: Dictionary     ## 卡片内的体力条
var _bar_mana: Dictionary        ## 卡片内的技能蓝
var _bar_hp: Dictionary          ## 卡片内的血量
var _bar_spirit: Dictionary      ## 卡片内的灵力（升级进度）
var _digits_row: HBoxContainer   ## 卡片内的等级数字（nums/*.svg）
var _red_mark: Label             ## 卡片内的红名小标记（§12）


func _ready() -> void:
	# 与 HUD 同层（1），不要往上叠——否则会盖住左上角的角色状态条。
	layer = 1
	_build_ui()
	# 建完立刻藏好：不留任何一帧给按钮区 / 页面区露面的机会。
	_root.visible = false
	set_open(false)


# ================================================================ 对外接口

## 展开 / 收起面板。E 键由 world_base 转发过来。
func toggle_open() -> void:
	set_open(not _open)


func set_open(value: bool) -> void:
	# 幂等保护只针对「已经是这个状态且视觉也对了」；进场那一次必须真的把可见性压下去，
	# 否则第一帧会闪出按钮区（_open 初值是 false，会误判成“已经是关的”）。
	if _open == value and _root != null and _root.visible == value:
		return
	_open = value
	_root.visible = _open
	if _open:
		# 打开时回到上次停留的页面；没开过就落到默认页（聊天）
		var page := _last_page if _last_page != "" else DEFAULT_PAGE
		_highlight_only(page)
		_current_slot = page
		_open_page(page)
	else:
		# 关闭时记住当前页，但别把页面本身藏掉（下次还要回到它）
		if _current_page != "":
			_last_page = _current_page
		_current_page = ""
		_hide_all_pages()
		_highlight_only("")
	emit_signal("panel_visibility_changed", _open)


func is_open() -> bool:
	return _open


## 更新灵力等级（决定技能页的雷达上限）。
func set_spirit_level(level: int) -> void:
	if _spirit_level == level:
		return
	_spirit_level = level
	_refresh_skill_page()


## 更新五个能力等级：{"fire": 3, "water": 1, ...}
func set_skills(levels: Dictionary) -> void:
	for key in SKILL_KEYS:
		if levels.has(key):
			_skills[key] = float(levels[key])
	_refresh_skill_page()


## 替换某个列表页的数据（接服务端后调用）。
func set_list_rows(list_key: String, groups: Array) -> void:
	_lists[list_key] = groups
	_refresh_list_page(list_key)


## 追加一条聊天消息。
func push_chat(who: String, text: String, mine: bool = false) -> void:
	_chat.append({"who": who, "text": text, "mine": mine})
	_refresh_chat_page()


## 灵力等级 → 能力上限（与 HTML 原型的 skillCapBySpirit 一致，可调）。
func skill_cap_by_spirit(level: int) -> int:
	return clampi(int(ceil(float(level) / 2.0)) + 1, 2, 10)


# ================================================================ 构建 UI

func _build_ui() -> void:
	_root = Control.new()
	_root.name = "PanelRoot"
	_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_root)

	# v1.6：先垫一张圆角玻璃卡片（用户要求「卡片样式」），页面与按钮都叠在它上面
	_build_card_shell()
	_build_pages()
	_build_status_strip()     # v1.6 状态区：压在页面之上绘制（左上角 HUD 状态隐藏后由它接管）
	_build_slot_bar()

	# 视口变化时等比缩放（原型是固定 1280×720 的设计稿）
	get_viewport().size_changed.connect(_apply_scale)
	_apply_scale()


func _apply_scale() -> void:
	if _root == null:
		return
	var vp := get_viewport().get_visible_rect().size
	if vp.x <= 0 or vp.y <= 0:
		return
	var s: float = minf(vp.x / DESIGN_SIZE.x, vp.y / DESIGN_SIZE.y)
	_root.scale = Vector2(s, s)
	# 以左上角为基准缩放，保持居中：把整块挪到画面中心
	_root.position = (vp - DESIGN_SIZE * s) * 0.5


## v1.6 卡片外壳：一张圆角玻璃底板，把页面区裱在里面（用户要求「卡片样式」——
## 页面不再裸奔在 3D 场景上）。卡片覆盖右上按钮列 / 左下按钮行之间的空间，
## 按钮仍叠在卡片之上。状态区见 _build_status_strip()（压在页面之上）。
func _build_card_shell() -> void:
	_card_bg = Panel.new()
	_card_bg.name = "CardBg"
	# 大致裱住除四角按钮外的中央页面区：左缘 = 左下按钮列右侧、右缘 = 右上按钮列左侧
	_card_bg.position = Vector2(110, 40)
	_card_bg.size = Vector2(1060, 640)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.047, 0.086, 0.063, 0.62)
	style.border_color = Color(1, 1, 1, 0.58)
	style.set_border_width_all(1)
	style.set_corner_radius_all(22)
	style.shadow_color = Color(0, 0, 0, 0.45)
	style.shadow_size = 24
	style.shadow_offset = Vector2(0, 8)
	style.content_margin_left = 0
	style.content_margin_right = 0
	style.content_margin_top = 0
	style.content_margin_bottom = 0
	_card_bg.add_theme_stylebox_override("panel", style)
	_card_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(_card_bg)


## v1.6 卡片内状态区：建筑在页面之上（z 序靠后添加），E 打开时左上角 HUD 状态栏
## 隐藏，由这里重绘同份数据（小头像 + 四条迷你条 + 等级数字 + 红名标记）。
func _build_status_strip() -> void:
	# 状态区：卡片顶部一条，左小头像 + 四条迷你条 + 等级数字（紧凑版，不遮页面内容）
	_status_header = Panel.new()
	_status_header.name = "StatusHeader"
	_status_header.position = Vector2(132, 58)
	_status_header.size = Vector2(380, 88)
	var header_style := StyleBoxFlat.new()
	header_style.bg_color = Color(0.047, 0.086, 0.063, 0.40)
	header_style.border_color = Color(1, 1, 1, 0.24)
	header_style.set_border_width_all(1)
	header_style.set_corner_radius_all(16)
	header_style.content_margin_left = 10
	header_style.content_margin_right = 10
	header_style.content_margin_top = 8
	header_style.content_margin_bottom = 8
	_status_header.add_theme_stylebox_override("panel", header_style)
	_status_header.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_status_header.visible = false          # 等第一次喂数据再露面
	_root.add_child(_status_header)

	# 内部：横排 = 小头像 + 右侧（四条迷你条 + 等级行 + 红名标记）
	var hbox := HBoxContainer.new()
	hbox.name = "Row"
	hbox.add_theme_constant_override("separation", 12)
	hbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_status_header.add_child(hbox)

	# 小头像（40×40）：
	var avatar := Panel.new()
	avatar.name = "Avatar"
	avatar.custom_minimum_size = Vector2(40, 40)
	avatar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	avatar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var av_style := StyleBoxFlat.new()
	av_style.bg_color = Color(0.984, 0.953, 0.608, 0.95)
	av_style.border_color = Color(1, 1, 1, 0.72)
	av_style.set_border_width_all(2)
	av_style.set_corner_radius_all(9999)
	av_style.shadow_color = Color(0.651, 0.769, 0.580, 0.28)
	av_style.shadow_size = 5
	avatar.add_theme_stylebox_override("panel", av_style)
	hbox.add_child(avatar)

	var avatar_icon := _load_icon("counter/ren")
	if avatar_icon != null:
		var tex := TextureRect.new()
		tex.texture = avatar_icon
		tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		tex.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		tex.offset_left = 6.0
		tex.offset_right = -6.0
		tex.offset_top = 6.0
		tex.offset_bottom = -6.0
		tex.modulate = Color(1, 1, 1, 0.82)
		tex.mouse_filter = Control.MOUSE_FILTER_IGNORE
		avatar.add_child(tex)

	# 右侧：四条迷你条 + 等级 + 红名
	var right := VBoxContainer.new()
	right.name = "Right"
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.add_theme_constant_override("separation", 3)
	right.mouse_filter = Control.MOUSE_FILTER_IGNORE

	_bar_stamina = _make_card_bar("Stamina", 300.0, Color(0.498, 0.682, 0.424),
		Color(0.784, 0.902, 0.690))
	right.add_child(_bar_stamina["root"])
	_bar_mana = _make_card_bar("Mana", 300.0, Color(0.310, 0.573, 0.784),
		Color(0.624, 0.816, 0.933))
	right.add_child(_bar_mana["root"])
	_bar_hp = _make_card_bar("Hp", 300.0, Color(0.851, 0.329, 0.235),
		Color(1.0, 0.604, 0.478))
	right.add_child(_bar_hp["root"])
	_bar_spirit = _make_card_bar("Spirit", 300.0, Color(0.875, 0.663, 0.235),
		Color(0.984, 0.953, 0.608))
	right.add_child(_bar_spirit["root"])

	var level_row := HBoxContainer.new()
	level_row.name = "Level"
	level_row.add_theme_constant_override("separation", 6)
	level_row.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var lv_tag := Label.new()
	lv_tag.text = "LV"
	lv_tag.add_theme_font_size_override("font_size", 13)
	lv_tag.add_theme_color_override("font_color", Color(0.933, 0.965, 0.886, 0.85))
	lv_tag.add_theme_constant_override("outline_size", 3)
	lv_tag.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.55))
	level_row.add_child(lv_tag)

	_digits_row = HBoxContainer.new()
	_digits_row.name = "Digits"
	_digits_row.add_theme_constant_override("separation", 1)
	_digits_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	level_row.add_child(_digits_row)

	# 红名小标记：紧跟等级行（用占位容器保证换行时不挤）
	_red_mark = Label.new()
	_red_mark.name = "RedMark"
	_red_mark.text = "红名 · 可被无限制攻击"
	_red_mark.add_theme_font_size_override("font_size", 12)
	_red_mark.add_theme_color_override("font_color", Color(0.949, 0.220, 0.184))
	_red_mark.add_theme_constant_override("outline_size", 3)
	_red_mark.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.55))
	_red_mark.visible = false
	level_row.add_child(_red_mark)

	right.add_child(level_row)
	hbox.add_child(right)


## v1.6 卡片内的迷你状态条：样式复刻 HUD 顶部条，但更矮更窄、适合卡片顶部。
func _make_card_bar(bar_name: String, bar_width: float, from_color: Color, to_color: Color) -> Dictionary:
	var width := bar_width
	var track := Panel.new()
	track.name = "Bar_" + bar_name
	track.custom_minimum_size = Vector2(width, 9)
	track.size = Vector2(width, 9)
	track.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var track_style := StyleBoxFlat.new()
	track_style.bg_color = Color(0, 0, 0, 0.30)
	track_style.border_color = Color(1, 1, 1, 0.32)
	track_style.set_border_width_all(1)
	track_style.set_corner_radius_all(5)
	track_style.shadow_color = Color(0, 0, 0, 0.28)
	track_style.shadow_size = 2
	track_style.shadow_offset = Vector2(0, 1)
	track.add_theme_stylebox_override("panel", track_style)

	var fill := Panel.new()
	fill.name = "Fill"
	fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	fill.position = Vector2(0, 0)
	fill.size = Vector2(width, 9)

	var fill_style := StyleBoxFlat.new()
	fill_style.bg_color = from_color.lerp(to_color, 0.5)
	fill_style.set_corner_radius_all(4)
	fill_style.shadow_color = Color(from_color.r, from_color.g, from_color.b, 0.45)
	fill_style.shadow_size = 6
	fill.add_theme_stylebox_override("panel", fill_style)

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


func _set_card_bar_ratio(bar: Dictionary, ratio: float) -> void:
	if bar.is_empty():
		return
	var fill: Panel = bar.get("fill", null)
	if fill == null:
		return
	var w: float = float(bar.get("width", 340.0))
	var target := clampf(ratio, 0.0, 1.0) * w
	if is_equal_approx(fill.size.x, target):
		return
	if fill.has_meta("tween"):
		var old: Tween = fill.get_meta("tween")
		if old != null and old.is_valid():
			old.kill()
	var tw := create_tween()
	tw.tween_property(fill, "size", Vector2(target, 9.0), 0.22)
	fill.set_meta("tween", tw)


func _set_card_level_digits(level: int) -> void:
	if _digits_row == null:
		return
	if _digits_row.has_meta("level") and int(_digits_row.get_meta("level")) == level:
		return
	_digits_row.set_meta("level", level)
	for child in _digits_row.get_children():
		_digits_row.remove_child(child)
		child.queue_free()
	for ch in str(level):
		var tex := _load_num_icon(ch)
		if tex == null:
			var lbl := Label.new()
			lbl.text = ch
			lbl.add_theme_font_size_override("font_size", 19)
			lbl.add_theme_color_override("font_color", COLOR_PALE)
			_digits_row.add_child(lbl)
			continue
		var img := TextureRect.new()
		img.texture = tex
		img.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		img.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		img.custom_minimum_size = Vector2(16.0, 24.0)
		img.size = Vector2(16.0, 24.0)
		img.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_digits_row.add_child(img)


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


# ================================================================ 对外状态接口（v1.6）

## 刷新卡片内的状态区（E 打开时左上角状态栏隐藏，由这里重绘同份数据）。
## 签名与 HUD 的 set_life 一致，world_base 每 0.1 秒喂一次；幂等、轻量。
func set_life(
	hp: float, hp_max: float, spirit: float, level: int,
	kills: int, deaths: int, dying_remaining: float, spectator_remaining: float,
	stamina: float = -1.0, stamina_max: float = -1.0,
	mana: float = -1.0, mana_max: float = -1.0,
) -> void:
	if _status_header == null:
		return
	_status_header.visible = true          # 第一次喂数据就露面

	var hp_cap := maxf(hp_max, 1.0)
	_set_card_bar_ratio(_bar_hp, hp / hp_cap)
	if stamina_max > 0.0:
		_set_card_bar_ratio(_bar_stamina, stamina / stamina_max)
	else:
		_set_card_bar_ratio(_bar_stamina, 0.64)
	if mana_max > 0.0:
		_set_card_bar_ratio(_bar_mana, mana / mana_max)
	else:
		_set_card_bar_ratio(_bar_mana, 0.41)
	var need := float(maxi(level + 1, 1))
	_set_card_bar_ratio(_bar_spirit, clampf(fmod(maxf(spirit, 0.0), need) / need, 0.0, 1.0))

	_set_card_level_digits(level)


func set_red(value: bool) -> void:
	if _red_mark == null:
		return
	_red_mark.visible = value


## 右侧竖排 + 左下横排的功能按钮。
func _build_slot_bar() -> void:
	_slot_bar = Control.new()
	_slot_bar.name = "SlotBar"
	_slot_bar.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_slot_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(_slot_bar)

	# 右上竖排（自上而下）
	var right := ["help", "exit", "bag", "quest", "setting", "chat"]
	var right_icons := ["help", "exit", "shop", "task", "setting", "chat"]
	for i in right.size():
		var btn := _make_slot(right[i], right_icons[i])
		btn.position = Vector2(1280 - 24 - 68, 196 + i * 80)
		_slot_bar.add_child(btn)

	# 左下横排
	var left := ["friends", "map", "skill"]
	var left_icons := ["friends", "map", "skill"]
	for i in left.size():
		var btn := _make_slot(left[i], left_icons[i])
		btn.position = Vector2(24 + i * 82, 720 - 26 - 68)
		_slot_bar.add_child(btn)


## 单个方形按钮。
func _make_slot(page_key: String, icon_name: String) -> Button:
	var btn := Button.new()
	btn.name = "Slot_" + page_key
	btn.custom_minimum_size = Vector2(68, 68)
	btn.size = Vector2(68, 68)
	btn.focus_mode = Control.FOCUS_NONE
	btn.text = ""
	btn.mouse_filter = Control.MOUSE_FILTER_STOP

	# 图标：从素材库加载，取不到就退化成纯色方块（不崩）
	var tex := _load_icon(icon_name)
	if tex != null:
		btn.icon = tex
		btn.expand_icon = true
		btn.add_theme_constant_override("icon_max_width", 44)

	btn.add_theme_stylebox_override("normal", _slot_style(false))
	btn.add_theme_stylebox_override("hover", _slot_style(false, true))
	btn.add_theme_stylebox_override("pressed", _slot_style(false, true))
	btn.add_theme_stylebox_override("focus", _slot_style(false))

	btn.pressed.connect(_on_slot_pressed.bind(page_key))
	_slot_nodes[page_key] = btn
	return btn


func _slot_style(lit: bool, hover: bool = false) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	if lit:
		style.bg_color = Color(0.984, 0.953, 0.608, 0.16)
		style.border_color = COLOR_PALE
		style.set_border_width_all(2)
		style.shadow_color = Color(0.984, 0.953, 0.608, 0.42)
		style.shadow_size = 10
	else:
		style.bg_color = GLASS_STRONG if hover else GLASS
		style.border_color = LINE if hover else LINE_SOFT
		style.set_border_width_all(1)
	style.set_corner_radius_all(17)
	style.content_margin_left = 8
	style.content_margin_right = 8
	style.content_margin_top = 8
	style.content_margin_bottom = 8
	return style


## 按页面 key 建好所有页面（初始全隐藏）。
func _build_pages() -> void:
	_page_root = Control.new()
	_page_root.name = "Pages"
	_page_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_page_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(_page_root)

	_page_nodes["skill"] = _build_skill_page()
	_page_nodes["map"] = _build_map_page()
	for key in ["friends", "bag", "quest", "chat"]:
		_page_nodes[key] = _build_list_page(key)
	_page_nodes["help"] = _build_info_page("help")
	_page_nodes["setting"] = _build_info_page("setting")

	for key in _page_nodes:
		var node: Control = _page_nodes[key]
		node.visible = false
		_page_root.add_child(node)


# ---------------------------------------------------------------- 技能页

## 技能页：五角星轮廓 + 五角能力按钮 + 内层雷达图（当前 vs 上限）。
func _build_skill_page() -> Control:
	var page := Control.new()
	page.name = "PageSkill"
	page.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	page.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var center := Vector2(640, 340)      # 略高于正中，给底部输入条让位
	var star_r := 250.0
	var inner_r := star_r * 0.40
	var btn_r := 38.0

	# ① 五角星轮廓：真正的五角星（10 个顶点，外/内半径交替 0.382）。
	#    深色粗线打底 + 亮线压面，保证无卡片时在浅色场景上也看得清。
	var outline_pts := _star_outline_points(center, star_r)

	var shadow := Line2D.new()
	shadow.points = outline_pts
	shadow.width = 5.0
	shadow.default_color = Color(0.047, 0.086, 0.063, 0.34)
	shadow.joint_mode = Line2D.LINE_JOINT_ROUND
	shadow.closed = true
	page.add_child(shadow)

	var bright := Line2D.new()
	bright.points = outline_pts
	bright.width = 2.2
	bright.default_color = Color(1, 1, 1, 0.92)
	bright.joint_mode = Line2D.LINE_JOINT_ROUND
	bright.closed = true
	page.add_child(bright)

	# ② 雷达网格：4 层同心五边形 + 5 条轴线（都画两层：深底 + 亮线）
	for ring in range(1, 5):
		var r: float = inner_r * float(ring) / 4.0
		var pts := _pentagon_points(center, r)

		var grid_shadow := Line2D.new()
		grid_shadow.points = pts
		grid_shadow.width = 2.6
		grid_shadow.default_color = Color(0.039, 0.078, 0.055, 0.30)
		grid_shadow.closed = true
		grid_shadow.joint_mode = Line2D.LINE_JOINT_ROUND
		page.add_child(grid_shadow)

		var grid_line := Line2D.new()
		grid_line.points = pts
		grid_line.width = 1.2
		grid_line.default_color = Color(1, 1, 1, 0.34)
		grid_line.closed = true
		grid_line.joint_mode = Line2D.LINE_JOINT_ROUND
		page.add_child(grid_line)

	for i in 5:
		var a := center
		var b := _pentagon_vertex(center, inner_r, i)
		var axis_shadow := Line2D.new()
		axis_shadow.points = PackedVector2Array([a, b])
		axis_shadow.width = 2.4
		axis_shadow.default_color = Color(0.039, 0.078, 0.055, 0.26)
		page.add_child(axis_shadow)

		var axis := Line2D.new()
		axis.points = PackedVector2Array([a, b])
		axis.width = 1.1
		axis.default_color = Color(1, 1, 1, 0.26)
		page.add_child(axis)

	# ③ 上限区（虚线的近似：半透明淡黄填充，覆盖满轴）
	_radar_cap = Polygon2D.new()
	_radar_cap.color = Color(0.984, 0.953, 0.608, 0.12)
	page.add_child(_radar_cap)

	# ④ 当前区（实心绿，带描边感靠 z 序叠在网格上）
	_radar_now = Polygon2D.new()
	_radar_now.color = Color(0.651, 0.769, 0.580, 0.62)
	page.add_child(_radar_now)

	# ⑤ 五个角上的能力按钮（落在星角外侧）
	for i in 5:
		var pos: Vector2 = _pentagon_vertex(center, star_r * 1.02, i)
		var btn := Button.new()
		btn.name = "Skill_" + SKILL_KEYS[i]
		btn.size = Vector2(btn_r * 2.0, btn_r * 2.0)
		btn.position = pos - btn.size * 0.5
		btn.focus_mode = Control.FOCUS_NONE
		btn.text = SKILL_NAMES[i]        # 暂时用字，等图标做好再换
		btn.add_theme_font_size_override("font_size", 20)
		btn.add_theme_stylebox_override("normal", _circle_style(false))
		btn.add_theme_stylebox_override("hover", _circle_style(false, true))
		btn.add_theme_stylebox_override("pressed", _circle_style(false, true))
		btn.pressed.connect(_on_skill_pressed.bind(i))
		page.add_child(btn)
		_star_buttons.append(btn)

	# 存下几何参数，刷新时要复用
	page.set_meta("center", center)
	page.set_meta("inner_r", inner_r)

	return page


func _circle_style(lit: bool, hover: bool = false) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.063, 0.102, 0.078, 0.52)
	if hover:
		style.bg_color = Color(0.984, 0.953, 0.608, 0.22)
	if lit:
		style.bg_color = Color(0.984, 0.953, 0.608, 0.30)
	style.border_color = COLOR_PALE if lit else LINE
	style.set_border_width_all(2)
	style.set_corner_radius_all(9999)   # 圆
	style.content_margin_left = 4
	style.content_margin_right = 4
	style.content_margin_top = 4
	style.content_margin_bottom = 4
	return style


# ---------------------------------------------------------------- 地图页

## 地图页：八边形灵系轮盘（六条辐条 + 六个符号位）。
func _build_map_page() -> Control:
	var page := Control.new()
	page.name = "PageMap"
	page.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	page.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var center := Vector2(640, 340)
	var r := 202.0
	var core := 74.0

	# 中心八边形
	var ring := Line2D.new()
	ring.points = _ngon_points(center, core, 8, PI / 8.0)
	ring.width = 2.1
	ring.default_color = Color(1, 1, 1, 0.88)
	ring.closed = true
	ring.joint_mode = Line2D.LINE_JOINT_ROUND
	page.add_child(ring)

	# 六个节点 + 辐条
	for i in 6:
		var pos: Vector2 = _ngon_vertex(center, r, 6, i)
		var shadow := Line2D.new()
		shadow.points = PackedVector2Array([center, pos])
		shadow.width = 3.2
		shadow.default_color = Color(0.047, 0.086, 0.063, 0.30)
		page.add_child(shadow)

		var spoke := Line2D.new()
		spoke.points = PackedVector2Array([center, pos])
		spoke.width = 1.6
		spoke.default_color = Color(1, 1, 1, 0.40)
		page.add_child(spoke)

		var node := Button.new()
		node.size = Vector2(72, 72)
		node.position = pos - node.size * 0.5
		node.focus_mode = Control.FOCUS_NONE
		node.text = ""
		node.add_theme_stylebox_override("normal", _circle_style(false))
		node.add_theme_stylebox_override("hover", _circle_style(false, true))
		node.add_theme_stylebox_override("pressed", _circle_style(false, true))
		page.add_child(node)

	return page


# ---------------------------------------------------------------- 列表页

func _build_list_page(list_key: String) -> Control:
	var page := Control.new()
	page.name = "Page_" + list_key
	page.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	page.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var scroll := ScrollContainer.new()
	scroll.name = "Scroll"
	# y=160：让开 v1.6 卡片顶部状态区（状态区底缘约 146）
	scroll.position = Vector2(410, 160)
	scroll.size = Vector2(460, 440)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.custom_minimum_size = Vector2(460, 440)
	page.add_child(scroll)

	var list := VBoxContainer.new()
	list.name = "List"
	list.custom_minimum_size = Vector2(460, 0)
	list.add_theme_constant_override("separation", 8)
	scroll.add_child(list)

	page.set_meta("list_key", list_key)
	return page


func _refresh_list_page(list_key: String) -> void:
	var page: Control = _page_nodes.get(list_key)
	if page == null:
		return
	var list: VBoxContainer = page.get_node_or_null("Scroll/List")
	if list == null:
		return

	for child in list.get_children():
		child.queue_free()

	var groups: Array = _lists.get(list_key, [])
	for group in groups:
		var rows: Array = group.get("rows", [])
		if rows.is_empty():
			continue
		var title := str(group.get("title", ""))
		if title != "":
			list.add_child(_make_group_head(title, rows.size()))
		for row in rows:
			list.add_child(_make_list_row(row))


func _make_group_head(title: String, count: int) -> Control:
	var head := HBoxContainer.new()
	head.custom_minimum_size = Vector2(0, 26)
	head.add_theme_constant_override("separation", 8)

	var bar := ColorRect.new()
	bar.color = Color(0.984, 0.953, 0.608, 0.62)
	bar.custom_minimum_size = Vector2(2, 16)
	bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	head.add_child(bar)

	var title_label := Label.new()
	title_label.text = title
	title_label.add_theme_font_size_override("font_size", 13)
	title_label.add_theme_color_override("font_color", Color(0.984, 0.953, 0.608, 0.95))
	head.add_child(title_label)

	var count_label := Label.new()
	count_label.text = str(count)
	count_label.add_theme_font_size_override("font_size", 11)
	count_label.add_theme_color_override("font_color", Color(0.933, 0.965, 0.886, 0.6))
	head.add_child(count_label)

	return head


func _make_list_row(row: Dictionary) -> Control:
	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(460, 62)
	panel.add_theme_stylebox_override("panel", _row_style())

	var hbox := HBoxContainer.new()
	hbox.add_theme_constant_override("separation", 12)
	panel.add_child(hbox)

	# 状态点
	var dot := Panel.new()
	dot.custom_minimum_size = Vector2(9, 9)
	dot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var dot_style := StyleBoxFlat.new()
	var online: Variant = row.get("online", true)
	dot_style.bg_color = (Color(0.984, 0.953, 0.608, 0.9) if online != false
		else Color(0.784, 0.824, 0.784, 0.4))
	dot_style.set_corner_radius_all(9999)
	dot.add_theme_stylebox_override("panel", dot_style)
	panel.add_child(dot)
	# 用 HBox 包一层，保证居中
	var dot_wrap := CenterContainer.new()
	dot_wrap.custom_minimum_size = Vector2(10, 0)
	dot_wrap.add_child(dot)
	hbox.add_child(dot_wrap)

	# 标题 + 副标题
	var body := VBoxContainer.new()
	body.add_theme_constant_override("separation", 2)
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var name_label := Label.new()
	name_label.text = str(row.get("name", ""))
	name_label.add_theme_font_size_override("font_size", 15)
	name_label.add_theme_color_override("font_color", Color.WHITE)
	body.add_child(name_label)

	var sub_label := Label.new()
	sub_label.text = str(row.get("sub", ""))
	sub_label.add_theme_font_size_override("font_size", 12)
	sub_label.add_theme_color_override("font_color", Color(0.933, 0.965, 0.886, 0.82))
	body.add_child(sub_label)

	hbox.add_child(body)

	# 右侧标签
	var tag := str(row.get("tag", ""))
	if tag != "":
		var tag_label := Label.new()
		tag_label.text = tag
		tag_label.add_theme_font_size_override("font_size", 12)
		tag_label.add_theme_color_override("font_color", COLOR_PALE)
		hbox.add_child(tag_label)

	if online == false:
		panel.modulate = Color(1, 1, 1, 0.62)

	return panel


func _row_style() -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = GLASS_DARK
	style.border_color = Color(1, 1, 1, 0.50)
	style.set_border_width_all(1)
	style.set_corner_radius_all(14)
	style.content_margin_left = 16
	style.content_margin_right = 16
	style.content_margin_top = 10
	style.content_margin_bottom = 10
	return style


# ---------------------------------------------------------------- 帮助 / 设置

func _build_info_page(page_key: String) -> Control:
	var page := Control.new()
	page.name = "Page_" + page_key
	page.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	page.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var scroll := ScrollContainer.new()
	# y=160：让开 v1.6 卡片顶部状态区（状态区底缘约 146）
	scroll.position = Vector2(360, 160)
	scroll.size = Vector2(560, 460)
	scroll.custom_minimum_size = Vector2(560, 460)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	page.add_child(scroll)

	var list := VBoxContainer.new()
	list.custom_minimum_size = Vector2(560, 0)
	list.add_theme_constant_override("separation", 8)
	scroll.add_child(list)

	if page_key == "help":
		var rows := [
			["移动", "WASD"], ["疾行", "Shift"], ["跳跃", "空格"],
			["攻击", "鼠标左键"], ["复活濒死者", "Q"], ["角色面板", "E"],
			["碰撞箱", "F4"], ["调试面板", "F3"], ["释放鼠标 / 关闭页面", "Esc"],
		]
		for r in rows:
			list.add_child(_make_info_row(r[0], r[1], false))
	else:
		var rows := [
			["音效", "", true], ["背景音乐", "", true],
			["伤害数字", "", true], ["他人可视化", "", true],
			["画质", "高", false], ["鼠标灵敏度", "中", false],
			["语言", "简体中文", false],
		]
		for r in rows:
			list.add_child(_make_info_row(r[0], r[1], bool(r[2])))

	return page


func _make_info_row(label_text: String, value_text: String, switch: bool) -> Control:
	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(560, 46)
	panel.add_theme_stylebox_override("panel", _row_style())

	var hbox := HBoxContainer.new()
	panel.add_child(hbox)

	var name_label := Label.new()
	name_label.text = label_text
	name_label.add_theme_font_size_override("font_size", 14)
	name_label.add_theme_color_override("font_color", Color(0.933, 0.965, 0.886, 0.86))
	name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hbox.add_child(name_label)

	if switch:
		var check := CheckButton.new()
		check.button_pressed = true
		check.focus_mode = Control.FOCUS_NONE
		hbox.add_child(check)
	else:
		var value_label := Label.new()
		value_label.text = value_text
		value_label.add_theme_font_size_override("font_size", 13)
		value_label.add_theme_color_override("font_color", COLOR_PALE)
		hbox.add_child(value_label)

	return panel


# ================================================================ 交互

func _on_slot_pressed(page_key: String) -> void:
	# 「退出」没有页面：只高亮它自己，页面全藏（但记住上次页面）
	if page_key == "exit":
		_hide_all_pages()
		_current_page = ""
		_highlight_only("exit")
		_current_slot = "exit"
		return

	# 再点同一个按钮 = 收起（页面记住，下次打开还回到这里）
	if _current_slot == page_key and _current_page == page_key:
		_last_page = page_key
		_current_page = ""
		_hide_all_pages()
		_current_slot = ""
		_highlight_only("")
		return

	_highlight_only(page_key)
	_current_slot = page_key
	_open_page(page_key)


func _highlight_only(page_key: String) -> void:
	for key in _slot_nodes:
		var btn: Button = _slot_nodes[key]
		btn.add_theme_stylebox_override("normal", _slot_style(key == page_key))
		btn.add_theme_stylebox_override("hover", _slot_style(key == page_key, true))


func _open_page(page_key: String) -> void:
	_current_page = page_key
	_last_page = page_key          # 记住它：下次打开要回到这一页
	for key in _page_nodes:
		var node: Control = _page_nodes[key]
		node.visible = (key == page_key)
	# 打开时刷新内容（列表 / 技能要读最新数据）
	if page_key == "skill":
		_refresh_skill_page()
	elif page_key == "chat":
		_refresh_chat_page()
	elif _lists.has(page_key):
		_refresh_list_page(page_key)


## 只隐藏页面，**不清 _last_page**：关面板时用，下次打开还要回到原页。
func _hide_all_pages() -> void:
	for key in _page_nodes:
		var node: Control = _page_nodes[key]
		node.visible = false


func _on_skill_pressed(index: int) -> void:
	# 选中态：每次只亮一个
	for i in _star_buttons.size():
		var btn: Button = _star_buttons[i]
		btn.add_theme_stylebox_override("normal", _circle_style(i == index))


# ================================================================ 刷新

## 重画技能页的雷达（当前区 + 上限区）。
func _refresh_skill_page() -> void:
	if _radar_now == null or _radar_cap == null:
		return
	var page: Control = _page_nodes.get("skill")
	if page == null:
		return

	# 几何参数在建页时存进了 meta，这里取回来，保证与图形严格对齐
	var center: Vector2 = page.get_meta("center", Vector2(640, 340))
	var inner_r: float = float(page.get_meta("inner_r", 100.0))
	var cap := skill_cap_by_spirit(_spirit_level)

	# 上限：所有轴拉满（= 本灵力等级能到的最高能力）
	_radar_cap.polygon = _pentagon_points_array(center, inner_r)

	# 当前：按 level / cap 的比例
	var pts := PackedVector2Array()
	for i in SKILL_KEYS.size():
		var ratio: float = clampf(float(_skills[SKILL_KEYS[i]]) / float(cap), 0.0, 1.0)
		pts.append(_pentagon_vertex(center, inner_r * ratio, i))
	_radar_now.polygon = pts

	# 按钮状态：顶到上限的按钮变琥珀色
	for i in _star_buttons.size():
		var btn: Button = _star_buttons[i]
		var lv: float = float(_skills[SKILL_KEYS[i]])
		var capped := lv >= float(cap)
		btn.modulate = COLOR_AMBER if capped else Color.WHITE


func _refresh_chat_page() -> void:
	var page: Control = _page_nodes.get("chat")
	if page == null:
		return
	var list: VBoxContainer = page.get_node_or_null("Scroll/List")
	if list == null:
		return
	for child in list.get_children():
		child.queue_free()

	for msg in _chat:
		var mine: bool = bool(msg.get("mine", false))
		var panel := PanelContainer.new()
		panel.custom_minimum_size = Vector2(380, 0)
		panel.size_flags_horizontal = (Control.SIZE_SHRINK_END if mine
			else Control.SIZE_SHRINK_BEGIN)
		var style := _row_style()
		if mine:
			style.bg_color = Color(0.306, 0.275, 0.118, 0.66)
			style.border_color = Color(0.984, 0.953, 0.608, 0.72)
		panel.add_theme_stylebox_override("panel", style)

		var body := VBoxContainer.new()
		body.add_theme_constant_override("separation", 2)
		var who := Label.new()
		who.text = str(msg.get("who", ""))
		who.add_theme_font_size_override("font_size", 11)
		who.add_theme_color_override("font_color", Color(0.933, 0.965, 0.886, 0.78))
		body.add_child(who)
		var text_node := Label.new()
		text_node.text = str(msg.get("text", ""))
		text_node.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		text_node.add_theme_font_size_override("font_size", 14)
		text_node.add_theme_color_override("font_color", Color.WHITE)
		body.add_child(text_node)
		panel.add_child(body)
		list.add_child(panel)


# ================================================================ 几何工具

## 五角星轮廓的 10 个顶点（外/内交替）。
func _star_outline_points(center: Vector2, r: float) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for i in 10:
		var rad: float = r if i % 2 == 0 else r * 0.382
		var ang: float = PI * float(i) / 5.0 - PI / 2.0
		pts.append(center + Vector2(cos(ang), sin(ang)) * rad)
	return pts


## 正五边形顶点（用于雷达网格）。
func _pentagon_points(center: Vector2, r: float) -> PackedVector2Array:
	return _ngon_points(center, r, 5, 0.0)


func _pentagon_points_array(center: Vector2, r: float) -> PackedVector2Array:
	return _ngon_points(center, r, 5, 0.0)


## 第 i 个五边形顶点（五个角的方向，朝上为第 0 个）。
func _pentagon_vertex(center: Vector2, r: float, i: int) -> Vector2:
	return _ngon_vertex(center, r, 5, i)


func _ngon_points(center: Vector2, r: float, n: int, offset: float) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for i in n:
		pts.append(_ngon_vertex(center, r, n, i, offset))
	return pts


func _ngon_vertex(center: Vector2, r: float, n: int, i: int, offset: float = 0.0) -> Vector2:
	var ang: float = TAU * float(i) / float(n) - PI / 2.0 + offset
	return center + Vector2(cos(ang), sin(ang)) * r


# ================================================================ 资源

func _load_icon(name: String) -> Texture2D:
	var path := ICON_DIR + name + ".svg"
	if ResourceLoader.exists(path):
		return load(path) as Texture2D
	# Godot 导入 SVG 后是 .svg.import 资源；直接 load 一般能拿到 CompressedTexture2D
	var fallback := path + ".import"
	if FileAccess.file_exists(fallback):
		return load(path) as Texture2D
	push_warning("图标未找到：" + path)
	return null
