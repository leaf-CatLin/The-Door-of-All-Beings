extends RefCounted
## 游戏设置（画质 / 鼠标灵敏度 / 语言）的本地存储层。
## 只负责读写 user://settings.cfg 与「如何把画质应用到一个视口」，
## 不持有任何 UI 引用；界面的读写由 character_panel.gd 负责，
## 进场应用由 world_base.gd 负责。
##
## 存储格式（ConfigFile，明文、可手改）：
##   [general]
##   quality = high            # low / medium / high
##   sens_scale = 1.0          # 灵敏度倍率（0.5 ~ 3.0，1.0 = player_fp 默认值）
##   language = zh             # zh / en（当前仅保存偏好，界面暂不翻译）

const SETTINGS_PATH := "user://settings.cfg"

const QUALITY_LOW := "low"
const QUALITY_MEDIUM := "medium"
const QUALITY_HIGH := "high"
const QUALITY_KEYS := [QUALITY_LOW, QUALITY_MEDIUM, QUALITY_HIGH]
## 画质下拉的显示名（与 QUALITY_KEYS 同序；未接入翻译系统，先写中文）。
const QUALITY_NAMES := ["低", "中", "高"]

## 灵敏度基准：player_fp.gd 的 mouse_sensitivity 默认值（1.0× = 原手感）。
const SENS_BASE := 0.0022
const SENS_SCALE_MIN := 0.5
const SENS_SCALE_MAX := 3.0

const LANGUAGE_ZH := "zh"
const LANGUAGE_EN := "en"
const LANGUAGE_KEYS := [LANGUAGE_ZH, LANGUAGE_EN]
## 语言下拉的显示名（与 LANGUAGE_KEYS 同序）。
const LANGUAGE_NAMES := ["简体中文", "English"]


## 读取设置；文件缺失 / 解析失败时返回全默认值兜底。
static func load_dict() -> Dictionary:
	var cfg := ConfigFile.new()
	if cfg.load(SETTINGS_PATH) != OK:
		return _defaults()
	var quality := str(cfg.get_value("general", "quality", QUALITY_HIGH))
	if not QUALITY_KEYS.has(quality):
		quality = QUALITY_HIGH
	var language := str(cfg.get_value("general", "language", LANGUAGE_ZH))
	if not LANGUAGE_KEYS.has(language):
		language = LANGUAGE_ZH
	return {
		"quality": quality,
		"sens_scale": clampf(
			float(cfg.get_value("general", "sens_scale", 1.0)),
			SENS_SCALE_MIN, SENS_SCALE_MAX),
		"language": language,
	}


static func _defaults() -> Dictionary:
	return {
		"quality": QUALITY_HIGH,
		"sens_scale": 1.0,
		"language": LANGUAGE_ZH,
	}


## 写回设置（全量覆盖 [general] 段）。
static func save_dict(values: Dictionary) -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("general", "quality", str(values.get("quality", QUALITY_HIGH)))
	cfg.set_value("general", "sens_scale", float(values.get("sens_scale", 1.0)))
	cfg.set_value("general", "language", str(values.get("language", LANGUAGE_ZH)))
	cfg.save(SETTINGS_PATH)


## 把画质档位套到一个视口上：3D 渲染缩放 + MSAA（UI 走 canvas_items 拉伸不受影响）。
static func apply_quality(viewport: Viewport, quality: String) -> void:
	if viewport == null:
		return
	var scale := 1.0
	var msaa := Viewport.MSAA_4X
	match quality:
		QUALITY_LOW:
			scale = 0.7
			msaa = Viewport.MSAA_DISABLED
		QUALITY_MEDIUM:
			scale = 1.0
			msaa = Viewport.MSAA_2X
		_:
			scale = 1.0
			msaa = Viewport.MSAA_4X
	viewport.scaling_3d_scale = scale
	viewport.msaa_3d = msaa