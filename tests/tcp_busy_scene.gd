extends Node
## 验证客户端 _busy 互斥锁滞留修复（headless 场景跑法）。
##
## 线上现象（修复前）：TCP 建连成功但 hello 永不发送 → 服务器侧"连接建立 → 零字节 → 180s 读超时"。
## 根因：request() 的 _busy 锁在协程被杀（场景切换 / 节点释放）时永不复位；
##       之后同一 TcpClient 重连成功，hello 卡在 `while _busy` 自旋，从不 put_data。
## 修复：1) _acquire_busy 锁等待最多 _BUSY_STEAL_MSEC(1s) 就超时抢占；
##       2) connect_to / disconnect_from_server / _process(掉线) 主动清锁并提升令牌；
##       3) _release_busy 令牌化，旧协程收尾不会误清新请求的锁。
##
## 用法（先起本地内存服务器）：
##   TCP_PORT=55999 TCP_BIND=127.0.0.1 DB_BACKEND=memory python main.py --backend memory
##   Godot --headless --path game --scene res://tests/tcp_busy_scene.tscn --quit-after 900
## 退出码：0=全部通过（修复生效）；1=断言失败；3=看门狗超时。

const TcpClientScript := preload("res://code/net/tcp_client.gd")
const HOST := "127.0.0.1"
const PORT := 55999

var _tcp = null            # 故意无类型：动态访问脚本私有成员，避开静态类型检查
var _received := 0


func _ready() -> void:
	_tcp = TcpClientScript.new()
	_tcp.name = "TcpClient"
	add_child(_tcp)
	_tcp.timeout_sec = 2.0
	_tcp.response_received.connect(func(_r: Dictionary) -> void: _received += 1)
	get_tree().create_timer(40.0).timeout.connect(func():
		print("[WATCHDOG] 40s 未完成，异常退出")
		get_tree().quit(3)
	)
	_run()


func _assert(cond: bool, label: String) -> void:
	if not cond:
		print("[FAIL] ", label)
		get_tree().quit(1)


func _run() -> void:
	# ---------- [A] 正常建连 + hello（对照组，环境自检） ----------
	print("=== [A] 正常建连 + hello（对照组） ===")
	var ok: bool = await _tcp.connect_to(HOST, PORT)
	print("[A] connect_to → ", ok)
	var r1: Dictionary = await _tcp.request("hello")
	print("[A] hello ok=", bool(r1.get("ok", false)), " code=", str(r1.get("code", "")))
	_assert(bool(r1.get("ok", false)), "[A] 对照组 hello 失败，环境异常")
	if not bool(r1.get("ok", false)):
		return

	# ---------- [B] 僵尸锁 + 无连接过渡：锁等待应超时抢占（~1s）后照常发 hello ----------
	print("=== [B] 注入僵尸锁 _busy=true，直接发 hello（应 1s 超时抢占后发出） ===")
	_tcp._busy = true
	var t0 := Time.get_ticks_msec()
	_received = 0
	var r2: Dictionary = await _tcp.request("hello")
	var elapsed := Time.get_ticks_msec() - t0
	print("[B] hello ok=", bool(r2.get("ok", false)), " 耗时=", elapsed, "ms；_busy=", _tcp._busy)
	_assert(bool(r2.get("ok", false)) and _received > 0 and not _tcp._busy,
		"[B] 僵尸锁未能在超时抢占后完成 hello")

	# ---------- [C] 僵尸锁 + 断开重连：connect_to 应主动清锁，hello 应立即发出（无 1s 等待） ----------
	print("=== [C] 注入僵尸锁 _busy=true，断开重连后发 hello（应无需等待抢占，立即发出） ===")
	_tcp._busy = true
	_tcp.disconnect_from_server()
	var okc: bool = await _tcp.connect_to(HOST, PORT)
	print("[C] reconnect → ", okc, "；重连后 _busy=", _tcp._busy)
	var t1 := Time.get_ticks_msec()
	_received = 0
	var r3: Dictionary = await _tcp.request("hello")
	var elapsed2 := Time.get_ticks_msec() - t1
	print("[C] hello ok=", bool(r3.get("ok", false)), " 耗时=", elapsed2, "ms；_busy=", _tcp._busy)
	_assert(bool(r3.get("ok", false)) and elapsed2 < 1500 and _received > 0,
		"[C] 重连后 hello 未立即发出（锁未清干净或等待了抢占线）")

	# ---------- [D] 收尾自检 ----------
	var r4: Dictionary = await _tcp.request("whoami")
	print("[D] whoami ok=", bool(r4.get("ok", false)))
	_assert(bool(r4.get("ok", false)), "[D] 连接在修复后不再健康")
	print("=== 全部通过，退出码 0 ===")
	get_tree().quit(0)