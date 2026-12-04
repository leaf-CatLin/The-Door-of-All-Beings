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

	# ---------- [E] 僵尸 _connecting 自愈 / 抢占（防"没发 hello"第二种来源） ----------
	# 在线场景（修复前）：connect_to 中途被杀 → _connecting 滞留 true → 下次 connect_to
	# 卡在 `while _connecting` 无限自旋，从不 put_data（服务器侧零字节读超时）。
	# 修复后：1) _process 在 socket ERROR/NONE 时兜底清滞留标志；2) 未清时 connect_to 等
	# _CONNECT_STEAL_MSEC(1s) 超时抢占并升 _conn_gen 代次。
	print("=== [E] 僵尸 _connecting：残留后下次建连不应自旋卡死 ===")
	var ghost := StreamPeerTCP.new()
	ghost.connect_to_host("10.255.255.1", 1)   # 黑洞：SYN 无回应，poll 保持 CONNECTING
	_tcp._peer = ghost
	_tcp._connecting = true                     # 注入"建连协程被杀"残留
	var t2 := Time.get_ticks_msec()
	var oke: bool = await _tcp.connect_to(HOST, PORT)
	var elapsed3 := Time.get_ticks_msec() - t2
	print("[E] connect_to → ", oke, " 耗时=", elapsed3, "ms；_connecting=", _tcp._connecting)
	var r5: Dictionary = await _tcp.request("hello")
	print("[E] hello ok=", bool(r5.get("ok", false)))
	_assert(oke and bool(r5.get("ok", false)) and elapsed3 < 6000 and not _tcp._connecting,
		"[E] 僵尸 _connecting 未被自愈/抢占，建连卡死或失败")
	ghost.disconnect_from_host()

	# ---------- [F] 半开连接判死 + RTT 残留清除（HUD"延迟 —"） ----------
	# 线上现象（修复前）：服务器无 RST 消亡（防火墙吞包 / 断电）→ poll 永远 CONNECTED，
	# request 干等超时但连接状态不变 → net_sync 永不重连；avg_rtt_ms 残留旧值（如 50ms）。
	# 修复后：整个超时周期一个帧都没收到 → 判死撕连接 → 广播 connection_changed(false)
	# → net_sync 走断线重连；reset_rtt() 让 HUD 显示"延迟 —（未连接）"。
	# 模拟：本地哑服务器「accept 但从不回帧」= 连接活着但响应永远不到（半开等价）。
	print("=== [F] 半开连接：请求超时无帧 → 判死 + RTT 清除 ===")
	_tcp.disconnect_from_server()
	var dummy := TCPServer.new()
	_assert(dummy.listen(PORT + 1, HOST) == OK, "[F] 无法监听哑服务器端口")
	var okf: bool = await _tcp.connect_to(HOST, PORT + 1)
	_assert(okf and _tcp.is_connected_to_server(), "[F] 连不上哑服务器（测试环境异常）")
	_tcp.timeout_sec = 1.2
	var t3 := Time.get_ticks_msec()
	var r6: Dictionary = await _tcp.request("hello")
	var elapsed4 := Time.get_ticks_msec() - t3
	_tcp.timeout_sec = 2.0
	dummy.stop()
	print("[F] hello code=", str(r6.get("code", "")), " 耗时=", elapsed4, "ms；判死后 avg_rtt_ms=", _tcp.avg_rtt_ms,
		"；connected=", _tcp.is_connected_to_server(), "；_was_connected=", _tcp._was_connected)
	_assert(str(r6.get("code", "")) == "TIMEOUT" and _tcp.avg_rtt_ms == -1.0
		and not _tcp.is_connected_to_server() and not _tcp._was_connected,
		"[F] 半开连接未判死 / RTT 未重置 / 未广播断线")

	# ---------- [G] 判死恢复：重新建连后应完全健康 ----------
	print("=== [G] 判死后可正常重连 ===")
	var okg: bool = await _tcp.connect_to(HOST, PORT)
	print("[G] reconnect → ", okg)
	var r7: Dictionary = await _tcp.request("hello")
	print("[G] hello ok=", bool(r7.get("ok", false)))
	_assert(okg and bool(r7.get("ok", false)), "[G] 判死后无法重连恢复")
	var r8: Dictionary = await _tcp.request("whoami")
	_assert(bool(r8.get("ok", false)), "[G] 恢复后的连接不健康")
	print("=== 全部通过，退出码 0 ===")
	get_tree().quit(0)
