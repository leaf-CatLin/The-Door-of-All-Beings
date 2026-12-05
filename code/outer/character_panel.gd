extends CanvasLayer
## 角色面板（按 E / Esc 展开收起）—— HTML 原型的严格 Godot 移植。
##
## 设计来源：reference/ui/hud_demo.html（浏览器里的交互原型）。
## **v1.7~v1.12：严格按照 HTML 草图实现** —— HTML 草图的样子就是游戏里实际渲染的样子。
## 所有坐标都按 1280×720 设计稿铺；面板**全屏**（v1.13：需求3 要求页面全屏）：
## PanelRoot / StageGlass / Pages / SlotBar 全部锚满 1280×720 逻辑视口。
## v1.13 起：**全部静态 UI 烘焙进 character_panel.tscn**（需求1：页面写到 tscn，GD 只做
## @onready 引用 + 动态数据刷新），脚本不再 _build_* 任何布局。
## v1.15（设置可调 + 退出）：
##   * 画质 / 灵敏度 / 语言三行在 tscn 里烘焙为可调控件（QualityOpt / SensSlider /
##     SensValue / LangOpt），本脚本在 _ready 里填选项、读存档、连信号；
##   * 灵敏度变更实时作用到本局玩家（set_player 注入），画质变更实时作用到当前视口，
##     语言只保存偏好（项目暂无翻译系统）；
##   * 「退出」槽点击弹确认框，确认后真正退出游戏。
##
## 布局（与原型一致）：
##   右上竖排  帮助 / 退出 / 道具 / 任务 / 设置 / 聊天
##   左下横排  好友 / 地图 / 技能点
##   底部      常驻消息发送框 #composer（打开面板时可见）
##   页面      技能(五角星+雷达) / 地图(八边形) / 列表×4 / 帮助 / 设置（居中、直接铺场景）
##
## 键盘：
##   E 展开 / 收起；Esc 同样展开 / 收起（v1.13 需求2，world_base 里已把 Esc 绑到 toggle_panel）；
##   F3 调试面板（在独立顶层 CanvasLayer，永远盖在面板之上）。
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

## 设置存储层（画质 / 灵敏度 / 语言）。
const GameSettings := preload("res://code/outer/game_settings.gd")

## v1.13：卡片不再缩放——全屏铺满（需求3）。保留 DESIGN_SIZE 只用于几何基准。
const DESIGN_SIZE := Vector2(1280, 720)   ## 设计稿基准尺寸（HTML 原型）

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

# ================================================================ 节点（全部烘焙在 tscn）
@onready var _root: Control = $PanelRoot
@onready var _stage_glass: Panel = $PanelRoot/StageGlass
@onready var _slot_bar: Control = $PanelRoot/SlotBar
@onready var _page_root: Control = $PanelRoot/Pages
## 卡片内完整状态条（昵称 + 四条 + LV），见 hud.gd attach_card_status。
@onready var _card_status: HBoxContainer = $PanelRoot/CardStatus

## 设置页可调控件（tscn 烘焙，v1.15）。
@onready var _quality_opt: OptionButton = $PanelRoot/Pages/Page_setting/Scroll/List/Row_quality/HBox/QualityOpt
@onready var _sens_slider: HSlider = $PanelRoot/Pages/Page_setting/Scroll/List/Row_sensitivity/HBox/SensSlider
@onready var _sens_value: Label = $PanelRoot/Pages/Page_setting/Scroll/List/Row_sensitivity/HBox/SensValue
@onready var _lang_opt: OptionButton = $PanelRoot/Pages/Page_setting/Scroll/List/Row_language/HBox/LangOpt

## 本局玩家（world_base 注入，用于实时套灵敏度）。
## 故意不写类型标注：player_fp.gd 上是自定义脚本，静态类型成 Node3D 会报找不到成员。
var _player = null
## 设置控件是否已初始化（防止重复连接信号）。
var _settings_ready := false
var _settings_loading := false   ## 读档回填期间置 true，避免回填触发保存
## 当前设置（读档结果 + 运行期改动），关闭面板 / 退出时写回。
var _settings := {}

var _open := false

## 技能页用到的图形节点（tscn 烘焙；每次刷新只改形状不重建）。
@onready var _radar_now: Polygon2D = $PanelRoot/Pages/PageSkill/RadarNow
@onready var _radar_cap: Polygon2D = $PanelRoot/Pages/PageSkill/RadarCap
## 五个角按钮 + 图标，按 SKILL_KEYS 名字取（Skill_fire/Skill_water/Skill_wood/Skill_metal/Skill_earth）。
var _star_buttons: Array = []
var _star_icons: Array = []

## 页面对照表：key -> Control（builder 时代是 _build_pages 建的，现在直接指 tscn 节点）。
var _page_nodes := {}
## 槽位按钮对照表：key -> Button（tscn 烘焙）。
var _slot_nodes := {}

## 常驻底部消息发送框（tscn 烘焙）。
@onready var _composer: Panel = $PanelRoot/Composer
@onready var _composer_input: Label = $PanelRoot/Composer/Row/Input
var _input_text := ""


func _ready() -> void:
	# 与 HUD 同层（1），不要往上叠——左上角角色状态条（HUD #status）依然可见。
	layer = 1
	# tscn 里烘焙的节点直接收编进对照表（不再 _build_*）。
	_collect_nodes()
	# 建完立刻藏好：不留任何一帧给按钮区 / 页面区露面的机会。
	# v1.13：tscn 为编辑器预览已全部可见，这里显式压掉页面与 Root
	#（set_open(false) 会因幂等保护直接 return，_hide_all_pages 必须手动跑）。
	_hide_all_pages()
	_root.visible = false
	set_open(false)
	# v1.14：整体缩放 60% 并居中（pivot=面板中心；四边距边缘各 20%）。
	# 编辑器预览保持满尺寸（tscn 原样），仅运行时应用缩放。
	if not _root.resized.is_connected(_apply_panel_scale):
		_root.resized.connect(_apply_panel_scale)
	_apply_panel_scale()
	# v1.15：设置页控件初始化（填选项、读存档、连信号）。
	_init_settings_ui()


## v1.14：把面板整体缩小到 60%（宽/高各 0.6），并以面板中心为轴心居中。
## 面板本身铺满 1280×720 的全屏（anchors_preset 15），缩放后四周自然各留 20% 边距；
## tscn 内元素坐标绝对值不变（不动手动调过的图标位置），只做整体变换。
const PANEL_SCALE := 0.6

func _apply_panel_scale() -> void:
	var size := _root.size
	if size.x <= 0.0 or size.y <= 0.0:
		return
	_root.pivot_offset = size * 0.5
	_root.scale = Vector2.ONE * PANEL_SCALE


## 把 tscn 里烘焙的按钮 / 页面 / 星角收编进对照表。
func _collect_nodes() -> void:
	# 槽位（右上 6 + 左下 3）
	for child in _slot_bar.get_children():
		if child is Button:
			var key := String(child.name).trim_prefix("Slot_")
			_slot_nodes[key] = child
			if not child.pressed.is_connected(_on_slot_pressed.bind(key)):
				child.pressed.connect(_on_slot_pressed.bind(key))
	# 页面（PageSkill / PageMap 是大写，收编时统一转小写 key：skill / map / friends / ...）
	for page in _page_root.get_children():
		if page is Control and String(page.name).begins_with("Page"):
			var key := String(page.name).trim_prefix("Page_").to_lower()
			_page_nodes[key] = page
	# 技能页五个角按钮 + 图标（按名字取，保证与 SKILL_KEYS 顺序一致）
	for i in SKILL_KEYS.size():
		var key: String = SKILL_KEYS[i]
		var btn := _root.get_node_or_null("Pages/PageSkill/Skill_" + key)
		if btn is Button:
			_star_buttons.append(btn)
			if not btn.pressed.is_connected(_on_skill_pressed.bind(i)):
				btn.pressed.connect(_on_skill_pressed.bind(i))
			_star_icons.append(btn.get_node_or_null("Icon") as TextureRect)
		else:
			push_warning("技能按钮未烘焙：" + key)


# ================================================================ 对外接口

## 把本局玩家注入设置页（world_base 在 _ready 后调用）。
## 用于灵敏度实时作用；读档回填需要先于它拿到玩家，所以是 setter 而不是构造参数。
func set_player(player) -> void:
	_player = player
	if not _settings_ready:
		_init_settings_ui()
	_apply_sensitivity_preview()


## v1.15：设置页控件初始化——填选项、读存档、回填控件、连信号。
## 可能在 _ready 或 set_player 时触发（控件在 tscn 里烘焙好，先到先做）。
## _settings_ready 在**末尾**才置位：若某帧控件还没就绪（@onready 未解析，
## 例如 add_child 未同步触发 _ready 的极端时序），本次跳过，下次调用会重试，
## 不会出现「初始化跳过一次就永久空白」。
func _init_settings_ui() -> void:
	if _settings_ready:
		return
	_settings = GameSettings.load_dict()

	# 画质下拉（clear 幂等：重复进入时先清掉旧选项再填）
	if _quality_opt != null:
		_quality_opt.clear()
		for i in GameSettings.QUALITY_KEYS.size():
			_quality_opt.add_item(GameSettings.QUALITY_NAMES[i])
		_quality_opt.select(GameSettings.QUALITY_KEYS.find(_settings.get("quality")))
		_quality_opt.item_selected.connect(_on_quality_changed)
		_quality_opt.focus_mode = Control.FOCUS_NONE

	# 灵敏度滑条 + 数值标签
	if _sens_slider != null:
		_sens_slider.min_value = GameSettings.SENS_SCALE_MIN
		_sens_slider.max_value = GameSettings.SENS_SCALE_MAX
		_sens_slider.step = 0.05
		_settings_loading = true
		_sens_slider.value = float(_settings.get("sens_scale", 1.0))
		_settings_loading = false
		_sens_slider.value_changed.connect(_on_sens_changed)
		_sens_slider.focus_mode = Control.FOCUS_NONE
		if _sens_value != null:
			_sens_value.text = "%0.2f×" % float(_settings.get("sens_scale", 1.0))

	# 语言下拉（仅保存偏好，暂无翻译系统）
	if _lang_opt != null:
		for i in GameSettings.LANGUAGE_KEYS.size():
			_lang_opt.add_item(GameSettings.LANGUAGE_NAMES[i])
		_lang_opt.select(GameSettings.LANGUAGE_KEYS.find(_settings.get("language")))
		_lang_opt.item_selected.connect(_on_lang_changed)
		_lang_opt.focus_mode = Control.FOCUS_NONE

	# 回填完后把存档里的画质真正套到视口（不触发 _on_quality_changed，避免重复写档）。
	_apply_quality()
	# 根部信号 / 控件全部就绪才置位（见函数头注释）。
	if _quality_opt != null and _sens_slider != null and _sens_value != null and _lang_opt != null:
		_settings_ready = true


func _on_quality_changed(index: int) -> void:
	if index < 0 or index >= GameSettings.QUALITY_KEYS.size():
		return
	_settings["quality"] = GameSettings.QUALITY_KEYS[index]
	_apply_quality()
	_save_settings()


func _on_sens_changed(value: float) -> void:
	_settings["sens_scale"] = value
	if _sens_value != null:
		_sens_value.text = "%0.2f×" % value
	if not _settings_loading:
		_apply_sensitivity_preview()
		_save_settings()


func _on_lang_changed(index: int) -> void:
	if index < 0 or index >= GameSettings.LANGUAGE_KEYS.size():
		return
	_settings["language"] = GameSettings.LANGUAGE_KEYS[index]
	_save_settings()


## 把当前画质套到所在视口（3D 部分；UI 走 canvas_items 拉伸不受影响）。
func _apply_quality() -> void:
	var viewport := get_viewport()
	if viewport != null and GameSettings.QUALITY_KEYS.has(str(_settings.get("quality"))):
		GameSettings.apply_quality(viewport, str(_settings.get("quality")))


## 把当前灵敏度套到本局玩家（player_fp.mouse_sensitivity = 基准 × 倍率）。
func _apply_sensitivity_preview() -> void:
	if _player == null or not ("mouse_sensitivity" in _player):
		return
	var scale: float = float(_settings.get("sens_scale", 1.0))
	_player.mouse_sensitivity = GameSettings.SENS_BASE * scale


func _save_settings() -> void:
	GameSettings.save_dict(_settings)


# ================================================================ 退出确认

## 确认框字体：与面板一致的中文字体（微软雅黑系），避免默认字体中文方块。
func _dialog_ui_font() -> Font:
	var font := SystemFont.new()
	font.font_names = PackedStringArray([
		"Microsoft YaHei UI", "Microsoft YaHei", "PingFang SC",
		"Noto Sans CJK SC", "Noto Sans SC", "sans-serif",
	])
	return font


## 确认框面板底：复刻 tscn 里 glass_stage 的暗绿玻璃 + 圆角 16，加足不透明度保证可读。
func _dialog_glass_style() -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.039, 0.071, 0.055, 0.94)
	style.border_color = Color(1, 1, 1, 0.2)
	style.set_border_width_all(1)
	style.set_corner_radius_all(16)
	style.shadow_color = Color(0, 0, 0, 0.5)
	style.shadow_size = 24
	style.shadow_offset = Vector2(0, 8)
	return style


## 确认框按钮：lit=true 是「退出」（淡黄点亮，同槽位点亮语言），false 是「取消」（玻璃底）。
func _dialog_button_style(lit: bool, hover: bool = false) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	if lit:
		style.bg_color = Color(0.984, 0.953, 0.608, 0.16) if not hover else Color(0.984, 0.953, 0.608, 0.28)
		style.border_color = COLOR_PALE
		style.set_border_width_all(2)
		style.shadow_color = Color(0.984, 0.953, 0.608, 0.42)
		style.shadow_size = 10
	else:
		style.bg_color = GLASS if not hover else GLASS_STRONG
		style.border_color = LINE_SOFT if not hover else LINE
		style.set_border_width_all(1)
	style.set_corner_radius_all(17)
	style.shadow_color = Color(0, 0, 0, 0.26)
	style.shadow_size = 12
	style.shadow_offset = Vector2(0, 4)
	style.content_margin_left = 26
	style.content_margin_right = 26
	style.content_margin_top = 9
	style.content_margin_bottom = 9
	return style


## 确认框整体主题：标题栏淡黄（Window 主题项）+ 面板玻璃 + 中文 Label/Button 字体。
func _dialog_theme() -> Theme:
	var theme := Theme.new()
	var font := _dialog_ui_font()
	# 标题栏（嵌入窗口会按这些主题项绘制）
	theme.set_color("title_color", "Window", COLOR_PALE)
	theme.set_color("title_outline_modulate", "Window", Color(0, 0, 0, 0.6))
	theme.set_constant("title_outline_size", "Window", 2)
	theme.set_font("title_font", "Window", font)
	theme.set_font_size("title_font_size", "Window", 14)
	theme.set_constant("title_height", "Window", 38)
	theme.set_stylebox("embedded_border", "Window", _dialog_glass_style())
	# 面板与正文
	theme.set_stylebox("panel", "AcceptDialog", _dialog_glass_style())
	theme.set_font("font", "Label", font)
	theme.set_font_size("font_size", "Label", 14)
	theme.set_color("font_color", "Label", Color(0.933, 0.965, 0.886, 0.95))
	# 按钮基础（个别按钮再单独 override 点亮 / 玻璃）
	theme.set_font("font", "Button", font)
	theme.set_font_size("font_size", "Button", 13)
	return theme


## 「退出」槽点击：弹确认框，确认后真正退出游戏（/ 返回系统）。
func _confirm_exit() -> void:
	var dialog := ConfirmationDialog.new()
	dialog.title = "退出游戏"
	dialog.dialog_text = "确定要退出游戏吗？\n未保存的进度将丢失。"
	dialog.ok_button_text = "退出"
	dialog.cancel_button_text = "取消"
	dialog.min_size = Vector2i(440, 200)
	dialog.theme = _dialog_theme()
	add_child(dialog)
	# 退出 = 淡黄点亮（同槽位点亮），取消 = 玻璃底；hover 各自加深。
	var ok_btn: Button = dialog.get_ok_button()
	var cancel_btn: Button = dialog.get_cancel_button()
	if ok_btn != null:
		ok_btn.add_theme_stylebox_override("normal", _dialog_button_style(true))
		ok_btn.add_theme_stylebox_override("hover", _dialog_button_style(true, true))
		ok_btn.add_theme_stylebox_override("pressed", _dialog_button_style(true))
		ok_btn.add_theme_stylebox_override("focus", _dialog_button_style(true))
		ok_btn.add_theme_color_override("font_color", COLOR_PALE)
		ok_btn.add_theme_color_override("font_hover_color", COLOR_PALE)
		ok_btn.add_theme_color_override("font_pressed_color", COLOR_PALE)
		ok_btn.add_theme_color_override("font_focus_color", COLOR_PALE)
	if cancel_btn != null:
		cancel_btn.add_theme_stylebox_override("normal", _dialog_button_style(false))
		cancel_btn.add_theme_stylebox_override("hover", _dialog_button_style(false, true))
		cancel_btn.add_theme_stylebox_override("pressed", _dialog_button_style(false))
		cancel_btn.add_theme_stylebox_override("focus", _dialog_button_style(false))
		cancel_btn.add_theme_color_override("font_color", Color(0.933, 0.965, 0.886, 0.88))
		cancel_btn.add_theme_color_override("font_hover_color", Color(0.933, 0.965, 0.886, 1.0))
		cancel_btn.add_theme_color_override("font_pressed_color", Color(0.933, 0.965, 0.886, 0.88))
		cancel_btn.add_theme_color_override("font_focus_color", Color(0.933, 0.965, 0.886, 1.0))
	var result := {"done": false, "ok": false}
	dialog.confirmed.connect(func():
		result["done"] = true
		result["ok"] = true
	)
	dialog.canceled.connect(func():
		result["done"] = true
		result["ok"] = false
	)
	dialog.close_requested.connect(func():
		if not bool(result["done"]):
			result["done"] = true
			result["ok"] = false
	)
	dialog.popup_centered()
	while not bool(result["done"]):
		await get_tree().process_frame
	# 确认框关闭后，先恢复鼠标捕获 / 收起面板，再真正退出，避免黑屏卡死在捕获态。
	if is_instance_valid(dialog):
		dialog.queue_free()
	if bool(result["ok"]):
		_save_settings()
		get_tree().quit()

## 展开 / 收起面板。E / Esc 由 world_base 转发过来。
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
## v1.13：状态条已烘焙进 tscn（CardStatus），attach_card_status 只填引用。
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


# ================================================================ 动态样式（静态底版在 tscn）

## 槽位点亮 / hover 的样式（未亮时的玻璃底已在 tscn 烘焙为 slot_style，
## 这里只生成点亮态：淡黄底 + 淡黄边框 + 光晕；hover 态在点亮底上再加亮）。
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
	style.content_margin_left = 0
	style.content_margin_right = 0
	style.content_margin_top = 0
	style.content_margin_bottom = 0
	return style


## 圆形按钮（技能角 / 地图节点）的样式。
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


# ---------------------------------------------------------------- 列表行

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


# ================================================================ 交互

func _on_slot_pressed(page_key: String) -> void:
	# 「退出」没有页面：弹确认框，确认后真正退出（v1.15）
	if page_key == "exit":
		_hide_all_pages()
		_current_page = ""
		_highlight_only("exit")
		_current_slot = "exit"
		_confirm_exit()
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

	# 几何参数在烘焙进 tscn 时存进 meta，这里取回来，保证与图形严格对齐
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


func _load_skill_icon(key: String) -> Texture2D:
	var path := SKILL_ICON_DIR + key + ".svg"
	if ResourceLoader.exists(path):
		return load(path) as Texture2D
	push_warning("能力图标未找到：" + path)
	return null