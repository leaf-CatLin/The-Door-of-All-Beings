extends Node3D
## 门内世界地形：**分块流式加载**（v2）。
##
## 为什么重写
## ----------
## 旧版一次性把 91MB / 100 万顶点的整块 mesh 塞进场景：进场慢、显存吃满，
## 同屏 100 万面在核显上只有 50fps，而玩家实际只能看到 5km。
## 现在改成：离线把地形切成 256 个 64×64 格的小块（见 `_tools/prepare_terrain.py`，
## 预处理产物仅 3.9MB），运行时只加载玩家 **5km** 范围内的块，进出边界时增删。
##
## 尺度（重要，改之前先读）
## ------------------------
## 原始 OBJ 是「1000×1000 格点、每格 0.2002 单位」的规整网格，代表 **30m/格** 的真实地形，
## 也就是约 **30km × 30km**。因此：
##   * 水平：1 OBJ 单位 = 149.9 m  → 地图边长 ≈ 30km
##   * 垂直：1 OBJ 单位 = 30.5 m   → 最高峰 ≈ 3000m
## 垂直**故意不是**等比（等比会让峰高 14763m，且 1000 格只有 99 格高差，
## 垂直压缩是地形可视化的行业惯例）。两个系数都在 `map_meta.json` 里，可运行时覆盖。
##
## 坐标约定
## --------
## 本节点自身缩放恒为 1（不再用旧版的 `world_scale=2` 硬撑）；
## 换算一律走 `_cell_world_size()` / `vertical_scale`。
## 碰撞用 HeightMapShape3D，**map_data 必须是 z-major**（`idx = j*w + i`）——
## 旧版按 x-major 打包，在这张方图上等价于把碰撞沿对角线转置（已修）。
##
## 层级（每个 chunk 两个节点）
## --------------------------
##   Chunk_<cx>_<cz>      MeshInstance3D  视觉，局部坐标 = 格索引 × 1 单位，靠 scale 拉到真实米
##   ChunkBody_<cx>_<cz>  StaticBody3D    碰撞，同上
## 两者用**同一套** scale 与 position，所以视觉和碰撞天然对齐。

const TERRAIN_DIR := "res://assets/terrain"
const META_PATH := "res://assets/terrain/map_meta.json"

## 加载半径（米）。玩家周围这个范围内的 chunk 才会加载。
@export var load_radius_m: float = 5000.0
## 卸载半径（米）。比加载半径大一些，避免在边界来回抖动时反复加载卸载。
@export var unload_radius_m: float = 6500.0

## 水平 / 垂直缩放（米每 OBJ 单位）。默认值会被 map_meta.json 覆盖。
@export var horizontal_scale: float = 149.9
@export var vertical_scale: float = 30.5

## chunk 地表材质颜色（没有贴图时的中性材质）。受光才能显出山体起伏。
@export var ground_color: Color = Color(0.46, 0.47, 0.44)

## 是否每帧跟随玩家刷新加载范围。
@export var follow_player: bool = true

## 元信息加载成功（地图可用）。
var loaded: bool = false

var _meta: Dictionary = {}
var _chunk_cells: int = 64
var _chunks_x: int = 0
var _chunks_z: int = 0
var _verts_x: int = 0
var _verts_z: int = 0
var _cell_obj: float = 0.2002

## 已加载的 chunk：key "cx,cz" -> {visual, body, data, w, d}
var _active: Dictionary = {}
## 上次刷新的玩家位置（用于节流）
var _last_center: Vector3 = Vector3(INF, INF, INF)
var _material: StandardMaterial3D
## 跟随的目标（玩家节点）
var _target: Node3D = null


func _ready() -> void:
	loaded = _load_meta()
	if not loaded:
		return
	_material = _make_material()


func _process(_delta: float) -> void:
	if not loaded or not follow_player or _target == null:
		return
	update_streaming(_target.global_position)


## 设置跟随目标（世界场景在 _ready 里调用）。
func set_target(node: Node3D) -> void:
	_target = node


## 按玩家位置刷新加载范围。内部有距离节流，可以每帧调用。
func update_streaming(player_pos: Vector3, force: bool = false) -> void:
	if not loaded:
		return
	var span := float(_chunk_cells) * _cell_world_size()
	if not force and _last_center.x != INF:
		var moved := Vector2(player_pos.x - _last_center.x, player_pos.z - _last_center.z).length()
		# 移动不足 1/4 个块就不重算
		if moved < span * 0.25:
			return
	_last_center = player_pos
	_refresh_chunks(player_pos)


# ---------------------------------------------------------------- 元信息

func _load_meta() -> bool:
	if not ResourceLoader.exists(META_PATH):
		push_warning("地形元信息不存在（%s）。先跑 `python _tools/prepare_terrain.py`。" % META_PATH)
		return false
	var f := FileAccess.open(META_PATH, FileAccess.READ)
	if f == null:
		push_warning("打不开地形元信息：%s" % META_PATH)
		return false
	var parsed: Variant = JSON.parse_string(f.get_as_text())
	f.close()
	if typeof(parsed) != TYPE_DICTIONARY:
		push_warning("地形元信息不是合法 JSON")
		return false
	_meta = parsed
	_chunk_cells = int(_meta.get("chunk_cells", 64))
	_chunks_x = int(_meta.get("chunks_x", 1))
	_chunks_z = int(_meta.get("chunks_z", 1))
	_verts_x = int(_meta.get("vertices_x", 0))
	_verts_z = int(_meta.get("vertices_z", 0))
	_cell_obj = float(_meta.get("cell_size_obj", 0.2002))
	horizontal_scale = float(_meta.get("horizontal_scale", horizontal_scale))
	vertical_scale = float(_meta.get("vertical_scale", vertical_scale))
	var map_km := float(_meta.get("cells_x", 0)) * _cell_obj * horizontal_scale / 1000.0
	print("[terrain] %d x %d 格点 · 每格 %.1f m · 地图 %.2f km · 峰高 %.0f m · %d 个 chunk" % [
		_verts_x, _verts_z, _cell_world_size(), map_km,
		float(_meta.get("max_y", 0.0)) * vertical_scale, _chunks_x * _chunks_z,
	])
	return true


## 一格在世界上的宽度（米）。
func _cell_world_size() -> float:
	return _cell_obj * horizontal_scale


# ---------------------------------------------------------------- 加载 / 卸载

func _refresh_chunks(center: Vector3) -> void:
	var span := float(_chunk_cells) * _cell_world_size()
	var r_load := int(ceil(load_radius_m / span)) + 1
	var r_unload := int(ceil(unload_radius_m / span)) + 1
	var cx0 := int(floor((center.x - _origin().x) / span))
	var cz0 := int(floor((center.z - _origin().z) / span))

	# 1) 先卸载超出范围的
	for key in _active.keys():
		var parts: PackedStringArray = str(key).split(",")
		if abs(int(parts[0]) - cx0) > r_unload or abs(int(parts[1]) - cz0) > r_unload:
			_free_chunk(str(key))

	# 2) 再加载范围内、且块中心确实在加载半径内的（圆形裁剪，不是方形）
	for dz in range(-r_load, r_load + 1):
		for dx in range(-r_load, r_load + 1):
			var cx := cx0 + dx
			var cz := cz0 + dz
			if cx < 0 or cz < 0 or cx >= _chunks_x or cz >= _chunks_z:
				continue
			var key := "%d,%d" % [cx, cz]
			if _active.has(key):
				continue
			var cc := _chunk_world_center(cx, cz)
			if Vector2(cc.x - center.x, cc.z - center.z).length() > load_radius_m + span * 0.5:
				continue
			_load_chunk(cx, cz)


func _load_chunk(cx: int, cz: int) -> void:
	var path := "%s/chunk_%02d_%02d.bin" % [TERRAIN_DIR, cx, cz]
	if not FileAccess.file_exists(path):
		return
	var data := _read_chunk(path)
	if data.is_empty():
		return

	# 本块的格数（边缘块可能不足 chunk_cells）
	var w := mini(_chunk_cells, _verts_x - 1 - cx * _chunk_cells) + 1
	var d := mini(_chunk_cells, _verts_z - 1 - cz * _chunk_cells) + 1
	if w < 2 or d < 2:
		return

	var at := _chunk_world_origin(cx, cz)

	# --- 视觉 ---
	# 所有几何都直接建成**真实米**，节点缩放恒为 1（见下方碰撞注释的原因）。
	var visual := MeshInstance3D.new()
	visual.name = "Chunk_%d_%d" % [cx, cz]
	visual.mesh = _build_mesh(data, w, d)
	visual.material_override = _material
	visual.position = at
	visual.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(visual)

	# --- 碰撞 ---
	# **不能依赖节点缩放**：实测 Jolt 下 ConcavePolygonShape3D 挂在被非等比缩放的
	# StaticBody3D 上时，射线完全打不中（AABB 正确但 intersect_ray 返回空），
	# 玩家会悬空、on_floor 恒为 false。
	# 因此几何一律按**真实米**烘出来，body.scale 恒为 1 —— 视觉和碰撞用同一份坐标，
	# 天然重合，也不依赖任何缩放语义。
	var shape := ConcavePolygonShape3D.new()
	# 单层地形壳：开双面，避免绕序/法线细微偏差导致某些面完全不可碰撞（Jolt 默认单面）
	shape.backface_collision = true
	shape.set_faces(_build_collision_faces(data, w, d))
	var cs := CollisionShape3D.new()
	cs.shape = shape
	var body := StaticBody3D.new()
	body.name = "ChunkBody_%d_%d" % [cx, cz]
	body.collision_layer = 1
	body.collision_mask = 0
	body.add_child(cs)
	body.position = at
	add_child(body)

	_active["%d,%d" % [cx, cz]] = {
		"visual": visual, "body": body, "data": data, "w": w, "d": d,
	}


func _free_chunk(key: String) -> void:
	if not _active.has(key):
		return
	var entry: Dictionary = _active[key]
	for n in ["visual", "body"]:
		var node: Node = entry.get(n, null)
		if node != null and is_instance_valid(node):
			node.queue_free()
	_active.erase(key)


func _read_chunk(path: String) -> PackedFloat32Array:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return PackedFloat32Array()
	var bytes := f.get_buffer(f.get_length())
	f.close()
	if bytes.size() < 4:
		return PackedFloat32Array()
	# little-endian float32 → PackedFloat32Array 的官方转换
	return bytes.to_float32_array()


## 建网格：顶点直接是**真实米**坐标（x/z 乘 cell_world_size，y 乘 vertical_scale），
## 节点缩放恒为 1。法线用中心差分算（平滑，避免硬折面）。
func _build_mesh(data: PackedFloat32Array, w: int, d: int) -> ArrayMesh:
	var cell := _cell_world_size()
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	verts.resize(w * d)
	normals.resize(w * d)
	for j in d:
		for i in w:
			var k := j * w + i
			verts[k] = Vector3(float(i) * cell, data[k] * vertical_scale, float(j) * cell)
	# 中心差分法线。注意梯度要按真实米折算：水平步长是 cell，
	# 垂直已经乘过 vertical_scale，所以斜率项要除以 cell 才是真正的坡度。
	for j in d:
		for i in w:
			var k := j * w + i
			var hl: float = data[k - 1] if i > 0 else data[k]
			var hr: float = data[k + 1] if i < w - 1 else data[k]
			var hu: float = data[k - w] if j > 0 else data[k]
			var hd: float = data[k + w] if j < d - 1 else data[k]
			var dx := (hl - hr) * vertical_scale
			var dz := (hu - hd) * vertical_scale
			var n := Vector3(dx, 2.0 * cell, dz)
			normals[k] = n.normalized()

	var indices := PackedInt32Array()
	indices.resize((w - 1) * (d - 1) * 6)
	var p := 0
	for j in d - 1:
		for i in w - 1:
			var a := j * w + i
			var b := j * w + i + 1
			var c := (j + 1) * w + i
			var e := (j + 1) * w + i + 1
			# 绕序保证面法线朝 +Y（与修复后的 OBJ 朝向一致）
			indices[p] = a
			indices[p + 1] = c
			indices[p + 2] = b
			indices[p + 3] = b
			indices[p + 4] = c
			indices[p + 5] = e
			p += 6

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


## 建碰撞三角面（ConcavePolygonShape3D 要的是三角形顶点序列：每 3 个 Vector3 一个三角）。
## 与视觉网格共用同一套「格索引空间」坐标，所以只要 body 的 position/scale 与 visual 一致，
## 碰撞和视觉就天然重合。
##
## 注意：**必须用 resize + 按下标写**，不能用 append —— 半百万级顶点时 append 会反复扩容。
## 但 resize 之后如果只写了一部分，剩下的默认 Vector3.ZERO 会形成一堆退化三角贴在原点，
## 反而污染碰撞。所以这里严格按 (w-1)*(d-1)*6 分配，循环也严格写满。
func _build_collision_faces(data: PackedFloat32Array, w: int, d: int) -> PackedVector3Array:
	var quad_count := (w - 1) * (d - 1)
	var faces := PackedVector3Array()
	if quad_count <= 0:
		return faces
	faces.resize(quad_count * 6)
	var cell := _cell_world_size()
	var p := 0
	for j in d - 1:
		for i in w - 1:
			var a := j * w + i
			var b := j * w + i + 1
			var c := (j + 1) * w + i
			var e := (j + 1) * w + i + 1
			var x0 := float(i) * cell
			var x1 := float(i + 1) * cell
			var z0 := float(j) * cell
			var z1 := float(j + 1) * cell
			var va := Vector3(x0, data[a] * vertical_scale, z0)
			var vb := Vector3(x1, data[b] * vertical_scale, z0)
			var vc := Vector3(x0, data[c] * vertical_scale, z1)
			var ve := Vector3(x1, data[e] * vertical_scale, z1)
			# 与视觉网格相同的绕序（面法线朝 +Y）
			faces[p] = va
			faces[p + 1] = vc
			faces[p + 2] = vb
			faces[p + 3] = vb
			faces[p + 4] = vc
			faces[p + 5] = ve
			p += 6
	return faces


func _make_material() -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = ground_color
	mat.roughness = 1.0
	mat.metallic = 0.0
	# 单层壳地形：双面渲染兜底，万一面片漏反面也不至于“看穿”
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	return mat


# ---------------------------------------------------------------- 坐标换算

## 整张地图在世界里的左下角（让地图以原点附近为中心摆放）。
func _origin() -> Vector3:
	return Vector3(
		float(_meta.get("min_x", 0.0)) * horizontal_scale, 0.0,
		float(_meta.get("min_z", 0.0)) * horizontal_scale,
	)


func _chunk_world_origin(cx: int, cz: int) -> Vector3:
	var span := float(_chunk_cells) * _cell_world_size()
	return _origin() + Vector3(float(cx) * span, 0.0, float(cz) * span)


func _chunk_world_center(cx: int, cz: int) -> Vector3:
	var span := float(_chunk_cells) * _cell_world_size()
	return _origin() + Vector3((float(cx) + 0.5) * span, 0.0, (float(cz) + 0.5) * span)


## 世界坐标处的地面高度（世界 Y）。没有已加载块覆盖时返回 0。
func ground_y_at_global(global_pos: Vector3) -> float:
	var span := float(_chunk_cells) * _cell_world_size()
	var cx := int(floor((global_pos.x - _origin().x) / span))
	var cz := int(floor((global_pos.z - _origin().z) / span))
	var key := "%d,%d" % [cx, cz]
	if not _active.has(key):
		return 0.0
	var entry: Dictionary = _active[key]
	var data: PackedFloat32Array = entry["data"]
	var w: int = entry["w"]
	var d: int = entry["d"]
	var local := global_pos - _chunk_world_origin(cx, cz)
	var i := clampi(int(round(local.x / _cell_world_size())), 0, w - 1)
	var j := clampi(int(round(local.z / _cell_world_size())), 0, d - 1)
	return data[j * w + i] * vertical_scale


## 已加载 chunk 数（调试 / 测试用）。
func active_chunk_count() -> int:
	return _active.size()


## 本块高度场直读（给测试对表用）。
func chunk_height_obj(cx: int, cz: int, i: int, j: int) -> float:
	var key := "%d,%d" % [cx, cz]
	if not _active.has(key):
		return NAN
	var entry: Dictionary = _active[key]
	var data: PackedFloat32Array = entry["data"]
	var w: int = entry["w"]
	if i < 0 or j < 0 or i >= w or i >= int(entry["d"]):
		return NAN
	return data[j * w + i]
