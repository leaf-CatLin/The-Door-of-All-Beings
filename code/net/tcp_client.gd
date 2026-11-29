extends Node
## 众生之门 TCP 协议客户端（协议 v1.4，规范见 server-socket/protocol.md 与 flows.md）。
##
## 职责边界：只负责「把一条请求发出去、把对应的响应拿回来」，不懂业务。
## 业务封装在 game_api.gd；地址在 net_config.gd。
##
## 设计要点：
##   * **长连接**：一个 TcpClient 只用一条 TCP。
##   * **拉取式（v1.3 起）**：服务端不再主动推任何帧，世界/在线数据由上层按自选频率拉取。
##   * **串行化**：同一时刻只允许一条请求在路上（服务端回帧不带请求 id，
##     并发就会错配），后来的 call 会排队。批量请求走 request_batch，一次收多帧。
##   * **不阻塞主线程**：全部用 await process_frame 轮询，不开线程。
##   * **每次请求都带客户端版本**（协议头第 5 字段），符合项目约定。
##     服务端靠第 5 段判客户端版本（< 0.2.0 按旧坐标基准处理，见 §11.1），
##     所以 project.godot 的 application/config/version 与这里都要跟着升级。
##   * **联合哈希（v1.3 起）**：请求尾哈希覆盖「请求头 + 正文两行」，改头部即失效。
##   * **会话 Token（v1.3 起）**：不再建连推送，改为从首个 hello 响应里取（adopt_token），
##     本类把它放进后续每条请求的第 3 行。没 token 时退回 v1.1 的 2 段写法。
##
## v1.4 在**报文格式上是纯版本号升级**：4 行报文、联合哈希、批量 `;;` 规则全部不变，
## 只有 PROTOCOL_VERSION 与业务字段（头部坐标基准 / 11 部位命中 / 红名）变了。

const AppInfo = preload("res://code/net/app_info.gd")

## 协议常量（必须与服务端 protocol.py 一致）。
const MAGIC := "TheDoorOfBings"
## v1.4：只升版本号，报文格式 / 联合哈希 / 批量规则与 v1.3 完全一致。
const PROTOCOL_VERSION := "1.4"
const ENCRYPTION := "none"

## 推送 topic（v1.3 服务端不再下发，保留仅为兼容）。
const TOPIC_TOKEN := "token"
const TOPIC_RESET_TOKEN := "reset_token"

## 单行上限，超过就丢弃缓冲区（服务端默认 16384）。
const MAX_LINE_BYTES := 16384
## 单次读的块大小。
const READ_CHUNK := 8192
## 往返均值的平滑系数（越大越跟手，越小越平滑）。
const RTT_SMOOTH := 0.25

## 报文级（整批）失败码：这些错误都发生在 dispatch **之前**，服务端只会回一帧，
## 批量请求收到它们就该立刻停止等其它帧，否则要干等到超时。
## （实测：带错 token 发 2 个动作，服务端只回 `FAIL | state | BAD_SESSION_TOKEN | …` 一帧。）
const BATCH_FATAL_CODES := [
	"BAD_MAGIC", "BAD_VERSION", "BAD_ENCRYPTION", "BAD_PLAIN_HASH", "BAD_CIPHER_HASH",
	"MALFORMED", "TOO_LARGE", "REQUEST_EXPIRED",
	"BAD_SESSION_TOKEN", "SESSION_TOKEN_EXPIRED",
	"NOT_READY", "SHUTTING_DOWN", "TOO_MANY_CONNECTIONS",
]

## 一条非 PUSH 帧。
signal response_received(resp: Dictionary)
## 服务端主动推送：topic 为 "world" / "event" / "token" / "reset_token"。
signal pushed(topic: String, payload: Dictionary)
## 连接状态变化。
signal connection_changed(connected: bool)
## 服务端下发 / 换发了会话 Token（v1.2）。空串表示已清除。
signal token_changed(token: String)
## 服务端要求重置 Token（拿的是旧连接 / 已作废的值，见 flows.md 流程 5）。
signal token_reset(reason: String)

## 整条请求的超时（含建连与等待响应）。
var timeout_sec := 12.0

## 往返耗时统计。
## 注意：等响应是按帧轮询的，所以读数自带 1 帧（约 16ms @60fps）的量化误差。
## 最近一次请求的往返耗时（毫秒），-1 表示还没有样本。
var last_rtt_ms := -1.0
## 往返耗时的指数平滑均值（毫秒），-1 表示还没有样本。
var avg_rtt_ms := -1.0
## 已采集的往返样本数。
var rtt_samples := 0

## 本连接的会话 Token（v1.2）。空串 = 还没有 / 已作废，此时按 v1.1 的 2 段报文发。
var session_token := ""
## Token 的参考有效期（秒，服务端下发的 expire；仅用于日志 / 展示）。
var token_expire := 0

var _peer := StreamPeerTCP.new()
var _rx := PackedByteArray()
var _inbox: Array = []
## 请求串行化锁（GDScript 里用 bool + await 当互斥锁用）。
## 注意：这锁不是"活跃请求"的标志，而是"属于本次请求的生命周期标志"。
## 协程可能在 await 中途被终止（场景切换 / 节点释放），_busy=false 那行永不执行，
## 锁就滞留成"僵尸锁"——同一 TcpClient 重连成功后 hello 会卡在 `while _busy` 自旋，
## 从不 put_data，服务器侧表现为"连接建立 → 零字节 → 读超时断开"。
## 因此锁等待必须超时抢占（_BUSY_STEAL_MSEC），连接过渡也必须主动清锁（见 connect_to / disconnect）。
var _busy := false
## 锁占用令牌（单调递增）：只有"当前持有者"的收尾才能清锁。
## 连接过渡（_release_busy）与超时抢占都会提升令牌，让旧协程的收尾
## （await 被杀后残留 / 慢请求兜底返回）无法误清新请求占用的锁。
var _busy_token := 0
## 锁等待抢占线（毫秒）：超过说明持有者已死（或连接已断），强制续跑而不是无限自旋。
## 与 _release_busy 一起保证"僵尸锁"不会让同一条 TCP 会话变成零字节空转。
const _BUSY_STEAL_MSEC := 1000

## 建连等待抢占线（毫秒）：`_connecting` 与 `_busy` 一样有"协程被杀后滞留"的风险，
## 超过该线就接管建连（配合 _conn_gen 代次，旧协程自检不符即放弃改写状态）。
const _CONNECT_STEAL_MSEC := 1000

## 是否正在建连。注意：这只是"防并发建连"的等待标志，不是所有权——
## 持有它的协程可能在建连中被杀（场景切换 / 节点释放），所以等待必须超时抢占
## （_CONNECT_STEAL_MSEC），`_process` 检测到 ERROR / NONE 时也会兜底清掉它；
## 真正的归属用 _conn_gen 代次判定，避免慢协程 / 被杀协程误清新连接的连接状态。
var _connecting := false
## 连接代次（单调递增）：每次「真正发起新连接 / 判死 / 断开」+1。
## 旧建连协程在任何自检点发现代次不符就只收拾自己手上的 socket，不再改写成员状态。
var _conn_gen := 0
var _was_connected := false

var _client_version := AppInfo.FALLBACK_VERSION
var _platform := ""
var _locale := ""


func _ready() -> void:
	_client_version = AppInfo.version()
	_platform = AppInfo.platform()
	_locale = AppInfo.locale()
	set_process(true)


# ---------------------------------------------------------------- 连接

func is_connected_to_server() -> bool:
	return _peer.get_status() == StreamPeerTCP.STATUS_CONNECTED


## 建立 TCP 连接（await）。已连上直接返回 true。
## 建连状态用 _conn_gen 代次 + _CONNECT_STEAL_MSEC 抢占防僵尸（与 _busy 同思路）：
## 持锁协程被杀后，新调用等待 1s 即接管，不会像旧版那样在 `while _connecting` 里无限自旋
## （表现为"重连成功但 hello 永不发送"，即线上"没发 hello"的一种来源）。
func connect_to(host: String, port: int) -> bool:
	if is_connected_to_server():
		return true
	var wait_start := Time.get_ticks_msec()
	while _connecting:
		if Time.get_ticks_msec() - wait_start > _CONNECT_STEAL_MSEC:
			break
		await get_tree().process_frame
		if is_connected_to_server():
			return true
	# 接管建连流水：先升代次，让旧协程（若还活着）在任何自检点发现 `_conn_gen != my_gen`
	# 就只收拾自己手上的 socket 退出，不会再碰成员状态（防两条连接互相覆盖）。
	_conn_gen += 1
	_connecting = true
	var my_gen := _conn_gen
	var peer := StreamPeerTCP.new()
	_peer = peer
	var err := peer.connect_to_host(host, port)
	if err != OK:
		if _conn_gen == my_gen:
			_connecting = false
		push_warning("connect_to_host(%s:%d) 失败：%d" % [host, port, err])
		return false

	var deadline := Time.get_ticks_msec() + int(timeout_sec * 1000.0)
	while Time.get_ticks_msec() < deadline:
		if _conn_gen != my_gen:
			# 连接已被别人接管 / 判死 / 主动断开：旧协程的 socket 已不属于当前流水
			peer.disconnect_from_host()
			return false
		peer.poll()
		var status := peer.get_status()
		if status == StreamPeerTCP.STATUS_CONNECTED:
			peer.set_no_delay(true)
			_rx = PackedByteArray()
			_inbox.clear()
			session_token = ""
			token_expire = 0
			reset_rtt()
			_connecting = false
			# 新连接 = 新流水：任何残留/在飞的请求都属旧连接，清掉僵尸锁（见 _release_busy_on_reconnect）。
			_release_busy_on_reconnect()
			# v1.3：建连后服务端不发任何帧；Token 随首个 hello 响应下发（见 game_api）
			_set_connected(true)
			return true
		if status == StreamPeerTCP.STATUS_ERROR or status == StreamPeerTCP.STATUS_NONE:
			break
		await get_tree().process_frame

	if _conn_gen != my_gen:
		# 建连期间被接管 / 判死：只收拾自己手上的 socket，不碰成员状态
		peer.disconnect_from_host()
		return false
	_connecting = false
	_peer.disconnect_from_host()
	_release_busy_on_reconnect()
	_set_connected(false)
	return false


func disconnect_from_server() -> void:
	_peer.disconnect_from_host()
	_rx = PackedByteArray()
	_inbox.clear()
	clear_token()
	reset_rtt()
	_release_busy_on_reconnect()
	_set_connected(false)


## 判定当前 TCP 已死（半开连接 / 对方无 RST 消亡）并走完整拆除：
## 1) 提升代次，让还在等响应的请求协程与在建连协程立刻自检失败收工；
## 2) 断开 + 清缓冲 + 清 Token / RTT / 僵尸锁；
## 3) 广播 connection_changed(false)，net_sync 收到后启动断线重连。
## 只清理"当前连接"：上个请求超时清的是同一条死的 TCP，不影响别的东西。
func _force_disconnect() -> void:
	_conn_gen += 1
	if _peer != null:
		_peer.disconnect_from_host()
	_rx = PackedByteArray()
	_inbox.clear()
	clear_token()
	reset_rtt()
	_release_busy_on_reconnect()
	_set_connected(false)


## 清空往返统计（新建 / 断开连接时用）。
func reset_rtt() -> void:
	last_rtt_ms = -1.0
	avg_rtt_ms = -1.0
	rtt_samples = 0


## 记录一次往返耗时并更新平滑均值。
func _record_rtt(sent_usec: int) -> void:
	var rtt := float(Time.get_ticks_usec() - sent_usec) / 1000.0
	last_rtt_ms = rtt
	rtt_samples += 1
	avg_rtt_ms = rtt if avg_rtt_ms < 0.0 else lerpf(avg_rtt_ms, rtt, RTT_SMOOTH)


func _set_connected(value: bool) -> void:
	if _was_connected == value:
		return
	_was_connected = value
	connection_changed.emit(value)


# ---------------------------------------------------------------- 会话 Token

## 有没有可用的会话 Token。
func has_token() -> bool:
	return session_token != ""


## 服务端回包里回显的 token（login 响应会带一份），外部可直接覆盖。
func adopt_token(value: String) -> void:
	_apply_token(value)


## 清掉本地 token（拿到 reset_token / 重连前）。
func clear_token() -> void:
	if session_token == "" and token_expire == 0:
		return
	session_token = ""
	token_expire = 0
	token_changed.emit("")


func _apply_token(value: String) -> void:
	value = value.strip_edges()
	if value == "" or value == session_token:
		return
	session_token = value
	token_changed.emit(value)


## 从推送帧里吸收 token / reset_token（v1.3 服务端已不再推；保留仅为兼容老服务端）。
func _absorb_push_token(topic: String, payload: Dictionary) -> void:
	if topic == TOPIC_TOKEN:
		token_expire = int(payload.get("expire", 0))
		_apply_token(str(payload.get("token", "")))
	elif topic == TOPIC_RESET_TOKEN:
		# 先清掉再告诉监听者：它直接重登就能拿回新值
		clear_token()
		token_reset.emit(str(payload.get("reason", "")))


# ---------------------------------------------------------------- 收包

func _process(_delta: float) -> void:
	var status := _peer.get_status()
	if status != StreamPeerTCP.STATUS_CONNECTED:
		if _was_connected:
			reset_rtt()
			# 服务器掉线 / 重启：本帧就释放可能残留的僵尸锁（在飞请求的协程
			# 会被 _request_once 自己的 DISCONNECTED 兜底释放掉，这里处理被杀的协程）。
			_release_busy_on_reconnect()
			_set_connected(false)
		# 建连中协程被杀（场景切换 / 节点释放）时 _connecting 会滞留：socket 已 ERROR / 断开
		# 时这里兜底清掉并升代次，否则下一次 connect_to 会卡在 `while _connecting` 无限自旋
		# （"没发 hello"的一种来源）。CONNECTING 状态可能是正常在飞的建连，不能动，
		# 那种僵尸由 connect_to 的 _CONNECT_STEAL_MSEC 抢占处理。
		if _connecting and (status == StreamPeerTCP.STATUS_ERROR or status == StreamPeerTCP.STATUS_NONE):
			_connecting = false
			_conn_gen += 1
		return

	_peer.poll()
	while true:
		var available := _peer.get_available_bytes()
		if available <= 0:
			break
		var chunk: Array = _peer.get_data(mini(available, READ_CHUNK))
		if int(chunk[0]) != OK:
			break
		var data: PackedByteArray = chunk[1]
		if data.is_empty():
			break
		_rx.append_array(data)

	_drain_lines()


## 把缓冲区里的完整行全部取出来分发。
func _drain_lines() -> void:
	while true:
		var index := _rx.find(10)   # '\n'
		if index < 0:
			if _rx.size() > MAX_LINE_BYTES:
				push_error("收到超长帧（%d 字节），已丢弃缓冲区" % _rx.size())
				_rx = PackedByteArray()
			return
		var line := _rx.slice(0, index).get_string_from_utf8().strip_edges()
		_rx = _rx.slice(index + 1)
		if line != "":
			_handle_line(line)


## 解析一条服务端帧：OK | action | json / FAIL | action | code | message / PUSH | topic | json
func _handle_line(line: String) -> void:
	var first := line.split("|", true, 1)
	var kind := first[0].strip_edges()

	if kind == "PUSH":
		var push_parts := line.split("|", true, 2)
		var topic := push_parts[1].strip_edges() if push_parts.size() > 1 else ""
		var payload := _parse_json(push_parts[2] if push_parts.size() > 2 else "{}")
		_absorb_push_token(topic, payload)
		pushed.emit(topic, payload)
		return

	if kind == "FAIL":
		# message 里可能有 |，所以最多切 3 刀，末段整体归 message
		var fail_parts := line.split("|", true, 3)
		var fail_resp := {
			"kind": "FAIL",
			"ok": false,
			"action": fail_parts[1].strip_edges() if fail_parts.size() > 1 else "",
			"code": fail_parts[2].strip_edges() if fail_parts.size() > 2 else "UNKNOWN",
			"message": fail_parts[3].strip_edges() if fail_parts.size() > 3 else "",
			"data": {},
		}
		_inbox.append(fail_resp)
		response_received.emit(fail_resp)
		return

	# OK（以及不认识的帧）一律当 OK 处理，没响应体时给空字典
	var ok_parts := line.split("|", true, 2)
	var ok_resp := {
		"kind": kind if kind != "" else "UNKNOWN",
		"ok": kind == "OK",
		"action": ok_parts[1].strip_edges() if ok_parts.size() > 1 else "",
		"code": "" if kind == "OK" else "UNKNOWN_FRAME",
		"message": "" if kind == "OK" else line,
		"data": _parse_json(ok_parts[2] if ok_parts.size() > 2 else "{}"),
	}
	_inbox.append(ok_resp)
	response_received.emit(ok_resp)


static func _parse_json(text: String) -> Dictionary:
	var parsed: Variant = JSON.parse_string(text.strip_edges())
	return parsed if typeof(parsed) == TYPE_DICTIONARY else {}


# ---------------------------------------------------------------- 发请求

## _busy 锁的获取：等待不超过 _BUSY_STEAL_MSEC（僵尸锁超时抢占），返回本次占用令牌。
## 令牌用于 request/request_batch 的收尾：只有令牌仍然匹配才清 _busy，
## 防止"被杀协程的兜底返回 / 慢请求超时返回"误清新请求的锁。
func _acquire_busy() -> int:
	var wait_start := Time.get_ticks_msec()
	while _busy:
		if Time.get_ticks_msec() - wait_start > _BUSY_STEAL_MSEC:
			break
		await get_tree().process_frame
	_busy = true
	_busy_token += 1
	return _busy_token


## 对应 _acquire_busy 的收尾：仅当令牌仍归属本协程时清锁（防误清新请求）。
func _release_busy(token: int) -> void:
	if token == _busy_token:
		_busy = false


## 连接过渡统一调用：连接已被替换 / 断开时，任何仍在飞或残留的请求协程都属于旧连接，
## 直接升级令牌并把锁让出来（旧协程收尾时令牌不匹配，不会误清新流水）。
func _release_busy_on_reconnect() -> void:
	_busy_token += 1
	_busy = false


## 发送一条请求并等待对应响应（await）。返回统一结构的 Dictionary。
##
## 返回：{kind, ok, action, code, message, data}
## 网络层错误用伪 code：DISCONNECTED / NETWORK_ERROR / TIMEOUT。
## _busy 只是"上次请求的生命周期标志"：协程被杀（场景切换 / 节点释放）时会滞留成
## 僵尸锁，所以锁等待不能无限自旋（_acquire_busy 超时抢占），连接过渡也必须清锁。
func request(action: String, action_data := "", device_hex := "", user_id := "") -> Dictionary:
	var token := await _acquire_busy()
	var resp := await _request_once(action, action_data, device_hex, user_id)
	_release_busy(token)
	return resp


func _request_once(action: String, action_data: String, device_hex: String, user_id: String) -> Dictionary:
	if not is_connected_to_server():
		return _fake_fail("DISCONNECTED", "未连接到服务器")

	_inbox.clear()
	var sent_usec := Time.get_ticks_usec()
	var packet := build_packet(action, action_data, device_hex, user_id)
	var err := _peer.put_data(packet)
	if err != OK:
		return _fake_fail("NETWORK_ERROR", "发送失败（错误码 %d）" % err)

	var deadline := Time.get_ticks_msec() + int(timeout_sec * 1000.0)
	var got_any_frame := false
	while Time.get_ticks_msec() < deadline:
		if not _inbox.is_empty():
			var resp: Dictionary = _inbox.pop_front()
			# 已经超时丢掉的老响应不归本次请求，继续等
			var resp_action := str(resp.get("action", ""))
			if resp_action == action or resp_action == "-":
				# 只有真拿到服务端的回复才算一次往返（本地伪失败不计）。
				if str(resp.get("kind", "")) != "NETWORK_ERROR":
					_record_rtt(sent_usec)
				return resp
			got_any_frame = true
			continue
		if not is_connected_to_server():
			return _fake_fail("DISCONNECTED", "连接已断开")
		await get_tree().process_frame

	# 半开 TCP（对方无 RST 消亡 / 防火墙吞包）的特征：整个超时周期一个字节都没收到。
	# 这类连接 poll() 永远报 CONNECTED，光等永远发现不了；超时就强判死，
	# 撕掉连接并广播 connection_changed(false)，net_sync 收到后自动走断线重连。
	if not got_any_frame and is_connected_to_server():
		push_warning("请求 %s 超时且全程无响应，判定 TCP 半开，强制断开" % action)
		_force_disconnect()
	return _fake_fail("TIMEOUT", "服务器响应超时")


static func _fake_fail(code: String, message: String) -> Dictionary:
	return {"kind": "FAIL", "ok": false, "action": "", "code": code, "message": message, "data": {}}


## 发送一条批量请求（v1.3）：一条报文携带多个动作，服务端按序返回多帧。
## calls 形如 [["state","1&2&3&4"], ["peers",""]]。返回与 calls 等长的响应数组：
## 服务端只回了一帧（报文级错误）时，末尾会补成**同一条错误码**（不是全部 TIMEOUT）。
## 锁等待与 request 同规则：僵尸锁超时抢占（_acquire_busy），令牌化收尾。
func request_batch(calls: Array, device_hex := "", user_id := "") -> Array:
	var token := await _acquire_busy()
	var res := await _request_batch_once(calls, device_hex, user_id)
	_release_busy(token)
	return res


func _request_batch_once(calls: Array, device_hex: String, user_id: String) -> Array:
	var n := calls.size()
	if not is_connected_to_server():
		return _fill_fails(n, "DISCONNECTED", "未连接到服务器")

	_inbox.clear()
	var sent_usec := Time.get_ticks_usec()
	var packet := build_packet("", "", device_hex, user_id, calls)
	var err := _peer.put_data(packet)
	if err != OK:
		return _fill_fails(n, "NETWORK_ERROR", "发送失败（错误码 %d）" % err)

	var deadline := Time.get_ticks_msec() + int(timeout_sec * 1000.0)
	var out: Array = []
	var aborted := false
	while out.size() < n and not aborted and Time.get_ticks_msec() < deadline:
		while not _inbox.is_empty() and out.size() < n:
			var frame: Dictionary = _inbox.pop_front()
			out.append(frame)
			# 报文级失败：服务端只回这一帧（action 还可能是第一个动作名），别死等其它帧
			if not bool(frame.get("ok", false)) and BATCH_FATAL_CODES.has(str(frame.get("code", "")).strip_edges()):
				aborted = true
				break
		if out.size() >= n or aborted:
			break
		if not is_connected_to_server():
			break
		await get_tree().process_frame
	if out.size() == n:
		_record_rtt(sent_usec)
		return out
	# 半开 TCP（对方无 RST 消亡）：整个超时周期一个帧都没收到，与单请求同规则强判死，
	# 广播 connection_changed(false) 让 net_sync 走断线重连（收到过帧的报文级错误不算）。
	if out.is_empty() and is_connected_to_server():
		push_warning("批量请求超时且全程无响应，判定 TCP 半开，强制断开")
		_force_disconnect()
	# 报文级错误（token 失效 / 哈希不符 / 版本不认）会让服务端只回一帧：
	# 把缺的补成**同一个错误码**，上层才能按真实原因处理（否则会误判成超时）。
	var code := "TIMEOUT"
	var message := "批量响应不足（服务端可能只回了一帧）"
	if not out.is_empty():
		var first: Dictionary = out[0]
		if not bool(first.get("ok", false)) and str(first.get("code", "")) != "":
			code = str(first.get("code", ""))
			message = str(first.get("message", ""))
			if message == "":
				message = "整批请求被服务端拒绝"
	while out.size() < n:
		out.append(_fake_fail(code, message))
	return out


static func _fill_fails(n: int, code: String, message: String) -> Array:
	var arr: Array = []
	for _i in n:
		arr.append(_fake_fail(code, message))
	return arr


# ---------------------------------------------------------------- 组包

## 按协议 v1.3 拼一条 4 行报文。
## 联合哈希对「第 1 行原文 + \n + 第 2 行原文 + \n + 第 3 行原文」逐字节计算，不要 strip。
## 第 3 行带 token 时是 3 段（`<token> | <device> | <user>`），
## 没 token 时退回 v1.1 的 2 段（`<device> | <user>`），服务端两种都认。
## 传了 calls（[[a,d],…]）时第 2 行为批量格式 `a1|d1;;a2|d2`。
func build_packet(action: String, action_data: String, device_hex: String, user_id: String, calls: Array = []) -> PackedByteArray:
	var ts := int(Time.get_unix_time_from_system())
	var head := "%s | %s | %d | %s | %s | %s | %s" % [
		MAGIC, PROTOCOL_VERSION, ts, ENCRYPTION,
		_client_version, _platform, _locale,
	]
	var body1 := _join_batch(calls) if not calls.is_empty() else "%s | %s" % [action, action_data]
	var body2 := "%s | %s" % [device_hex, user_id]
	if session_token != "":
		body2 = "%s | %s | %s" % [session_token, device_hex, user_id]
	# v1.3 联合哈希：覆盖「请求头 + 正文两行」
	var digest := sha256_hex(head + "\n" + body1 + "\n" + body2)
	return (head + "\n" + body1 + "\n" + body2 + "\n" + digest + " | " + digest + "\n").to_utf8_buffer()


## 把 [[a1,d1],[a2,d2],…] 拼成第 2 行的批量正文 `a1 | d1;;a2 | d2`。
static func _join_batch(calls: Array) -> String:
	var parts: PackedStringArray = []
	for c in calls:
		parts.append("%s | %s" % [c[0], c[1]])
	return ";;".join(parts)


static func sha256_hex(text: String) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(text.to_utf8_buffer())
	return ctx.finish().hex_encode()
