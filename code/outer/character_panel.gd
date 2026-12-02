extends CanvasLayer
## 角色面板（按 E 展开 / 收起）—— HTML 原型的严格 Godot 移植。
##
## 设计来源：reference/ui/hud_demo.html（浏览器里的交互原型）。
## **v1.7~v1.11：严格按照 HTML 草图实现** —— HTML 草图的样子就是游戏里实际渲染的样子。
## 所有坐标都按 1280×720 设计稿铺。
## v1.11 起：面板整体缩小为窗口中央的 70%（四周各留 15% 边距，对齐 HTML fit() 0.70），
## 设计坐标 → 逻辑坐标（scale 0.70 + 居中）→ 窗口（stretch=canvas_items）两级线性串联，
## 与 HUD 在任意窗口比例下方向一致、互不冲突：
##   * **玻璃卡底 = HTML #stage**：半透明深色 rgba(10,18,14,.34) + 16px 圆角 +
##     1px 白 20% 描边 + 大软下投影；毛玻璃 blur(16px) 无原生等效 → 半透明近似，
##     3D 场景从卡内透出（这是设计意图："透过面板能看到场景"）；
##   * **没有卡片底板**：页面内容直接渲染在场景上（.panel 透明无边框）；
##   * **槽位按钮 .slot**：68×68、圆角 17、玻璃底 rgba(255,255,255,.10)、
##     1px 白 28% 描边，图标 64%（≈43px）居中，hover 提亮、on 淡黄高亮；
##   * **角色信息（头像 + 四条 + LV）只存在卡内 #status**（HTML 唯一一份），
##     随卡缩放；屏幕左上条由 hud.gd 提供（面板开时不重复显示）；
##   * **纯图标 + 几何化**：按钮不写字，位置固定；
##   * **半透明**：所有控件只占很低的底色，透过它们仍能看见背后的场景。
##
## 布局（与原型一致）：
##   右上竖排  帮助 / 退出 / 道具 / 任务 / 设置 / 聊天
##   左下横排  好友 / 地图 / 技能点
##   底部      常驻消息发送框 #composer（打开面板时可见）
##   页面      技能(五角星+雷达) / 地图(八边形) / 列表×4 / 帮助 / 设置（居中、直接铺场景）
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

## 玻璃底色（很低的白色不透明度：要能看见背后的场景）。HTML: --glass / --glass-strong。
const GLASS := Color(1, 1, 1, 0.10)
const GLASS_STRONG := Color(1, 1, 1, 0.17)
const GLASS_DARK := Color(16.0 / 255.0, 26.0 / 255.0, 20.0 / 255.0, 0.34)   # 列表行底
const LINE_SOFT := Color(1, 1, 1, 0.28)
const LINE := Color(1, 1, 1, 0.58)

## 五个物种能力（与原型 SKILLS 一致）。
const SKILL_KEYS := ["fire", "water", "wood", "metal", "earth"]
const SKILL_NAMES := ["火", "水", "木", "金", "土"]
## 能力按钮的 SVG 图标（自绘纯白几何符号，统一放 skill/ 子目录，靠 modulate 染色）。
## 白色底图 → 常态 COLOR_PALE、顶到上限 COLOR_AMBER，由 _refresh_skill_page 驱动。
const SKILL_ICON_DIR := "res://assets/icons/buttons/hud/skill/"

## 图标路径（资源母本在根 assets/，游戏内是 res://assets/...）。
const ICON_DIR := "res://assets/icons/buttons/hud/"

## v1.10：卡片缩放（HTML fit() 的 70%：--s = fit * 0.70，四周留 ~30% 边距）。
const DESIGN_SIZE := Vector2(1280, 720)   ## 设计稿基准尺寸（HTML 原型）
const CARD_RATIO := 0.70                  ## 卡片占窗口比例（对齐 HTML #stage 缩放 0.70）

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

# ================================================================ 节点
var _root: Control            ## 整块面板的根（随之缩放 = HTML #stage 卡）
var _stage_glass: Panel       ## #stage 的半透明玻璃卡底（深色玻璃，见 HTML #stage）
var _slot_bar: Control        ## 右侧 + 左下按钮区
var _page_root: Control       ## 页面容器
var _page_nodes := {}         ## key -> Control
var _slot_nodes := {}         ## key -> Button
var _open := false

## 技能页用到的图形节点（每次重建太浪费，建一次、之后只改形状）。
var _radar_now: Polygon2D
var _radar_cap: Polygon2D
var _star_buttons: Array = []
## 每个角按钮的图标节点（与 _star_buttons 一一对应；modulate 染色用）。
var _star_icons: Array = []

## v1.7 常驻底部消息发送框 #composer（HTML 原样：560×46 圆角 23 玻璃条）。
var _composer: Panel            ## 整个 #composer 玻璃条
var _composer_input: Label      ## 消息占位/输入（先做视觉，回车发送后续接）
var _input_text := ""


func _ready() -> void:
	# 与 HUD 同层（1），不要往上叠——左上角角色状态条（HUD #status）依然可见。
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


## v1.8：返回卡片内容根（_root）。HUD 会在这里挂「卡片内完整状态条」
##（头像 + 四条 + LV）。HTML #status 在面板打开时由卡片接管显示。
func get_card_content_root() -> Control:
	return _root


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
	# v1.10：**卡片缩小**。根不再铺满全屏，而是保持 1280×720 设计尺寸，
	# 整体 scale 0.70 + 居中 → 卡片 = 窗口中央 70%，四周各留 15% 边距。
	# （对齐 HTML #stage 的 fit() → scale(0.70)）
	# 玻璃卡 / 页面 / 槽位 / composer 全是 _root 子节点，随卡整体缩放。
	_root.size = DESIGN_SIZE
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_root)

	# v1.10：**玻璃卡底**（对齐 HTML #stage）。
	# #stage：background rgba(10,18,14,.34)；border 1px rgba(255,255,255,.20)；
	# border-radius 16px；box-shadow 大而软的下投影 + 内描边。
	# backdrop-filter: blur(16px)（毛玻璃）Godot 无原生等效 → 用半透明深色近似，
	# 3D 世界仍能从卡内透出（等价于把 blur 降到最小）。
	_stage_glass = Panel.new()
	_stage_glass.name = "StageGlass"
	_stage_glass.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_stage_glass.mouse_filter = Control.MOUSE_FILTER_STOP
	var glass_style := StyleBoxFlat.new()
	glass_style.bg_color = Color(10.0 / 255.0, 18.0 / 255.0, 14.0 / 255.0, 0.34)
	glass_style.border_color = Color(1, 1, 1, 0.20)
	glass_style.set_border_width_all(1)
	glass_style.set_corner_radius_all(16)
	glass_style.shadow_color = Color(0, 0, 0, 0.50)
	glass_style.shadow_size = 70
	glass_style.shadow_offset = Vector2(0, 26)
	glass_style.set_content_margin_all(0)
	_stage_glass.add_theme_stylebox_override("panel", glass_style)
	_root.add_child(_stage_glass)

	_build_pages()
	_build_slot_bar()
	_build_composer()

	# v1.10：卡片缩放到窗口中央 60%（四周 20% 边距）。
	# 在 stretch=canvas_items 的逻辑坐标系内做**有意**的统一变换，不与引擎缩放冲突
	#（引擎负责「逻辑坐标→窗口」，这里负责「设计坐标→逻辑坐标」，两级线性串联）。
	get_viewport().size_changed.connect(_apply_card_scale)
	_apply_card_scale()


## v1.10：卡片 = 窗口中央 70%，四周各留 15% 边距（对齐 HTML fit() 的 0.70）。
## 设计尺寸 1280×720 缩放 0.70 → 896×504；在逻辑视口内居中，
## 标准 16:9（逻辑 1280×720）时四周边距恰为 192/108px = 窗口的 15%。
func _apply_card_scale() -> void:
	if _root == null:
		return
	var vp := get_viewport().get_visible_rect().size
	if vp.x <= 0 or vp.y <= 0:
		return
	_root.scale = Vector2(CARD_RATIO, CARD_RATIO)
	_root.position = (vp - DESIGN_SIZE * CARD_RATIO) * 0.5


## v1.7：**常驻底部消息发送框** #composer（HTML 原样）：
##   560×46、圆角 23、玻璃底 rgba(20,30,24,.30) + 白 .42 描边 + 内高光，
##   左侧输入区（占位文字），右侧 34×34 圆形发送钮。打开面板时可见。
func _build_composer() -> void:
	_composer = Panel.new()
	_composer.name = "Composer"
	_composer.position = Vector2(360, 648)   # (1280-560)/2=360, 720-26-46=648
	_composer.size = Vector2(560, 46)
	_composer.mouse_filter = Control.MOUSE_FILTER_STOP
	var style := StyleBoxFlat.new()
	style.bg_color = Color(20.0 / 255.0, 30.0 / 255.0, 24.0 / 255.0, 0.30)
	style.border_color = Color(1, 1, 1, 0.42)
	style.set_border_width_all(1)
	style.set_corner_radius_all(23)
	style.shadow_color = Color(0, 0, 0, 0.30)
	style.shadow_size = 8
	style.shadow_offset = Vector2(0, 4)
	style.content_margin_left = 20
	style.content_margin_right = 6
	style.content_margin_top = 0
	style.content_margin_bottom = 0
	_composer.add_theme_stylebox_override("panel", style)
	_root.add_child(_composer)

	var box := HBoxContainer.new()
	box.name = "Row"
	box.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_composer.add_child(box)

	_composer_input = Label.new()
	_composer_input.name = "Input"
	_composer_input.text = "发送消息…"
	_composer_input.add_theme_font_size_override("font_size", 14)
	_composer_input.add_theme_color_override("font_color", Color(0.933, 0.965, 0.886, 0.45))
	_composer_input.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_composer_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(_composer_input)

	var send := Button.new()
	send.name = "SendBtn"
	send.custom_minimum_size = Vector2(34, 34)
	send.size = Vector2(34, 34)
	send.text = "➤"
	send.add_theme_font_size_override("font_size", 16)
	send.add_theme_color_override("font_color", Color(0.933, 0.965, 0.886, 0.9))
	var send_style := StyleBoxFlat.new()
	send_style.bg_color = Color(1, 1, 1, 0.12)
	send_style.border_color = Color(1, 1, 1, 0.42)
	send_style.set_border_width_all(1)
	send_style.set_corner_radius_all(9999)
	send_style.content_margin_left = 0
	send_style.content_margin_right = 0
	send_style.content_margin_top = 0
	send_style.content_margin_bottom = 0
	send.add_theme_stylebox_override("normal", send_style)
	send.add_theme_stylebox_override("hover", send_style)
	send.add_theme_stylebox_override("pressed", send_style)
	send.add_theme_stylebox_override("focus", send_style)
	send.mouse_filter = Control.MOUSE_FILTER_STOP
	box.add_child(send)


## 右侧竖排 + 左下横排的功能按钮。
func _build_slot_bar() -> void:
	_slot_bar = Control.new()
	_slot_bar.name = "SlotBar"
	_slot_bar.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_slot_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(_slot_bar)

	# 右上竖排（HTML：right:24 top:126，6 个槽，gap 12 → 68+12=80 步进）
	# 顺序：帮助 / 退出 / 道具 / 任务 / 设置 / 聊天
	var right := ["help", "exit", "bag", "quest", "setting", "chat"]
	var right_icons := ["help", "exit", "shop", "task", "setting", "chat"]
	for i in right.size():
		var btn := _make_slot(right[i], right_icons[i])
		btn.position = Vector2(1280 - 24 - 68, 126 + i * 80)
		_slot_bar.add_child(btn)

	# 左下横排（HTML：left:24 bottom:26，3 个槽，gap 14 → 68+14=82 步进）
	var left := ["friends", "map", "skill"]
	var left_icons := ["friends", "map", "skill"]
	for i in left.size():
		var btn := _make_slot(left[i], left_icons[i])
		btn.position = Vector2(24 + i * 82, 720 - 26 - 68)
		_slot_bar.add_child(btn)


## 单个方形按钮（HTML .slot：68×68、圆角 17、玻璃底、图标 64% 居中）。
func _make_slot(page_key: String, icon_name: String) -> Button:
	var btn := Button.new()
	btn.name = "Slot_" + page_key
	btn.custom_minimum_size = Vector2(68, 68)
	btn.size = Vector2(68, 68)
	btn.focus_mode = Control.FOCUS_NONE
	btn.text = ""
	btn.mouse_filter = Control.MOUSE_FILTER_STOP

	# 图标：CenterContainer 包固定 44×44 TextureRect（HTML .slot img 64% ≈ 68*0.64）。
	# 不用 btn.icon / expand_icon：Button 自带的图标对齐在 4.x 受内容边距影响、且非正方形
	# 图标会发生肉眼可见的偏移（9 个槽各自偏心），CenterContainer 能做到任意尺寸严格居中。
	var centerC := CenterContainer.new()
	centerC.name = "IconWrap"
	centerC.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	centerC.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var icon := TextureRect.new()
	icon.name = "Icon"
	icon.texture = _load_icon(icon_name)
	if icon.texture != null:
		icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		icon.custom_minimum_size = Vector2(44, 44)
		icon.size = Vector2(44, 44)
		icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	centerC.add_child(icon)
	btn.add_child(centerC)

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
		# .slot.on：边框淡黄 !important + 底淡黄 16% + 光晕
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
	# HTML .slot 阴影：0 5px 16px rgba(0,0,0,.26)（下拉投影，近似 blur）
	style.shadow_color = Color(0, 0, 0, 0.26)
	style.shadow_size = 16
	style.shadow_offset = Vector2(0, 5)
	# 图标 64% 居中、不留 content_margin（HTML .slot 没有 padding，图标直接铺满 64%）
	style.content_margin_left = 0
	style.content_margin_right = 0
	style.content_margin_top = 0
	style.content_margin_bottom = 0
	# Godot 默认样式有 content margin，清干净才能让 icon 真正居中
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

	var center := Vector2(640, 330)      # HTML：居中(640,360) + margin-top:-30（给底部输入条让位）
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
		btn.text = ""        # v1.12：改图标，不再写字
		btn.add_theme_stylebox_override("normal", _circle_style(false))
		btn.add_theme_stylebox_override("hover", _circle_style(false, true))
		btn.add_theme_stylebox_override("pressed", _circle_style(false, true))
		btn.pressed.connect(_on_skill_pressed.bind(i))

		# 能力图标：纯白几何符号，常态染 COLOR_PALE、顶到上限染 COLOR_AMBER
		# （染色只作用于图标本身，玻璃圆底不受影响，和 HTML 符号色一致）。
		# 尺寸：图标盒 = 按钮同尺寸（76px）。HTML 里符号按 S=BTN_R/30 等比放大、
		# 只占按钮直径约 47%（fire 28×S≈35px）；SVG 内容占 256 画布的 120/256，
		# 盒 76px → 字形 ≈ 35px，正好与 HTML 一致。TextureRect 居中不裁剪。
		var icon := TextureRect.new()
		icon.name = "Icon"
		icon.texture = _load_skill_icon(SKILL_KEYS[i])
		if icon.texture != null:
			icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			icon.custom_minimum_size = Vector2(btn_r * 2.0, btn_r * 2.0)
			icon.size = Vector2(btn_r * 2.0, btn_r * 2.0)
			icon.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
			icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
			icon.modulate = COLOR_PALE
			btn.add_child(icon)
		_star_icons.append(icon)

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

	var center := Vector2(640, 330)      # 与技能页一致：居中(640,360)+margin-top:-30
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
	# HTML：.panel 居中(640,360) + margin-top:-52 → 中心 (640,308)；列表 460×440 → (410, 88)
	scroll.position = Vector2(410, 88)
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
	# HTML：.info-block 560 宽，max-height 560；同样上移 -52 → 中心 (640,308) → (360, 28)
	scroll.position = Vector2(360, 28)
	scroll.size = Vector2(560, 560)
	scroll.custom_minimum_size = Vector2(560, 560)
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


func _load_skill_icon(key: String) -> Texture2D:
	var path := SKILL_ICON_DIR + key + ".svg"
	if ResourceLoader.exists(path):
		return load(path) as Texture2D
	push_warning("能力图标未找到：" + path)
	return null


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

	# 按钮状态：顶到上限的按钮图标变琥珀色（玻璃底保持中性，只有图标染色）
	for i in _star_buttons.size():
		var btn: Button = _star_buttons[i]
		var lv: float = float(_skills[SKILL_KEYS[i]])
		var capped := lv >= float(cap)
		btn.modulate = Color.WHITE
		if i < _star_icons.size() and _star_icons[i] != null:
			var icon: TextureRect = _star_icons[i]
			icon.modulate = COLOR_AMBER if capped else COLOR_PALE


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
