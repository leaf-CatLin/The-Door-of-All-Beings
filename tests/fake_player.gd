extends Node3D
## 测试替身：模拟 player_fp.gd 的导出属性与方法（供 headless 冒烟脚本注入）。
## v4.2 扩展：set_input_locked（聊天 / 断线覆盖的输入锁）与 world_base / net_sync
## 冒烟会读的 spectating / frozen 与坐标方法。

var mouse_sensitivity: float = 0.0022
var spectating := false
var frozen := false
## 聊天面板 / 断线覆盖层打开时由 world_base 置 true（本地 UI 锁）。
var input_locked := false


func set_input_locked(value: bool) -> void:
	input_locked = value


func set_frozen(value: bool) -> void:
	frozen = value


func set_spectator(value: bool) -> void:
	spectating = value


func get_horizontal_speed() -> float:
	return 0.0


func get_yaw_degrees() -> float:
	return 0.0


func head_world_position() -> Vector3:
	## §11.1：报告头部中心 = 脚底 + 1.65m。
	return global_position + Vector3(0.0, 1.65, 0.0)


func teleport_to(point: Vector3) -> void:
	global_position = point


func teleport_to_point(point: Vector3, yaw: float) -> void:
	global_position = point


func teleport_head_to(head: Vector3, yaw: float) -> void:
	global_position = head - Vector3(0.0, 1.65, 0.0)