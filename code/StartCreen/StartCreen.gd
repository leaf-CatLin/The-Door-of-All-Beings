extends Control

@onready var StartAnimationLoadProgressBar: ProgressBar = $StartAnimationLoadProgressBar
@onready var StartCreenWithTextDom: Label = $StartCreenWithText
@onready var StartCreenProjectDescription: Label = $StartCreenProjectDescription
@onready var StartAnimation: TextureRect = $StartAnimation
@onready var Background: ColorRect = $Background
@onready var User: Control = $User

@onready var next: PackedScene = preload("res://Scenes/start/race.tscn")

signal StartLoadUser()

var z = 0 # 计数器-帧数

## 启动动画资源：TDOB_anim.res（AnimatedTexture）。
## 由离线工具先用 addons/gif-importer 解码 TDOB.gif（70 帧 600x441），
## 再以 ResourceSaver.save(..., FLAG_COMPRESS) 压缩生成（约 3.2 MB）；
## 运行时 load() 零解码、毫秒级完成，替换原先顺序加载 TDOB 目录下 95 张 PNG。
const StartAnimationGifPath = "res://assets/icons/TDOB/TDOB_anim.res"
## 动画展示时长（秒）：TDOB.gif 共 70 帧，帧延迟按原 GIF 计
## （首帧 67cs、主体 6-7cs、尾部 13-27cs，约 15 fps），完整循环约 6.34 s，
## 展示约 12 s ≈ 1.9 个循环，观感与原 95 帧 PNG 连续播放（约 11 s）接近。
const StartAnimationShowSeconds = 12.0

## TDOB 启动动画纹理（加载成功时非空）。
var StartAnimationGif: AnimatedTexture = null

## 启动动画是否已加载完成。
var StartAnimationLoaded = false

func loadStartAnimation() -> void:
	StartAnimationLoadProgressBar.min_value = 0
	StartAnimationLoadProgressBar.max_value = 100
	StartAnimationLoadProgressBar.value = 0
	# 同步加载已压缩的 AnimatedTexture 资源（约 3.2 MB，实测 0.3-0.7 s）。
	# 相比运行时逐帧解码 GIF（实测 40 s+），这是离线预解码的产物，加载画面
	# 期间用户无交互，毫秒级完成不会造成可感知卡顿。
	var gif: AnimatedTexture = load(StartAnimationGifPath)
	if gif == null or gif.frames <= 0:
		push_error("StartCreen: 加载启动动画资源失败: " + StartAnimationGifPath)
	else:
		StartAnimationGif = gif
		StartAnimationLoadProgressBar.value = 100
	StartAnimationLoaded = true

func ChangeStartCreenWithText():
	await get_tree().create_timer(1.0).timeout
	StartCreenWithTextDom.hide()

	StartCreenProjectDescription.show()
	StartCreenProjectDescription.horizontal_alignment = 1
	await get_tree().create_timer(2.0).timeout
	StartCreenProjectDescription.hide()

func RunStartAnimation():
	StartAnimationLoadProgressBar.hide()
	if StartAnimationGif == null:
		# 资源加载失败时跳过动画，直接进入后续流程，避免永久卡在加载画面。
		return
	StartAnimation.texture = StartAnimationGif
	StartAnimation.show()
	await get_tree().create_timer(StartAnimationShowSeconds).timeout
	StartAnimation.hide()

func loadingUser():
	emit_signal("StartLoadUser")

# Called when the node enters the scene tree for the first time.
func _ready() -> void:
	StartCreenProjectDescription.hide()
	loadStartAnimation()
	await ChangeStartCreenWithText()
	# 等动画资源加载完成（加载失败时同样放行）。
	while not StartAnimationLoaded:
		await get_tree().process_frame
	await RunStartAnimation()
	await loadingUser()


# Called every frame. 'delta' is the elapsed time since the previous frame.
func _process(delta: float) -> void:
	z += 1

func gotonexttscn():
	get_tree().change_scene_to_packed(next)