extends Node
## v4.2 客户端冒烟C：真实 GameApi ↔ 本地内存服务器端到端（聊天链路）。
## 验证客户端侧 send_chat / fetch_chat / apply_chat_response 与服务器 send_msg / messages 的真实交互：
##   * 注册（无账号环境自动走 register）→ 发消息（服务端落库）→ 增量拉取 → 游标推进
##   * 本地游戏测试用：不污染生产（DB_BACKEND=memory + TCP 55999 直连）。
## 依赖：先起本地内存服务器
##   DB_BACKEND=memory TCP_PORT=55999 TCP_BIND=127.0.0.1 python main.py
## 运行（禁掉发现接口 → 回退直连本地）：
##   Godot --headless --path game --scene res://tests/smoke_chat_e2e.tscn --quit-after 600
## 退出码：0=全部通过；1=断言失败；3=看门狗超时。

const GameApiScript := preload("res://code/net/game_api.gd")
const AccountStore := preload("res://code/StartCreen/account_store.gd")

var _api = null
var _failed: Array[String] = []


func _ready() -> void:
	get_tree().create_timer(60.0).timeout.connect(func():
		print("[WATCHDOG] 60s 未完成，异常退出")
		get_tree().quit(3)
	)
	_run()


func _run() -> void:
	# 测试专用：清掉本机缓存的设备/账号/玩家标识，保证每次都走「全新注册」。
	# 否则上一轮注册成功会把设备绑定到旧账号，这轮 register 会撞 DEVICE_ALREADY_BOUND。
	print("=== 清空本地身份缓存（测试专用）===")
	AccountStore.purge_identity()
	AccountStore.clear_player_id()

	_api = GameApiScript.new()
	_api.name = "GameApi"
	add_child(_api)

	# 建连（发现接口已由环境变量禁掉，回退直连本地 55999）
	print("=== 建连 + hello ===")
	var connected: bool = await _api.connect_and_hello()
	_check(connected, "connect_and_hello 成功")
	if not connected:
		_finish()
		return

	_check(_api.server_version == "4.2.0", "服务端版本 4.2.0，实际=" + str(_api.server_version))

	# 注册前先确保设备标识（正常登录流程 userDOM 也是先 ensure_device）
	print("=== 设备标识 ===")
	var ok_dev: bool = await _api.ensure_device()
	_check(ok_dev, "ensure_device 成功")
	if not ok_dev:
		_finish()
		return

	# 注册（本地随机名，内存后端每次自清洁）
	print("=== 注册 ===")
	var reg_name := "T_Smoke%d" % (Time.get_ticks_msec() % 100000)
	var reg: Dictionary = await _api.register(reg_name)
	_check(bool(reg.get("ok", false)), "注册成功")
	_check(_api.authenticated, "注册后已认证")
	if not bool(reg.get("ok", false)):
		_finish()
		return

	# ---------- 聊天链路 ----------
	print("=== 聊天：发送 → 拉取 → 游标 ===")
	# 内存后端跨进程持久：服务器里可能有历史消息，所有计数断言都基于
	# 本次实例拉取前的缓存起点（base）做相对比较，不假设服务器是空的。
	var base: int = _api.chat_messages.size()
	# 空消息在客户端侧就被拒（不发网络）
	var empty: Dictionary = await _api.send_chat("   ")
	_check(str(empty.get("code", "")) == "BAD_PAYLOAD", "空消息客户端拦截 code=BAD_PAYLOAD")

	# 发两条正常消息
	var r1: Dictionary = await _api.send_chat("第一条消息")
	_check(bool(r1.get("ok", false)), "发送第 1 条成功")
	_check(int(r1.get("data", {}).get("id", 0)) > 0, "回执含新消息 id")
	var r2: Dictionary = await _api.send_chat("第二条[消息]")
	_check(bool(r2.get("ok", false)), "发送第 2 条成功")

	# 拉取（游标 0 = 从头，包含历史 + 本次两条）
	var first: Dictionary = await _api.fetch_chat()
	_check(bool(first.get("ok", false)), "拉取成功")
	var rows: Array = first.get("data", {}).get("messages", [])
	_check(rows.size() >= 2, "拉到至少 2 条，实际=" + str(rows.size()))
	_check(_api.chat_cursor > 0, "游标推进 > 0，实际=" + str(_api.chat_cursor))
	_check(_api.chat_messages.size() == base + rows.size(),
		"缓存同步（base=%d + 新拉 %d）" % [base, rows.size()])
	# 同游标再拉 = 空增量（幂等，不重复）
	var again: Dictionary = await _api.fetch_chat()
	var rows2: Array = again.get("data", {}).get("messages", [])
	_check(rows2.is_empty(), "同游标重拉无新消息（幂等）")
	_check(_api.chat_messages.size() == base + rows.size(), "缓存不重复增长")

	# ---------- 第三方视角：另一条消息能增量拉到 ----------
	print("=== 增量：新消息出现后游标之后能拉到 ===")
	var r3: Dictionary = await _api.send_chat("第三条")
	_check(bool(r3.get("ok", false)), "发送第 3 条成功")
	var inc: Dictionary = await _api.fetch_chat()
	var inc_rows: Array = inc.get("data", {}).get("messages", [])
	# 注意：fetch_chat 内部已经把游标推进到最新，所以要用拉取前的游标比。
	_check(inc_rows.size() == 1 and str(inc_rows[0].get("body", "")) == "第三条",
		"增量只拿到新的一条（id=%s body=%s）" % [
			str(inc_rows[0].get("id", "")), str(inc_rows[0].get("body", ""))])
	_check(_api.chat_messages.size() == base + rows.size() + 1,
		"缓存相对起点新增 3 条（最终 %d = base %d + 3）" % [_api.chat_messages.size(), base])
	var last_body := str(_api.chat_messages.back().get("body", ""))
	_check(last_body == "第三条", "最后一条 = 第三条，实际=" + last_body)

	print("=== 全部通过，SMOKE_OK 端到端聊天链路 ===")
	_finish()


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("  ok  ", msg)
	else:
		push_error("FAIL " + msg)
		_failed.append(msg)


func _finish() -> void:
	if _failed.is_empty():
		print("SMOKE_OK 端到端聊天链路通过")
	else:
		print("SMOKE_FAIL 失败: " + str(_failed.size()) + " 项 -> " + ", ".join(_failed))
	_api = null
	get_tree().quit(0 if _failed.is_empty() else 1)