extends CanvasLayer
## 平视显示：穿界白光（由远及近的擦除）、按 H 显示的按键说明、按 F3 显示的调试面板。
## 全部节点的 mouse_filter 都是 IGNORE，绝不抢鼠标事件（否则鼠标视角会被面板吃掉）。
##
## 默认状态是一块干净的画面，没有任何常驻文字：
##   F3 —— 显示 / 隐藏调试面板（独立顶层 CanvasLayer，永远压在 E 角色面板之上；
##         内容：帧率、延迟、速度、坐标、朝向 + 生命 / 灵力 / 等级等原始数值）
##   H  —— 显示 / 隐藏顶部按键说明
##
## v1.13：**全部常驻 UI 烘焙进 hud.tscn**（需求1：页面写到 tscn，GD 只做引用与数据刷新）。
##   LifeRoot —— 左上状态条（昵称 + 四条 + LV）、红名徽标、濒死/旁观大字、战斗提示；
##   DebugLayer —— F3 调试面板；Flash / Wipe —— 白闪与穿界过场。
## 脚本不再 _build_* 任何布局，只 @onready 引用 + 按数据刷新。
##
## 这层上有两块白：
##   Flash —— 传统的整体白闪（现在是按 R 复位时闪一下）；
##   Wipe  —— 穿界过场：用 white_wipe.gdshader 让白色从画面中心向四周铺开。

## 本地账号（离线兜底昵称）：进世界后由 world_base 喂服务端 user_name 覆盖。
const AccountStore = preload("res://code/StartCreen/account_store.gd")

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

## v1.13：LifeRoot 全套烘焙在 hud.tscn（见 hud.gd 顶部注释）。
@onready var _life_root: Control = $LifeRoot
## 屏幕左上 #status 横排容器（昵称 + 四条 + LV，HTML 原样），面板开时隐藏。
@onready var _life_panel: HBoxContainer = $LifeRoot/Status
@onready var _nickname_label: Label = $LifeRoot/Status/BarsPad/Bars/Nickname
@onready var _digits_row: HBoxContainer = $LifeRoot/Status/BarsPad/Bars/Level/Digits
@onready var _red_label: Label = $LifeRoot/Status/BarsPad/Bars/RedName
@onready var _death_label: Label = $LifeRoot/DeathLabel
@onready var _toast_label: Label = $LifeRoot/CombatToast

## v4.2 世界聊天面板（hud.tscn 烘焙）：左下角聊天窗 + 输入框。
@onready var _chat_panel: Control = $ChatPanel
@onready var _chat_log: RichTextLabel = $ChatPanel/ChatBox/VBox/Scroll/Log
@onready var _chat_input: LineEdit = $ChatPanel/ChatBox/VBox/InputRow/Input
@onready var _chat_send: Button = $ChatPanel/ChatBox/VBox/InputRow/Send
## 断线全屏覆盖层（需求2：连不上禁止游玩，等手动重连 / 退出）。
@onready var _disconnect_overlay: Control = $DisconnectOverlay
@onready var _disconnect_retry: Button = $DisconnectOverlay/Center/RetryRow/Retry
@onready var _disconnect_quit: Button = $DisconnectOverlay/Center/RetryRow/Quit

## 聊天消息上限（与服务端/GameApi 的 200 条缓存对齐，窗口内只展示最近这些）。
const CHAT_MAX_ROWS := 200
## 聊天面板是否打开。
var chat_open := false
## 断线覆盖层是否显示。
var disconnect_overlay_visible := false

## 聊天面板开合变化（world_base 据此锁玩家 / 切鼠标捕获）。
signal chat_visibility_changed(open: bool)
## 用户要发送一条聊天（world_base 接去 net_sync.send_chat）。
signal chat_send_requested(text: String)
## 覆盖层「重新连接」被点了（world_base 接去 net_sync.retry_connection）。
signal disconnect_retry_requested

var _flash_tween: Tween
var _wipe_material: ShaderMaterial
## 按键说明的正文与显隐开关分开存：H 只切开关，不会把文本丢掉。
var _hint_text := ""
var _hint_shown := false

## 常驻状态栏：严格复刻 HTML #status（HTML 里它位于 #stage 卡内、随卡缩放）。
## Godot 屏上 **同一时刻只有一处** #status：
##   * E 面板关：屏幕左上条显示（昵称 + 四条 + LV，hud.tscn 烘焙）；
##   * E 面板开：屏幕左上条隐藏，卡内完整 #status（character_panel.tscn 里烘焙的
##     CardStatus，由 attach_card_status 接线）接管显示，数值同源（都走 set_life）。
var _ui_open := false             ## E 面板是否打开（开 → 左上条隐藏、卡内条接管）
var _bar_stamina: Dictionary      ## {root, fill, width} —— 体力（烘焙节点接线）
var _bar_mana: Dictionary         ## 技能蓝
var _bar_hp: Dictionary           ## 血量
var _bar_spirit: Dictionary       ## 灵力（升级进度）
var _toast_tween: Tween

## 数字图标的缓存：key = "0".."9" -> Texture2D
const NUM_DIR := "res://assets/icons/nums/"
static var _num_cache: Dictionary = {}

## 卡片内完整状态条（昵称 + 四条 + LV）：tscn 烘焙于 character_panel.tscn 的
## PanelRoot/CardStatus，由 world_base 装配面板后调用 attach_card_status() 接线。
## 数据与左上精简条同源（set_life 一起刷）。
var _card_stamina: Dictionary = {}
var _card_mana: Dictionary = {}
var _card_hp: Dictionary = {}
var _card_spirit: Dictionary = {}
var _card_digits: HBoxContainer
var _last_life: Dictionary = {}    ## 最近一次 set_life 参数缓存，attach_card_status 时重放，保证两处条瞬间同源
## 卡内状态条的昵称标签（面板开时接管显示，数据同一份）。
var _card_nickname_label: Label

## 当前昵称（左上条与卡内状态条共用同一份；set_user_name 幂等更新）。
var _nickname := ""

## v4.2 聊天数据源：最近 CHAT_MAX_ROWS 条消息行（结构同 messages 响应）。
var _chat_rows: Array = []


func _ready() -> void:
	_flash.color = Color(1.0, 1.0, 1.0, 0.0)
	_wipe_material = _wipe.material as ShaderMaterial
	set_wipe_progress(0.0)
	set_wipe_fade(0.0)
	# 开场什么都不显示：调试面板与按键说明都先藏起来。
	_info_panel.visible = false
	_hint_shown = false
	_apply_hint()
	# v1.13（tscn 全烘焙后）：tscn 里为编辑器预览把标签都设为可见+占位文本，
	# 运行时首帧必须压掉数据驱动的标签，否则会闪一帧占位字。
	if _toast_label != null:
		_toast_label.visible = false
	if _red_label != null:
		_red_label.visible = false
	if _death_label != null:
		_death_label.visible = false
	# 昵称同理（无账号时 set_user_name 会因同名幂等 return，需要这里先压掉）。
	if _nickname_label != null:
		_nickname_label.visible = false
	# v1.13：LifeRoot 已烘焙在 hud.tscn，这里只把四条状态条的引用收编成 {root, fill, width}。
	_collect_life_bars()
	# 左上角精简条首帧先藏起来：等第一次 set_life 再露面（HTML #status 在面板关时显示）。
	_life_panel.visible = false
	# v1.7：首帧就用 HTML 原型的 DEFAULTS 显示角色信息（离线 / 未连服务器也能看到），
	# 等服务端 state 来了再由 world_base 覆盖成真实数值。
	_set_life_defaults()
	# v1.12：昵称先用本地账号兜底（进世界后 world_base 每 0.1s 喂服务端 user_name 覆盖）。
	var account := AccountStore.read_account()
	if not account.is_empty():
		set_user_name(str(account.get("UserName", "")))
	# v4.2：v1.13 的「tscn 编辑器预览占位」同样适用于聊天面板与断线覆盖层，
	# 运行时首帧必须关掉，否则会闪一帧空面板 / 覆盖层。
	if _chat_panel != null:
		_chat_panel.visible = false
	if _disconnect_overlay != null:
		_disconnect_overlay.visible = false
	if _chat_send != null:
		_chat_send.pressed.connect(_on_chat_send_pressed)
	if _chat_input != null:
		_chat_input.text_submitted.connect(_on_chat_text_submitted)
	if _disconnect_retry != null:
		_disconnect_retry.pressed.connect(_on_disconnect_retry_pressed)
	if _disconnect_quit != null:
		_disconnect_quit.pressed.connect(_on_disconnect_quit_pressed)


## 把 tscn 烘焙的 4 条状态条接成 {root, fill, width} 字典（_set_bar_ratio 用）。
func _collect_life_bars() -> void:
	_bar_stamina = _bar_ref($LifeRoot/Status/BarsPad/Bars/Stamina)
	_bar_mana = _bar_ref($LifeRoot/Status/BarsPad/Bars/Mana)
	_bar_hp = _bar_ref($LifeRoot/Status/BarsPad/Bars/Hp)
	_bar_spirit = _bar_ref($LifeRoot/Status/BarsPad/Bars/Spirit)


## 由烘焙的 track Panel 生成 {root, fill, width}。
func _bar_ref(track: Panel) -> Dictionary:
	var w := track.custom_minimum_size.x
	if w <= 0.0:
		w = track.size.x
	return {"root": track, "fill": track.get_node_or_null("Fill"), "width": w}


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


## HTML #status 的唯一性是关键：它只存在于 #stage 卡内（带昵称与四条、随卡缩放）。
## Godot 面板开 → 屏幕左上条隐藏，卡内完整 #status（attach_card_status）接管；
## 面板关 → 卡消失，屏幕左上条显示（等效 HTML #status 的视觉）。
## 任何时刻**只显示一处** #status，避免两处状态条重复。
func set_panel_open(open_now: bool) -> void:
	_ui_open = open_now
	if _life_panel != null:
		_life_panel.visible = not open_now


## v1.8/v1.13：把卡片内完整状态条接到面板内容根上（world_base 装配好面板后调用一次）。
## v1.13 起 CardStatus 已在 character_panel.tscn 里烘焙（PanelRoot/CardStatus/...），
## 这里不再构建节点，只把烘焙的条接进 _card_* 引用并重放最近一次数据。
## 左上角精简条（昵称 + 四条 + LV）与卡片内完整条（昵称 + 四条 + LV）共用
## set_life / set_user_name 的数据源，避免两处数值不同步。
func attach_card_status(host: Control) -> void:
	if host == null:
		return
	var status := host.get_node_or_null("CardStatus") as HBoxContainer
	if status == null:
		push_warning("面板未烘焙 CardStatus，卡内状态条不可用")
		return
	var bars := status.get_node_or_null("BarsPad/Bars") as VBoxContainer
	if bars == null:
		return
	_card_nickname_label = bars.get_node_or_null("CardNickname") as Label
	if _card_nickname_label != null:
		_card_nickname_label.text = _nickname
		_card_nickname_label.visible = _nickname != ""
	_card_stamina = _bar_ref(bars.get_node("Stamina"))
	_card_mana = _bar_ref(bars.get_node("Mana"))
	_card_hp = _bar_ref(bars.get_node("Hp"))
	_card_spirit = _bar_ref(bars.get_node("Spirit"))
	_card_digits = bars.get_node_or_null("Level/Digits") as HBoxContainer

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


# ---------------------------------------------------------------- 世界聊天（v4.2）

## 开关聊天面板。world_base 通过 chat_visibility_changed 锁玩家 / 切鼠标捕获。
func toggle_chat() -> void:
	if _chat_panel == null:
		return
	set_chat_open(not chat_open)


## 直接设置聊天面板开合。打开时清空输入框（不残留上一条半输入的草稿）。
func set_chat_open(open: bool) -> void:
	if _chat_panel == null or chat_open == open:
		return
	chat_open = open
	_chat_panel.visible = open
	if open:
		if _chat_input != null:
			_chat_input.clear()
			_chat_input.grab_focus()
	else:
		if _chat_input != null:
			_chat_input.release_focus()
	chat_visibility_changed.emit(open)


## 聊天面板是否打开（world_base 判断「要不要锁玩家」时读它）。
func is_chat_open() -> bool:
	return chat_open


## 把一批新消息追加进聊天列表（net_sync.chat_updated → world_base → 这里）。
## 行结构与 messages 响应一致：{id, sender_name, body}。
## 内部维持一份纯数据 _chat_rows（上限 CHAT_MAX_ROWS），每次变更后整段重绘
## RichTextLabel —— 聊天 1Hz 才来一批，全量重绘的代价可忽略，且永远不越界。
func chat_append_messages(rows: Array) -> void:
	if rows.is_empty():
		return
	_chat_rows.append_array(rows)
	_chat_trim_rows()
	_rerender_chat()


## 清空并重填聊天全部历史（world_base 在面板打开时补拉一次历史用）。
## 打开面板瞬间先清空，再把 fetch_chat 拉到的全量重放，避免重复。
func chat_set_history(rows: Array) -> void:
	_chat_rows = rows.duplicate()
	_chat_trim_rows()
	_rerender_chat()


## 行数上限：只留最近 CHAT_MAX_ROWS 条（与服务端单批上限同一量级，窗口够用）。
func _chat_trim_rows() -> void:
	if _chat_rows.size() > CHAT_MAX_ROWS:
		_chat_rows = _chat_rows.slice(_chat_rows.size() - CHAT_MAX_ROWS)


## 把 _chat_rows 整段重绘进 RichTextLabel（bbcode：[color] 高亮名字，正文原样）。
func _rerender_chat() -> void:
	if _chat_log == null:
		return
	_chat_log.clear()
	for row in _chat_rows:
		if typeof(row) != TYPE_DICTIONARY:
			continue
		var name := str(row.get("sender_name", "")).strip_edges()
		if name == "":
			name = str(row.get("sender_id", "?"))
		var body := str(row.get("body", "")).strip_edges()
		_chat_log.append_text(
			"[color=#e8b84b]%s[/color]  %s\n" % [_tag_text(name), _tag_text(body)]
		)


## 发送按钮被点：把输入框内容交给 world_base（chat_send_requested → net_sync.send_chat）。
## 输入框原文进 net_sync 前不 trim，服务端会裁；这里只判断非空。
func _on_chat_send_pressed() -> void:
	if _chat_input == null:
		return
	var text := _chat_input.text
	if text.strip_edges() == "":
		return
	chat_send_requested.emit(text)
	_chat_input.clear()
	_chat_input.grab_focus()


## 输入框回车（text_submitted 就是回车）：与发送按钮同一路径。
func _on_chat_text_submitted(text: String) -> void:
	if text.strip_edges() == "":
		return
	chat_send_requested.emit(text)
	if _chat_input != null:
		_chat_input.clear()


## 把用户输入里可能被当 bbcode 的字符转义掉（[ ]），防止玩家消息变样式。
## 不能链式 replace：`[`→`[lb]` 生成的 `]` 会再被 `]`→`[rb]` 二次命中（`a[lb]1]b`
## 变成 `a[lb[rb]1[rb]b`）。用控制字符做两段占位，一轮替换互不干扰。
## 不用 String 转义字面量（GDScript 4 无 \xNN），用 char() 造码点。
static func _tag_text(s: String) -> String:
	var esc_l := char(1)
	var esc_r := char(2)
	var out := str(s).replace("[", esc_l).replace("]", esc_r)
	return out.replace(esc_l, "[lb]").replace(esc_r, "[rb]")


# ---------------------------------------------------------------- 断线覆盖层（v4.2）

## 断线重连窗口耗尽：弹全屏覆盖层，**禁止继续游玩**（需求2：不允许单机降级）。
## 由 world_base 收到 net_sync.connection_lost 后调用。
func show_disconnect_overlay() -> void:
	if _disconnect_overlay == null or disconnect_overlay_visible:
		return
	disconnect_overlay_visible = true
	_disconnect_overlay.visible = true
	# 键盘输入全部由覆盖层的「重新连接 / 退出游戏」按钮决定，这里不抢焦点。


## 重连成功：收回覆盖层。由 world_base 收到 net_sync.connection_restored 后调用。
func hide_disconnect_overlay() -> void:
	if _disconnect_overlay == null or not disconnect_overlay_visible:
		return
	disconnect_overlay_visible = false
	_disconnect_overlay.visible = false


func _on_disconnect_retry_pressed() -> void:
	disconnect_retry_requested.emit()


func _on_disconnect_quit_pressed() -> void:
	get_tree().quit()


## 覆盖层是否显示（world_base 判断「要不要锁玩家」时读它，锁 + 覆盖一起上）。
func is_disconnect_overlay_visible() -> bool:
	return disconnect_overlay_visible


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


## 聊天面板打开时整屏铺着一层半透明遮罩（+ LineEdit 锁住键盘焦点），
## 这时候 Esc 应该关聊天，而不是去开角色面板 / 触发其它快捷键。
## 用 _input（GUI 之前）抢先吃掉，避免 LineEdit 聚焦后 Esc 只释放焦点不关面板。
func _input(event: InputEvent) -> void:
	if not chat_open or _chat_panel == null or not _chat_panel.visible:
		return
	if event is InputEventKey and event.pressed and not event.echo:
		var key := event as InputEventKey
		if key.physical_keycode == KEY_ESCAPE:
			set_chat_open(false)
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