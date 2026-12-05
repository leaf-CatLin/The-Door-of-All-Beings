extends Node
## 业务层：把协议动作包成 GDScript 方法，并维护「本机设备 / 当前账号」状态。
##
## 协议 v1.4（规范见 server-socket/protocol.md 与 flows.md；报文格式沿用 v1.3）：
##   * 一条 TCP 长连接，服务端**不再主动推送**：世界/在线数据由 net_sync 按自选频率拉取；
##   * 设备标识由**服务端签发**（客户端不持密钥），拿到后原样存在本地；
##   * user_id 由**服务端生成**，注册提交 `<user_name>&<race>&<player_id>`；
##   * player_id 是**本机生成的 UUID**，服务端另存一份做本地标识；
##   * 会话 Token 随首个 hello 响应下发，本层采纳后交给 TcpClient 自动携带；
##   * Token 失效（SESSION_TOKEN_EXPIRED）由 _call 统一重登重试。
##
## v1.4 新增（§11 / §12 冻结契约，客户端这一半）：
##   * **坐标基准 = 头部**：login 回写的 pos_*、peers 每行的 pos_*、state 上报都是头部中心，
##     脚底 = 头 − HEAD_OFFSET_Y(1.65m)。本层只负责把坐标原样交给 net_sync，
##     换算在 player_fp.teleport_head_to() / head_world_position() 里做。
##   * hello 响应新增 `coord_base` / `hitboxes` / `attack_cone_deg`，本层存下并对表告警。
##   * `attack` 响应新增 `part` / `multiplier` / `damage` / `killer_red` / `victim_red`，
##     由 attack() 解析成 UI 能直接用的字段（含一句中文提示）。
##   * `state` 响应新增 `red`；peers 每行新增 `red` / `coord_base`（红名表现见 §12）。
##   * 4.1.1：hello 追加能力位 `aim_pitch`；`state` payload 追加**可选第 9 段** `pitch`
##     （瞄准俯仰角，度，抬头为正；8 段语义不变，老服务端会忽略这一段）。
##   * v4.2：世界聊天（§13）—— `send_msg`（发送，服务端**参与校验并落库**）/
##     `messages`（`since_id` 游标增量拉取；本层维护 chat_cursor / chat_messages），
##     聊天也走 v1.3 拉取模型，服务端不推送；见 send_chat() / fetch_chat()。

const TcpClient = preload("res://code/net/tcp_client.gd")
const NetConfig = preload("res://code/net/net_config.gd")
const AccountStore = preload("res://code/StartCreen/account_store.gd")

## HTTP 发现请求超时（秒）。
## 冷启动第一发 TLS 握手偶尔会慢（主线程正在载启动动画），给足余量；
## 真正的兜底是下面的重试与「失败不阻塞」的回退直连。
const DISCOVER_TIMEOUT := 8.0
## 发现请求最多尝试几次（含首次）。实测冷启动首次约 1/3 概率立即 `RESULT_TIMEOUT(13)`，
## 隔一小会儿重发几乎必成，所以重试比回退直连（白等 6s）划算得多。
const DISCOVER_MAX_ATTEMPT := 2
## 两次发现尝试之间的间隔（秒）。
const DISCOVER_RETRY_DELAY := 0.5

## 进程级发现结果缓存（静态成员本就只有一份，但显式声明意图）。
## 为什么需要：`userDOM`（登录页）与 `race`（种族页）各自 `new()` 一个 GameApi，
## 两个实例会在启动后几秒内**各发一次**发现请求；冷启动时两个 TLS 握手挤在一起，
## Godot 的 HTTPRequest 会偶发 `RESULT_TIMEOUT(13)`（实测 3 次里 2 次失败），
## 然后白白回退直连。缓存让第二个实例直接复用第一个的结果，省掉一次握手与 6 秒等待。
static var _discover_cache: Dictionary = {}

## 坐标基准（§11.1）：协议里所有位置字段都是**头部中心**。
const COORD_BASE_HEAD := "head"
## 头部中心相对脚底的高度（m），§11.1 契约值。只在提示 / 校验里用，
## 真正的换算在 player_fp.gd 与 net_sync.gd（远端代理）里做。
const HEAD_OFFSET_Y := 1.65

## 登录状态变化。
## v1.3 起服务端**不再主动推送**：世界快照与玩家上下线全部由 net_sync 主动拉取，
## 所以这里没有 world_pushed / event_pushed 这类「被动接收」信号了。
signal authenticated_changed(authenticated: bool)

## 本机设备 ID（hex，1024 字节 → 2048 字符）。
var device_hex := ""
## 服务端已签发的设备对应的账号（可能为空，表示这台设备还没注册过）。
var bound_account: Dictionary = {}

var user_id := ""
var user_name := ""
var authenticated := false

## 玩家身份（register / login 响应里回显）。
## `player_id` 是**本机生成的 UUID**（v1.2 引入，v1.3 沿用），服务端拿它做本地标识；
## `player_name` 是游戏内显示名；`race` 是种族 key。
var player_id := ""
var player_name := ""
var race := ""

## 登录校验文件哈希（v1.2 引入的可选字段，v1.3 沿用）。**默认空 = 不参与校验**：
## 服务端会把首次提交的值钉在库里，之后不一致就拒登（FILE_HASH_MISMATCH），
## 客户端一升级就会把自己锁在外面，所以默认不开。
var file_hash := ""

## 最近一次 `state` 响应回写的行修订号（服务端的 player.rev）。
var state_rev := 0

## 服务端权威自身状态（state 响应）：hp / hp_max / spirit / level / kills / deaths /
## dying / dying_remaining / spectating / spectator_remaining / pos_* / yaw / red / coord_base。
## v1.4 §12：`red` 是本机红名标记（HUD 徽标读它）。
## HUD 与濒死/旁观逻辑都读这里。
var self_state: Dictionary = {}

## hello 回的下发口径（§11.1）：坐标基准 / 是否启用 11 部位命中 / 攻击扇形角。
## 客户端本地也按 head + 11 盒实现，这里存下来用于对表与告警（不是开关）。
var coord_base := ""
var hitboxes_enabled := false
var attack_cone_deg := 60.0
## 能力位（服务端 4.1.1 / §11.3）：服务端是否读懂 `state` 第 9 段 `pitch` 并按**3D 前向**判命中。
## 缺省 false = 老服务端只看 yaw；此时本机照样把 pitch 发出去（多一段可选字段，老服务端会忽略）。
var aim_pitch_enabled := false

## 最近一次 `attack` 的解析结果（结构见 parse_attack()）。
## HUD / net_sync 不方便拿返回值时读它。
var last_attack: Dictionary = {}

## 服务端下发的可用种族（races 动作），每项 {key, name, dev_only}。
var races: Array = []
## 上一次 `world` 拉到的世界元信息与修订号（服务端新增的 `world` 字段）。
var world_meta: Dictionary = {}
var world_rev := 0

## 世界聊天（服务端 v4.2 / §13）：本地已收到的最新一条消息 id（拉取游标）。
## 初始 0 = 从头拉；每次 `messages` 响应用它回显的 `since_id` 更新。
var chat_cursor := 0
## 最近一次拉回的聊天行（只读缓存，HUD 渲染用）。
var chat_messages: Array = []

## hello 拿到的服务端信息。
var server_version := ""
var protocol_version := ""
## v1.3：服务端不再主动推送，hello 回的 `push_hz` 恒为 0（字段为兼容保留），仅用于展示。
var push_hz := 0.0
var user_name_max_len := AccountStore.USER_NAME_MAX_LEN

## 发现接口（机器A）解析出的 TCP 游戏服地址（机器B）；连上后记录，供展示/重连。
var endpoint_host := ""
var endpoint_port := 0

## 登录响应带回的「上次退出位置」（服务器存档坐标）；net_sync 进世界时据此把本机玩家放到原位。
var spawn_position := Vector3.ZERO
var spawn_yaw := 0.0
var has_spawn := false

## 最近一次失败的友好说明（给 UI 用）。
var last_error := ""

## 底层协议客户端实例。故意不写类型标注（它是自定义脚本，静态类型成 Node 会报找不到成员）。
var _tcp = null


func _ready() -> void:
	_tcp = TcpClient.new()
	_tcp.name = "TcpClient"
	add_child(_tcp)
	# v1.3：服务端不再下发任何 PUSH 帧，故不订阅 tcp_client.pushed
	# （该信号与 _absorb_push_token 仅为兼容 1.2 及更早的服务端而保留）。


func tcp():
	return _tcp


func is_connected_to_server() -> bool:
	return _tcp != null and _tcp.is_connected_to_server()


# ---------------------------------------------------------------- 握手

## 建连 + hello。失败时 last_error 有原因。
## 先向 HTTP 发现服务（机器A）问到 TCP 游戏服地址（机器B）再连；发现失败时回退直连默认值。
func connect_and_hello() -> bool:
	last_error = ""
	var host := ""
	var port := 0
	var disc := await _discover_tcp_endpoint()
	if bool(disc.get("ok", false)):
		host = str(disc.get("host", ""))
		port = int(disc.get("port", 0))
		endpoint_host = host
		endpoint_port = port
		print("发现接口解析到 TCP 游戏服 %s:%d" % [host, port])
	else:
		push_warning("发现接口不可用（%s），回退直连默认地址" % str(disc.get("error", "")))
		host = NetConfig.host()
		port = NetConfig.port()
	if host == "" or port <= 0:
		last_error = "没有可用的服务器地址"
		return false

	if not await _tcp.connect_to(host, port):
		last_error = "无法连接服务器 %s:%d" % [host, port]
		return false

	var res: Dictionary = await _call("hello")
	if not bool(res.get("ok", false)):
		last_error = _explain(res, "服务器握手失败")
		return false

	var data: Dictionary = res.get("data", {})
	server_version = str(data.get("server_version", ""))
	protocol_version = str(data.get("protocol_version", ""))
	push_hz = float(data.get("push_hz", 0))
	user_name_max_len = int(data.get("user_name_max_len", user_name_max_len))
	# v1.4 §11.1：服务端声明自己的坐标基准与命中能力，客户端口径必须一致（否则整体偏 1.65m）
	coord_base = str(data.get("coord_base", "")).strip_edges()
	hitboxes_enabled = bool(data.get("hitboxes", false))
	attack_cone_deg = float(data.get("attack_cone_deg", attack_cone_deg))
	# 4.1.1 能力位：服务端是否按 3D 前向（yaw + pitch）判命中（§11.3）
	aim_pitch_enabled = bool(data.get("aim_pitch", false))
	if coord_base != "" and coord_base != COORD_BASE_HEAD:
		push_warning("服务端坐标基准是 %s，客户端按 %s 上报，位置会整体偏移 %.2f 米" % [
			coord_base, COORD_BASE_HEAD, HEAD_OFFSET_Y,
		])
	print("服务端能力：坐标基准 %s / 命中盒 %s / 朝向锥 %.0f° / 俯仰瞄准 %s" % [
		coord_base if coord_base != "" else COORD_BASE_HEAD,
		"开" if hitboxes_enabled else "关",
		attack_cone_deg,
		"开（state 第 9 段 pitch）" if aim_pitch_enabled else "关（老服务端只看 yaw）",
	])
	# v1.3：会话 Token 随首个 hello 响应下发，存下后后续请求自动携带
	_adopt_session_token(data)
	return true


## 本地设备：没有就申一张，有就拿去确认（顺带拿回已绑定账号）。
func ensure_device() -> bool:
	last_error = ""
	var cached := AccountStore.read_device_id()
	device_hex = cached
	bound_account.clear()

	var res: Dictionary = await _call("device", "", device_hex)
	if not bool(res.get("ok", false)):
		# 本地存的 ID 已被服务端否掉（换了密钥 / 写坏了）：丢掉重领一张
		if str(res.get("code", "")) == "BAD_DEVICE_ID" and cached != "":
			push_warning("本地设备标识已失效，重新申领")
			AccountStore.clear_device_id()
			device_hex = ""
			res = await _call("device", "", "")
		if not bool(res.get("ok", false)):
			last_error = _explain(res, "无法获取设备标识")
			return false

	var data: Dictionary = res.get("data", {})
	var issued := str(data.get("device_id", "")).strip_edges()
	if issued == "":
		last_error = "服务端未返回设备标识"
		return false
	device_hex = issued
	if issued != cached:
		AccountStore.write_device_id(issued)

	var account: Variant = data.get("account", null)
	if typeof(account) == TYPE_DICTIONARY:
		var dict: Dictionary = account
		if str(dict.get("user_id", "")) != "":
			bound_account = dict
	return true


# ---------------------------------------------------------------- 账号

## 本机 player_id（UUID）：注册时要交给服务端，没有就当场生成并落盘。
func ensure_player_id() -> String:
	var pid := AccountStore.ensure_player_id()
	if pid == "":
		push_warning("无法生成 / 保存本机 player_id，注册将退化为由服务端回填 user_id")
	return pid


## 名称查重（v1.2 引入、v1.3 沿用；注册前调）。
## 返回统一响应结构；可用性看 `data.available`，原因看 `data.reason`（taken / invalid）。
## 老服务端没有这个动作时会回 UNKNOWN_ACTION —— 调用方应当当作「查不了，直接进注册」。
func check_name(candidate: String) -> Dictionary:
	return await _call("check_name", candidate.strip_edges(), device_hex)


## 注册。payload 为 `<user_name>&<race>&<player_id>`（第三段是本机 UUID，v1.2 起）。
## `race` 缺省时用本机保存的种族。
func register(new_user_name: String, new_race := "") -> Dictionary:
	var chosen := new_race.strip_edges()
	if chosen == "":
		chosen = AccountStore.read_race()
	var pid := ensure_player_id()
	var payload := "%s&%s&%s" % [new_user_name, chosen, pid]
	var res: Dictionary = await _call("register", payload, device_hex)
	if bool(res.get("ok", false)):
		var data: Dictionary = res.get("data", {})
		_remember_player(data)
		_adopt_session_token(data)
		_mark_authenticated(str(data.get("user_id", "")), str(data.get("user_name", new_user_name)))
		if race != "":
			AccountStore.write_race(race)
	return res


func login(login_user_id: String) -> Dictionary:
	var res: Dictionary = await _login_no_retry(login_user_id, device_hex)
	if bool(res.get("ok", false)):
		var data: Dictionary = res.get("data", {})
		_mark_authenticated(str(data.get("user_id", login_user_id)), str(data.get("user_name", "")))
		_apply_spawn(data)
	return res


## 真正发 `login` 的那一层（不重试）。
## payload 是 JSON（v1.2 起）：`{"player_id", "file_hash"}`；
## 协议里的 `player_id` 在登录语境下就是服务端的 `user_id`（见 flows.md §8）。
## `file_hash` 为空时不写这个键 —— 服务端按「不参与校验」处理。
func _login_no_retry(login_user_id: String, device: String) -> Dictionary:
	var payload := {"player_id": login_user_id.strip_edges().to_upper()}
	if file_hash != "":
		payload["file_hash"] = file_hash
	var res: Dictionary = await _tcp.request("login", JSON.stringify(payload), device, "")
	if bool(res.get("ok", false)):
		var data: Dictionary = res.get("data", {})
		_remember_player(data)
		_adopt_session_token(data)
	return res


## HTTP 发现：GET NetConfig.endpoint_url()（机器A），解析出 TCP 游戏服地址（机器B）。
## 成功 {ok:true, host, port, ...}；失败 {ok:false, error}。发现只走 HTTP，不参与后续 TCP 报文。
##
## 两层保护（实测：冷启动首次 TLS 握手约 1/3 概率立即返回 `RESULT_TIMEOUT(13)`，
## 而重试几乎必成。失败重试的总代价只有几十毫秒，远小于回退直连要白等满 6 秒）：
##   1. **进程级缓存**：userDOM 与 race 各 new 一个 GameApi，第二个实例直接复用结果；
##   2. **失败重试**：单次失败后隔 `DISCOVER_RETRY_DELAY` 秒重发，最多 `DISCOVER_MAX_ATTEMPT` 次。
## 注意：重试期间只允许一次请求在飞（串行），避免多个 TLS 握手互相干扰。
func _discover_tcp_endpoint() -> Dictionary:
	var url := NetConfig.endpoint_url()
	var cached: Variant = _discover_cache.get(url, null)
	if typeof(cached) == TYPE_DICTIONARY and bool((cached as Dictionary).get("ok", false)):
		return (cached as Dictionary).duplicate(true)

	# 串行重试：一次失败只重发，不并发（并发 TLS 正是抖动的来源之一）。
	var last: Dictionary = {"ok": false, "error": "未发起"}
	for attempt in range(DISCOVER_MAX_ATTEMPT):
		last = await _discover_once(url)
		if bool(last.get("ok", false)):
			# 成功一次就记住：同进程的另一个 GameApi 实例直接复用，不再重复握手。
			_discover_cache[url] = last.duplicate(true)
			return last
		if attempt < DISCOVER_MAX_ATTEMPT - 1:
			print("发现接口第 %d 次失败（%s），%.1f 秒后重试" % [
				attempt + 1, str(last.get("error", "")), DISCOVER_RETRY_DELAY,
			])
			await get_tree().create_timer(DISCOVER_RETRY_DELAY).timeout
	return last


## 发一次发现请求（不做缓存与重试）。成功 {ok:true, host, port, ...}，失败 {ok:false, error}。
func _discover_once(url: String) -> Dictionary:
	var req := HTTPRequest.new()
	req.timeout = DISCOVER_TIMEOUT
	add_child(req)
	# request_completed 有多个参数；await 信号只能拿到首个，故用一次性 lambda 捕获全部。
	var captured := {"done": false, "result": -1, "code": 0, "body": PackedByteArray()}
	req.request_completed.connect(func(result, code, _headers, body):
		captured["done"] = true
		captured["result"] = result
		captured["code"] = code
		captured["body"] = body
	, CONNECT_ONE_SHOT)
	var err := req.request(url, [], HTTPClient.METHOD_GET)
	if err != OK:
		req.queue_free()
		return {"ok": false, "error": "发起发现请求失败（%d）" % err}
	# 帧轮询等待完成信号（lambda 已捕获参数），带超时兵底。
	var deadline_ms := Time.get_ticks_msec() + int((DISCOVER_TIMEOUT + 2.0) * 1000.0)
	while not bool(captured["done"]) and is_instance_valid(req) and Time.get_ticks_msec() < deadline_ms:
		await get_tree().process_frame
	var done := bool(captured["done"])
	if is_instance_valid(req):
		req.queue_free()
	if not done:
		return {"ok": false, "error": "发现请求超时"}
	if int(captured["result"]) != HTTPRequest.RESULT_SUCCESS:
		return {"ok": false, "error": "发现请求失败（结果码 %d）" % int(captured["result"])}
	var code := int(captured["code"])
	if code != 200:
		return {"ok": false, "error": "发现接口返回 HTTP %d" % code}
	var parsed: Variant = JSON.parse_string((captured["body"] as PackedByteArray).get_string_from_utf8())
	if typeof(parsed) != TYPE_DICTIONARY:
		return {"ok": false, "error": "发现响应不是合法 JSON"}
	var data: Dictionary = parsed
	var host := ""
	var port := 0
	var tcp: Variant = data.get("tcp", null)
	if typeof(tcp) == TYPE_DICTIONARY:
		host = str(tcp.get("host", "")).strip_edges()
		port = int(tcp.get("port", 0))
	if host == "":
		host = str(data.get("host", "")).strip_edges()
		port = int(data.get("port", 0))
	if host == "" or port <= 0:
		return {"ok": false, "error": "发现响应缺少合法的 tcp host/port"}
	var result := {
		"ok": true, "host": host, "port": port,
		"service_version": str(data.get("service_version", "")),
		"protocol_version": str(data.get("protocol_version", "")),
	}
	# 成功一次就记住：同进程的另一个 GameApi 实例（userDOM / race）直接复用，不再重复握手。
	_discover_cache[url] = result.duplicate(true)
	return result


## 响应里回显的 `session_token` 存一份（reset 后靠它取回可用值）。
func _adopt_session_token(data: Dictionary) -> void:
	if _tcp == null:
		return
	var token := str(data.get("session_token", "")).strip_edges()
	if token != "":
		_tcp.adopt_token(token)


func logout() -> Dictionary:
	var res: Dictionary = await _call("logout")
	if bool(res.get("ok", false)):
		user_id = ""
		user_name = ""
		player_id = ""
		player_name = ""
		# 服务端 logout 会把本连接的 token 作废；本地必须同步清掉，
		# 否则下一条请求带着旧 token 会被回 SESSION_TOKEN_EXPIRED。
		if _tcp != null:
			_tcp.clear_token()
		set_authenticated(false)
	return res


## 从 register / login 的响应里记下玩家身份（旧版服务端没有这三个字段，缺了就保持原值）。
func _remember_player(data: Dictionary) -> void:
	if data.has("player_id"):
		player_id = str(data.get("player_id", "")).strip_edges()
	if data.has("player_name"):
		player_name = str(data.get("player_name", "")).strip_edges()
	if data.has("race"):
		race = str(data.get("race", "")).strip_edges()


## 从 login 响应里读回自身存档坐标（服务端 v1.4 §11.1：`pos_*` 是**头部中心**）。
## 旧服务端不带这些字段时 has_spawn=false，客户端保持场景默认出生点。
## 换算（脚底 = 头 − 1.65m）由 net_sync → player_fp.teleport_head_to() 负责，本层原样保留。
func _apply_spawn(data: Dictionary) -> void:
	if not data.has("pos_x"):
		has_spawn = false
		return
	spawn_position = Vector3(
		float(data.get("pos_x", 0.0)),
		float(data.get("pos_y", 0.0)),
		float(data.get("pos_z", 0.0)),
	)
	spawn_yaw = float(data.get("yaw", 0.0))
	has_spawn = true


func whoami() -> Dictionary:
	return await _call("whoami")


func _mark_authenticated(new_user_id: String, new_user_name: String) -> void:
	user_id = new_user_id.strip_edges().to_upper()
	user_name = new_user_name.strip_edges()
	set_authenticated(true)
	if user_id != "" and user_name != "":
		AccountStore.write_account(user_name, user_id)


func set_authenticated(value: bool) -> void:
	if authenticated == value:
		return
	authenticated = value
	authenticated_changed.emit(value)


## 用本地账号静默重登（进入世界时用）。成功返回 true。
func login_with_saved_account() -> bool:
	var account := AccountStore.read_account()
	if account.is_empty():
		last_error = "本机没有已保存的账号"
		return false
	if not await connect_and_hello():
		return false
	if not await ensure_device():
		return false
	var res: Dictionary = await login(str(account.get("UserID", "")))
	if not bool(res.get("ok", false)):
		last_error = _explain(res, "登录失败")
		return false
	return true


# ---------------------------------------------------------------- 世界

## 上报自身状态。payload：`<x>&<y>&<z>&<yaw>[&hp][&state][&stamina][&mana][&pitch]`。
## **`x/y/z` 是头部中心**（§11.1；脚底 = 头 − 1.65m），取 player_fp.head_world_position()。
## 后五段都是可选的；本方法总是带满，方便服务端落库三围。第 9 段 `pitch` 是瞄准俯仰角
## （度，抬头为正，§4 / §11.3），缺省 0 = 水平，与旧服务端/旧客户端行为一致。
## （v1.3 起 net_sync 走 call_batch，真正在用的是下面的 state_payload() + apply_state_response()）
func send_state(
	pos: Vector3,
	yaw_degrees: float,
	hp := 100.0,
	state := "idle",
	stamina := 100.0,
	mana := 100.0,
	pitch_degrees := 0.0,
) -> Dictionary:
	var res: Dictionary = await _call(
		"state", state_payload(pos, yaw_degrees, hp, state, stamina, mana, pitch_degrees)
	)
	apply_state_response(res)
	return res


## 拼 `state` 动作的 payload（静态：批量请求也要用，不能依赖实例）。
## `pos` 必须是**头部世界坐标**（§11.1），不要传脚底，否则服务端整体低 1.65 米。
## 三围与动作词都由调用方决定，本函数只负责格式（保留两位 / 一位小数）。
## `pitch_degrees` 是**第 9 段**（4.1.1）：瞄准俯仰角，度，抬头为正，0 = 水平。
## 它只是**追加**在 8 段之后的可选字段，前 8 段格式与语义一个字节都没动。
static func state_payload(
	pos: Vector3,
	yaw_degrees: float,
	hp := 100.0,
	state := "idle",
	stamina := 100.0,
	mana := 100.0,
	pitch_degrees := 0.0,
) -> String:
	return "%.2f&%.2f&%.2f&%.1f&%.0f&%s&%.0f&%.0f&%.1f" % [
		pos.x, pos.y, pos.z, yaw_degrees, hp, state, stamina, mana, pitch_degrees,
	]


## 把 `state` 响应里的行修订号记下来（单发与批量共用同一条路径，保证 state_rev 不丢）。
func apply_state_response(res: Dictionary) -> void:
	if not bool(res.get("ok", false)):
		return
	var data: Dictionary = res.get("data", {})
	state_rev = int(data.get("rev", state_rev))
	if not data.has("hp"):
		return
	self_state = {
		"hp": float(data.get("hp", 0.0)),
		"hp_max": float(data.get("hp_max", 100.0)),
		"spirit": float(data.get("spirit", 0.0)),
		"level": int(data.get("level", 1)),
		"kills": int(data.get("kills", 0)),
		"deaths": int(data.get("deaths", 0)),
		"dying": bool(data.get("dying", false)),
		"dying_remaining": float(data.get("dying_remaining", 0.0)),
		"spectating": bool(data.get("spectating", false)),
		"spectator_remaining": float(data.get("spectator_remaining", 0.0)),
		"pos_x": float(data.get("pos_x", 0.0)),
		"pos_y": float(data.get("pos_y", 0.0)),
		"pos_z": float(data.get("pos_z", 0.0)),
		"yaw": float(data.get("yaw", 0.0)),
		# v1.4 §11.1 / §12：pos_* 是头部坐标；red 是本机红名（HUD 徽标读它）
		"red": bool(data.get("red", false)),
		"coord_base": str(data.get("coord_base", "")),
	}


## 取服务端裁定的可用种族（race.tscn 用；不需要登录）。
func fetch_races() -> Dictionary:
	var res: Dictionary = await _call("races")
	if bool(res.get("ok", false)):
		var data: Dictionary = res.get("data", {})
		var list: Variant = data.get("races", [])
		if typeof(list) == TYPE_ARRAY:
			races = list
	return res


## 近战攻击（服务端判定射程 / 冷却 / 朝向 / 部位，见 protocol.md §11.3 / §11.4）。
## 返回值仍是统一响应结构，另外把解析结果挂两处：
##   * `res["combat"]`：本次的解析字段（调用方拿到返回值就能直接用）；
##   * `last_attack`：同上（给拿不到返回值的调用方）。
## 解析字段：ok / code / text（一句中文提示）/ target / part / part_name / multiplier /
## damage / hp / hp_max / dying / dying_remaining / distance / killer_red / victim_red。
func attack(target_user_id: String) -> Dictionary:
	var res: Dictionary = await _call("attack", target_user_id.strip_edges())
	var info := parse_attack(res)
	last_attack = info
	res["combat"] = info
	return res


## 把 `attack` 响应解成 UI 能直接用的字段（纯解析、无副作用，方便复用 / 对表）。
## 成功帧按 §11.4 取 part / multiplier / damage / hp / dying / killer_red；
## 失败帧按 §11.3 的专用码（MISS / NOT_FACING / OUT_OF_RANGE）给中文原因，
## 未升级的服务端只会回 BAD_PAYLOAD + 中文 message，就退回 message。
func parse_attack(res: Dictionary) -> Dictionary:
	var info := {
		"ok": bool(res.get("ok", false)),
		"code": str(res.get("code", "")),
		"target": "",
		"part": "",
		"part_name": "",
		"multiplier": 1.0,
		"damage": 0.0,
		"hp": 0.0,
		"hp_max": 0.0,
		"dying": false,
		"dying_remaining": 0.0,
		"distance": 0.0,
		"killer_red": false,
		"victim_red": false,
		"text": "",
	}
	if not bool(info["ok"]):
		info["text"] = _explain_attack(res)
		return info
	var data: Dictionary = res.get("data", {})
	info["target"] = str(data.get("target", "")).strip_edges()
	var part := str(data.get("part", "")).strip_edges()
	info["part"] = part
	info["part_name"] = part_label(part)
	info["multiplier"] = float(data.get("multiplier", 1.0))
	info["damage"] = float(data.get("damage", 0.0))
	info["hp"] = float(data.get("hp", 0.0))
	info["hp_max"] = float(data.get("hp_max", 0.0))
	info["dying"] = bool(data.get("dying", false))
	info["dying_remaining"] = float(data.get("dying_remaining", 0.0))
	info["distance"] = float(data.get("distance", 0.0))
	info["killer_red"] = bool(data.get("killer_red", false))
	info["victim_red"] = bool(data.get("victim_red", false))
	info["text"] = _format_hit_text(info)
	return info


## 命中提示：「命中头部 ×2.0 50」（倍率 × 基础伤害 25，见 §11.2）。
func _format_hit_text(info: Dictionary) -> String:
	var part_name := str(info.get("part_name", ""))
	if part_name == "":
		# 服务端给了未知部位（契约里不会有）：至少把 key 原样显示出来，方便对表
		part_name = str(info.get("part", ""))
	if part_name == "":
		part_name = "目标"
	var text := "命中%s ×%.1f %s" % [
		part_name,
		float(info.get("multiplier", 1.0)),
		_format_damage(float(info.get("damage", 0.0))),
	]
	if bool(info.get("dying", false)):
		var remaining := float(info.get("dying_remaining", 0.0))
		text += " · 目标濒死" if remaining <= 0.0 else " · 目标濒死（剩余 %.1f 秒）" % remaining
	return text


## 伤害去掉没意义的小数：50.0 → 50，37.5 → 37.5（服务端已经把结果取整到 0.1）。
static func _format_damage(value: float) -> String:
	if absf(value - roundf(value)) < 0.05:
		return "%d" % int(roundf(value))
	return "%.1f" % value


## 攻击失败的一句中文原因（§11.3 的服务端权威判定）。
func _explain_attack(res: Dictionary) -> String:
	var code := str(res.get("code", ""))
	match code:
		"MISS":
			return "没打中：射程内擦空了"
		"NOT_FACING":
			return "没打中：要先正对目标（攻击扇形 60°）"
		"OUT_OF_RANGE":
			return "没打中：目标超出 3 米射程"
	var message := str(res.get("message", "")).strip_edges()
	if message != "":
		return message
	return "攻击失败"


## 部位 key → 中文名。与 §11.2 的 11 个 part 一一对应（两侧固定 `_l` / `_r`）。
static func part_label(part: String) -> String:
	match part:
		"head":
			return "头部"
		"neck":
			return "颈部"
		"torso":
			return "躯干"
		"upper_arm_l":
			return "左上臂"
		"upper_arm_r":
			return "右上臂"
		"forearm_l":
			return "左小臂"
		"forearm_r":
			return "右小臂"
		"thigh_l":
			return "左大腿"
		"thigh_r":
			return "右大腿"
		"shin_l":
			return "左小腿"
		"shin_r":
			return "右小腿"
	return ""



## 复活类治疗：把濒死窗口里的队友拉起来。
func revive(target_user_id: String) -> Dictionary:
	return await _call("revive", target_user_id.strip_edges())


## 拉一次在线玩家快照（v1.3：取代服务端 PUSH）。
func fetch_peers() -> Dictionary:
	return await _call("peers")


## 拉世界快照。响应比旧版多了 `world` 元信息（名称 / 种子 / rev）。
func fetch_world() -> Dictionary:
	var res: Dictionary = await _call("world")
	if bool(res.get("ok", false)):
		var data: Dictionary = res.get("data", {})
		world_rev = int(data.get("world_rev", world_rev))
		var meta: Variant = data.get("world", null)
		if typeof(meta) == TYPE_DICTIONARY:
			world_meta = meta
	return res


func upsert_item(item_id: String, kind: String, pos: Vector3, yaw_degrees: float, state := "idle") -> Dictionary:
	var payload := "%s&%s&%.2f&%.2f&%.2f&%.1f&%s" % [
		item_id, kind, pos.x, pos.y, pos.z, yaw_degrees, state,
	]
	return await _call("item", payload)


## 发送一条世界聊天（服务端 v4.2 / §13：参与校验并**落库**，不是本地回显）。
## body 会先按服务端上限 200 字截断；返回服务端回执字典。
func send_chat(text: String) -> Dictionary:
	var body := str(text).strip_edges()
	if body == "":
		return {"ok": false, "code": "BAD_PAYLOAD", "message": "消息不能为空"}
	# 掐掉服务端也会截断的部分，客户端先剪一刀省流量（服务端仍会再裁一次兜底）
	var cap := 200
	if body.length() > cap:
		body = body.substr(0, cap)
	return await _call("send_msg", body)


## 增量拉取世界聊天（服务端 v4.2 / §13）：只拿 `chat_cursor` 之后的新消息。
## 成功时调用 apply_chat_response() 把新消息**追加**进 chat_messages（最多 200 条）
## 并推进游标；重复调用就是纯增量，不会重复吞同一条。
func fetch_chat() -> Dictionary:
	var res: Dictionary = await _call("messages", str(chat_cursor))
	if bool(res.get("ok", false)):
		apply_chat_response(res)
	return res


## 把一条 `messages` 响应的数据落进本层（游标推进 + 缓存追加）。
## 两条路径共用：单发 fetch_chat()，以及 net_sync 主循环把 `messages`
## 拼进批量后回调它 —— 二者行为必须一致，否则批量路径会漏推进游标、每轮重拉。
func apply_chat_response(res: Dictionary) -> void:
	var data: Dictionary = res.get("data", {})
	var incoming: Array = data.get("messages", [])
	if not incoming.is_empty():
		chat_messages.append_array(incoming)
		if chat_messages.size() > 200:
			chat_messages = chat_messages.slice(chat_messages.size() - 200)
	chat_cursor = int(data.get("since_id", chat_cursor))


func ping() -> Dictionary:
	return await _call("ping")


## 网络往返耗时（毫秒，指数平滑）；-1 表示还没测到（未连接 / 无样本）。
func latency_ms() -> float:
	return -1.0 if _tcp == null else float(_tcp.avg_rtt_ms)


## 最近一次往返耗时（毫秒，未平滑）；-1 表示还没测到。
func last_latency_ms() -> float:
	return -1.0 if _tcp == null else float(_tcp.last_rtt_ms)


## 世界名（来自 `world` 动作的元信息），没拿到就返回空串。
func world_name() -> String:
	return str(world_meta.get("name", ""))


## 本连接的会话 Token（v1.3 随首个 hello 响应下发；空串 = 未拿到 / 已作废）。
func session_token() -> String:
	return "" if _tcp == null else str(_tcp.session_token)


# ---------------------------------------------------------------- 内部

## 登录前带上设备（服务端要靠它认人），登录后就不再重复传 2KB 的 hex。
## v1.3：token 由 TcpClient 自动带上（随 hello 下发）；token 失效时这里会自动重登并重试一次。
func _call(action: String, action_data := "", override_device := "") -> Dictionary:
	var device := ""
	if not authenticated:
		device = override_device if override_device != "" else device_hex
	var res: Dictionary = await _tcp.request(action, action_data, device, "")
	if str(res.get("code", "")) != "SESSION_TOKEN_EXPIRED":
		return res
	return await _retry_after_token_reset(action, action_data)


## 拿到 SESSION_TOKEN_EXPIRED：清 token → 重登换新 token → 重试原请求（只重试一次）。
## 服务端的 token 校验在 dispatch 之前，所以被拒的请求没有副作用，重试是安全的。
func _retry_after_token_reset(action: String, action_data: String) -> Dictionary:
	push_warning("会话 Token 已失效，重新登录后重试：%s" % action)
	if _tcp != null:
		_tcp.clear_token()
	var device := device_hex
	if user_id != "" and device != "":
		var relog: Dictionary = await _login_no_retry(user_id, device)
		if not bool(relog.get("ok", false)):
			last_error = _explain(relog, "会话已失效，请重新登录")
			return relog
		device = ""
	return await _tcp.request(action, action_data, device, "")


## 发送一条**批量**请求（协议 v1.3）：一条报文带多个动作，服务端按序回多帧。
## calls 形如 [["state", payload], ["peers", ""]]，返回与 calls 等长的响应数组（顺序一致）。
## 身份注入与 Token 失效重试跟 _call 走同一套规则；每一帧的含义由调用方自己解释。
func call_batch(calls: Array) -> Array:
	if calls.is_empty():
		return []
	var device := ""
	if not authenticated:
		device = device_hex
	var results: Array = await _tcp.request_batch(calls, device, "")
	if not _batch_token_expired(results):
		return results
	return await _retry_batch_after_token_reset(calls)


## 批量响应里是否出现了 Token 失效（报文级错误：服务端只会回一帧，其余被补成同一码）。
## BAD_SESSION_TOKEN 也算：token 形状不对（非 32 位 hex），重登拿一张新的就能救回来。
func _batch_token_expired(results: Array) -> bool:
	for res in results:
		if typeof(res) != TYPE_DICTIONARY:
			continue
		var code := str(res.get("code", ""))
		if code == "SESSION_TOKEN_EXPIRED" or code == "BAD_SESSION_TOKEN":
			return true
	return false


## Token 失效后重登一次并把整批重发（只重试一次，理由同 _retry_after_token_reset）。
func _retry_batch_after_token_reset(calls: Array) -> Array:
	push_warning("会话 Token 已失效，重新登录后重试批量请求（%d 个动作）" % calls.size())
	if _tcp != null:
		_tcp.clear_token()
	var device := device_hex
	if user_id != "" and device != "":
		var relog: Dictionary = await _login_no_retry(user_id, device)
		if not bool(relog.get("ok", false)):
			last_error = _explain(relog, "会话已失效，请重新登录")
			return _fill_fails(calls.size(), "SESSION_TOKEN_EXPIRED", last_error)
		device = ""
	return await _tcp.request_batch(calls, device, "")


## 把整批都补成同一条伪失败（重登也失败时用，保证返回长度与 calls 一致）。
static func _fill_fails(n: int, code: String, message: String) -> Array:
	var out: Array = []
	for _i in n:
		out.append({
			"kind": "FAIL", "ok": false, "action": "",
			"code": code, "message": message, "data": {},
		})
	return out


## 供 UI 层调用：把服务端错误码转成一句人话。
func explain(res: Dictionary, fallback: String) -> String:
	return _explain(res, fallback)


## 把服务端错误码转成一句人话。code 一定稳定，message 只当补充。
## 服务端 ERROR_MESSAGES 是英文，所以这里必须自己映射一遍中文。
func _explain(res: Dictionary, fallback: String) -> String:
	var code := str(res.get("code", ""))
	var message := str(res.get("message", "")).strip_edges()
	match code:
		"TIMEOUT", "DISCONNECTED", "NETWORK_ERROR":
			return "无法连接服务器，请检查网络后重试"
		"BAD_VERSION":
			return "客户端版本过旧，请更新后再试"
		"BAD_USER_ID":
			return "账号与本机设备不匹配，请回登录页"
		"BAD_DEVICE_ID":
			return "设备标识已失效，正在重新申领"
		"REQUEST_EXPIRED":
			return "本机时间与服务端相差太大，请校对系统时间"
		"NOT_READY":
			return "服务器正在维护，请稍后重试"
		"TOO_MANY_CONNECTIONS":
			return "服务器人数已满，请稍后重试"
		"NAME_TAKEN":
			return "该用户名称已被占用，请换一个"
		"USER_NOT_FOUND":
			return "账号不存在"
		"DEVICE_MISMATCH":
			return "该账号绑定的不是本机设备，无法登录"
		"DEVICE_ALREADY_BOUND":
			return "本机已绑定其它账号，无法再注册新账号"
		"ACCOUNT_LOCKED":
			return "账号已被锁定，暂时无法登录"
		"ACCOUNT_DISABLED":
			return "账号已停用"
		"FILE_HASH_MISMATCH":
			return "客户端文件校验失败，请重新安装客户端"
		"SESSION_TOKEN_EXPIRED", "BAD_SESSION_TOKEN":
			return "会话已失效，正在重新连接"
		"DUPLICATE_REQUEST":
			return "操作过于频繁，请稍后重试"
		"BAD_PAYLOAD":
			return "请求格式不正确，请更新客户端"
		"INTERNAL_ERROR":
			return "服务器内部错误，请稍后重试"
		"SHUTTING_DOWN":
			return "服务器正在关闭，请稍后重试"
	return message if message != "" else fallback
