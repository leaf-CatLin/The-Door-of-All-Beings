"""动作注册表与具体动作实现。

每个动作 handler 签名统一为::

    handler(req: protocol.Request, session: Session, ctx: Context) -> bytes

返回值就是直接写回客户端的帧（``OK`` / ``FAIL`` 单行）。
新增动作只需在下面加一个 ``@action("名字")``，不用改 `server.py`。

错误码统一用 `protocol.py` 的 ``E_*``，客户端凭 code 分支，message 只给人看。
"""

from __future__ import annotations

import base64
import json
import logging
import os
import time
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Callable

import config
import device_id as devid
import game
import hitbox
import protocol
import users as users_mod
from protocol import (
    E_BAD_DEVICE_ID,
    E_BAD_PAYLOAD,
    E_BAD_USER_ID,
    E_INTERNAL,
    E_NOT_AUTHENTICATED,
    E_NOT_READY,
    E_UNKNOWN_ACTION,
)
from session import Session

log = logging.getLogger(__name__)

## 服务端裁定的可用种族（开发阶段只有人类）。
## 客户端 race.tscn 用 races 动作取这份清单，不再本地硬编码。
RACES: tuple[dict, ...] = (
    {"key": "human", "name": "人类", "dev_only": True},
)
RACE_KEYS = tuple(r["key"] for r in RACES)


@dataclass
class Context:
    """动作层需要的一整堆依赖（启动时注入一次）。"""

    cfg: config.Config
    store: object
    users: users_mod.user
    hub: object


_ctx: Context | None = None
ACTIONS: dict[str, Callable] = {}


def init(cfg: config.Config, store, users_handler: users_mod.user, hub) -> None:
    """注入依赖（由 main.py 在启动时调用）。"""
    global _ctx
    _ctx = Context(cfg=cfg, store=store, users=users_handler, hub=hub)


def action(name: str):
    """动作注册装饰器。"""

    def deco(fn: Callable):
        ACTIONS[name] = fn
        return fn

    return deco


# ---------------------------------------------------------------------------
# 小工具
# ---------------------------------------------------------------------------

def ok(name: str, payload=None) -> bytes:
    return protocol.encode_ok(name, payload)


def fail(name: str, code: str, message: str | None = None) -> bytes:
    return protocol.encode_fail(name, code, message)


def _require_auth(req: protocol.Request, session: Session) -> bytes | None:
    """已认证返回 None，否则返回要回写的 FAIL 帧。"""
    if session.authenticated:
        return None
    return fail(req.action, E_NOT_AUTHENTICATED, "请先登录（action=login）")


def _require_ready(req: protocol.Request) -> bytes | None:
    if _ctx is None:
        return fail(req.action, E_NOT_READY)
    return None


def _version_block() -> dict:
    return {
        "server_version": config.SERVICE_VERSION,
        "protocol_version": config.PROTOCOL_VERSION,
    }


# ---------------------------------------------------------------------------
# 分发
# ---------------------------------------------------------------------------

def dispatch(req: protocol.Request, session: Session) -> bytes:
    """执行一条已解析的请求，返回要回写的帧。

    v1.3 批量：一条报文可含多个 action（``req.calls``），逐个执行、**按序**
    拼接多行 OK/FAIL 一次性回写。身份（token/device/user）是报文级的，
    只校验一次；失败则整包回一帧 FAIL（不逐个执行）。
    """
    ready = _require_ready(req)
    if ready is not None:
        return ready

    try:
        bad = _check_identity(req, session)
    except Exception:  # noqa: BLE001 - 存储层抖动不能把连接搞挂
        log.exception("校验报文身份失败 action=%s", req.action)
        return fail(req.action, E_INTERNAL)
    if bad is not None:
        return bad

    out = b""
    for call in req.iter_calls():
        sub = replace(req, action=call.action, action_data=call.action_data, calls=[])
        handler = ACTIONS.get(call.action)
        if handler is None:
            out += fail(call.action, E_UNKNOWN_ACTION, f"Unknown action {call.action!r}")
            continue
        try:
            out += handler(sub, session, _ctx)
        except Exception:  # noqa: BLE001 - 单个动作不能把连接/服务搞挂
            log.exception("action %s 执行失败", call.action)
            out += fail(call.action, E_INTERNAL)
    return out


def _check_identity(req: protocol.Request, session: Session) -> bytes | None:
    """校验报文携带的 session_token / device_id / user_id。

    v1.2（带了 token 且与本会话持有的一致）：token 已经标识了这条连接，
    device_id / user_id 只在“携带了”时做形式校验，不再重复查库；
    v1.1（没带 token）：沿用旧规则，user_id 必须“确实绑在该设备上”。
    """
    bad = _validate_device(req, session)
    if bad is not None:
        return bad

    if req.has_token and req.session_token == session.session_token:
        if req.user_id and session.authenticated and session.user_id != req.user_id:
            return fail(req.action, E_BAD_USER_ID, "与本连接已登录账号不一致")
        return None

    if req.user_id:
        if not req.has_device:
            return fail(req.action, E_BAD_USER_ID, "带 user_id 时必须同时带 device_id")
        account = _ctx.users.account_by_device(req.device_id_hex)
        if account is None or account["user_id"] != req.user_id:
            return fail(req.action, E_BAD_USER_ID)
        if session.authenticated and session.user_id != req.user_id:
            return fail(req.action, E_BAD_USER_ID, "与本连接已登录账号不一致")

    return None


def _validate_device(req: protocol.Request, session: Session) -> bytes | None:
    """行③只要带了 device_id，就必须能通过 HMAC 校验。"""
    if not req.has_device:
        return None
    if not req.device_id:
        return fail(req.action, E_BAD_DEVICE_ID, "Device ID 不是合法 hex")
    try:
        valid = devid.DeviceId_can_use(
            req.device_id, max_age_seconds=_ctx.cfg.device_id_max_age
        )
    except devid.DeviceIdError as exc:
        log.error("设备 ID 校验不可用：%s", exc)
        return fail(req.action, E_NOT_READY, "服务端设备密钥未配置")
    if not valid:
        return fail(req.action, E_BAD_DEVICE_ID)
    session.device_id_hex = req.device_id_hex
    return None


# ---------------------------------------------------------------------------
# 基础动作
# ---------------------------------------------------------------------------

@action("ping")
def handle_ping(req, session, ctx) -> bytes:
    """连通性/心跳测试。"""
    return ok("ping", {
        "pong_at": int(time.time()),
        "authenticated": session.authenticated,
        "user_id": session.user_id,
        **_version_block(),
    })


@action("hello")
def handle_hello(req, session, ctx) -> bytes:
    """握手：服务端版本、可用动作，并**在响应里下发会话 Token**。

    v1.3 取消了建连时的 ``PUSH | token``，改为在首个响应（hello）里把 token 带回去，
    因此客户端第一条 hello 可以不带 token（按 2 段报文发），拿到后后续请求都带上。
    ``push_hz`` 固定为 0：服务端不再主动推送，询问频率由客户端自定。

    v1.4 追加（protocol.md §11.1）：

    * ``coord_base``：协议规定的坐标基准，恒为 ``head``（所有玩家位置字段都是**头部中心**）；
    * ``coord_base_applied``：**本连接**实际生效的基准。``client_version >= 0.2.0``
      （或在 hello 的 payload 里显式声明 ``head`` / ``coord_base=head``）时为 ``head``，
      否则按旧客户端的脚底语义给 ``feet``（服务端自动 ±1.65m 换算）；
    * ``hitboxes`` / ``attack_cone_deg``：服务端按部位判定，11 个盒子见 §11.2，朝向锥 60°；
    * ``aim_pitch``：服务端读懂 ``state`` 第 9 段 ``pitch``、命中射线按 3D 前向判（§11.3，4.1.1 起）。
    """
    session.touch()
    if not session.session_token:
        session.issue_token()

    # 允许客户端在 hello 里显式声明坐标基准（缺省按请求头的 client_version 自动判定）
    declared = req.action_data.strip().lower()
    if declared.startswith("coord_base="):
        declared = declared.split("=", 1)[1].strip()
    if declared in (game.COORD_BASE_HEAD, game.COORD_BASE_FEET):
        session.coord_base_override = declared

    return ok("hello", {
        "magic": protocol.MAGIC,
        **_version_block(),
        "server_push": False,
        "push_hz": 0,
        "autosave_interval": ctx.cfg.autosave_interval,
        "device_id_length": devid.DEFAULT_LENGTH,
        "user_name_max_len": ctx.cfg.user_name_max_len,
        "session_token": session.session_token,
        "actions": sorted(ACTIONS.keys()),
        "now": int(time.time()),
        # v1.4：坐标基准与身体碰撞箱（protocol.md §11）
        "coord_base": game.COORD_BASE_HEAD,
        "coord_base_applied": session.coord_base,
        "hitboxes": True,
        "attack_cone_deg": hitbox.ATTACK_CONE_DEG,
        # 4.1.1：能力位——`state` 第 9 段 pitch 参与 3D 命中判定（§11.3）
        "aim_pitch": True,
    })


# ---------------------------------------------------------------------------
# 设备
# ---------------------------------------------------------------------------

@action("device")
def handle_device(req, session, ctx) -> bytes:
    """设备握手：签发新设备 ID，或凭已有设备 ID 换回绑定账号。

    payload: ``<fp_hex>&<length>``（两段都可省略）。

    * 行③**带了**合法 device_id ⇒ 「确认识别」：不重新签发，也不写库，
      额外返回 ``account``（该设备已绑定的账号，没绑则为 ``null``）。
      客户端开机时靠这一步实现「本机已登录过就直接进游」。
    * 行③为空 ⇒ 签发一张新的设备 ID，客户端必须原样保存。
      **签发不落库**（flows.md 流程 1）：新机阶段还没有账号，
      等 register 时才把 device_id 写进 users 表。

    ``fp_hex`` 是客户端硬件指纹（已 sha256 过的 hex），服务端再 hash 一次
    后只存前 16 字节；不传则用随机指纹（ID 不与硬件绑定）。
    """
    parts = [p.strip() for p in req.action_data.split("&")] if req.action_data else []
    parts += [""] * (2 - len(parts))
    fp_hex, length_raw = parts[0], parts[1]

    fingerprint = b""
    if fp_hex:
        if len(fp_hex) > 256:
            return fail("device", E_BAD_PAYLOAD, "指纹过长")
        try:
            fingerprint = bytes.fromhex(fp_hex)
        except ValueError:
            return fail("device", E_BAD_PAYLOAD, "指纹不是合法 hex")

    if req.device_id:
        # 确认既有设备：ID 的 HMAC 已在 dispatch 里验过，这里只回读
        raw = req.device_id
        age = devid.DeviceId_age(raw)
        issued_at = int(time.time()) - age if age is not None else None
        known = True
    else:
        length = devid.normalize_length(length_raw)
        try:
            raw = devid.DeviceId_get(length, fingerprint)
        except devid.DeviceIdError:
            log.error("签发设备 ID 失败：DEVICE_ID_SECRET 未配置")
            return fail("device", E_NOT_READY, "服务端设备密钥未配置")
        issued_at = int(time.time())
        known = False

    device_id_hex = raw.hex()
    session.device_id_hex = device_id_hex

    account: dict | None = None
    if known:
        # 只读：设备行已在之前的 register 里入库，这里不再 touch_device
        try:
            account = ctx.users.account_by_device(device_id_hex)
        except Exception:  # noqa: BLE001
            log.exception("读取设备绑定账号失败")
            return fail("device", E_INTERNAL)

    return ok("device", {
        "device_id": device_id_hex,
        "length": len(raw),
        "issued_at": issued_at,
        "known": known,
        "stored": known,          # 是否已在库里（新签发为 false）
        "account": _account_view(account),
        **_version_block(),
    })


def _account_view(account: dict | None) -> dict | None:
    if not account:
        return None
    return {"user_id": account["user_id"], "user_name": account["user_name"]}


# ---------------------------------------------------------------------------
# 账号
# ---------------------------------------------------------------------------

@action("check_name")
def handle_check_name(req, session, ctx) -> bytes:
    """名称查重（注册前调，flows.md 流程 1 步骤 5）。

    payload: ``<user_name>``。返回 ``available``；不可用时用 ``reason``
    区分是重名（``taken``）还是格式非法（``invalid``）。
    """
    name = req.action_data.strip()
    available = ctx.users.check_name(name)
    reason = "" if available else (
        "taken" if users_mod.validate_user_name(name, ctx.cfg.user_name_max_len)[0]
        else "invalid"
    )
    return ok("check_name", {
        "name": name,
        "available": available,
        "reason": reason,
    })


@action("register")
def handle_register(req, session, ctx) -> bytes:
    """注册账号。payload: ``<user_name>&<race>&<player_id>``。

    ``player_id`` 是客户端生成的 UUID（本地标识），可省略；
    ``user_id`` 仍由服务端生成并作权威主键。设备 ID 到这一步才入库。
    """
    if not req.has_device:
        return fail("register", E_BAD_DEVICE_ID, "注册必须带合法设备 ID")
    parts = [p.strip() for p in req.action_data.split("&")] if req.action_data else []
    user_name = parts[0] if parts else ""
    race = parts[1] if len(parts) > 1 else ""
    player_id = parts[2] if len(parts) > 2 else ""
    # 种族由服务端裁定：客户端选了不在可用列表里的种族，一律落回默认种族
    if race not in RACE_KEYS:
        race = game.DEFAULT_RACE

    ok_flag, code, info = ctx.users.register(
        user_name,
        req.device_id_hex,
        player_id,
        client_version=req.client_version,
        platform=req.platform,
        ip=session.ip,
    )
    if not ok_flag:
        message = info.get("message") or protocol.ERROR_MESSAGES.get(code, code)
        if code == protocol.E_DEVICE_ALREADY_BOUND:
            # FAIL 帧装不下 account，引导客户端再调一次 device 读到绑定账号
            message = "该设备已绑定账号，请调用 device 取回账号"
        return protocol.encode_fail("register", code, message)

    session.bind_account(info["user_id"], info["user_name"])
    player = game.enter_world(
        info["user_id"], info["user_name"], session.device_id_hex,
        race=race, player_name=info["user_name"], player_id=info["player_id"],
    )
    log.info("%s 注册成功 -> %s", session.describe(), info["user_id"])
    return ok("register", {
        "user_id": info["user_id"],
        "user_name": info["user_name"],
        "player_id": info["player_id"],
        "player_name": (player or {}).get("player_name", info["user_name"]),
        "race": (player or {}).get("race", game.DEFAULT_RACE),
        **_version_block(),
    })


@action("login")
def handle_login(req, session, ctx) -> bytes:
    """登录。payload: JSON ``{"player_id":"<user_id>","file_hash":"<hex>"}``。

    ``player_id`` 在登录语境下就是服务端的 ``user_id``（flows.md §8）；
    ``file_hash`` 可省（v1.1 客户端 / 旧 payload 不参与文件校验）。
    兼容旧写法：payload 不是 JSON 时整段当 user_id。
    """
    if not req.has_device:
        return fail("login", E_BAD_DEVICE_ID, "登录必须带合法设备 ID")

    payload = req.action_data.strip()
    user_id = ""
    file_hash: str | None = None
    if payload.startswith("{"):
        try:
            data = json.loads(payload)
        except ValueError:
            return fail("login", E_BAD_PAYLOAD, "login payload 不是合法 JSON")
        if not isinstance(data, dict):
            return fail("login", E_BAD_PAYLOAD, "login payload 必须是对象")
        user_id = str(data.get("player_id") or data.get("user_id") or "").strip()
        if "file_hash" in data:
            file_hash = str(data.get("file_hash") or "").strip()
    else:
        user_id = payload

    user_id = user_id or req.user_id or session.user_id
    if not user_id:
        return fail("login", E_BAD_USER_ID, "缺少 player_id / user_id")

    ok_flag, code, info = ctx.users.login(user_id, req.device_id_hex, file_hash)
    if not ok_flag:
        message = info.get("message") or protocol.ERROR_MESSAGES.get(code, code)
        return protocol.encode_fail("login", code, message)

    if session.authenticated and session.user_id != info["user_id"]:
        if not ctx.hub.has_user(session.user_id):
            game.mark_offline(session.user_id)

    # 宽限期内重连：同设备的挂起会话不能再留给扫描线程销毁（否则它会在
    # 登录后把刚刚重建的 player 行又删掉）
    taken = ctx.hub.resume(req.device_id_hex)
    if taken is not None:
        log.info(
            "session#%s 在宽限期内重连，接管旧 session#%s", session.sid, taken.sid
        )

    session.bind_account(info["user_id"], info["user_name"])
    player = game.enter_world(
        info["user_id"], info["user_name"], session.device_id_hex,
        player_name=info["user_name"], file_hash=file_hash or "",
    )
    log.info("%s 登录成功", session.describe())
    # 把该玩家「上次退出的位置」（enter_world 已从库/缓存恢复的坐标）一并回写，
    # 供客户端进世界时把本机玩家放到原位——否则客户端会用场景默认出生点覆盖掉存档位置。
    prow = player or {}
    return ok("login", {
        "user_id": info["user_id"],
        "user_name": info["user_name"],
        "player_id": prow.get("player_id") or info["user_id"],
        "player_name": prow.get("player_name", info["user_name"]),
        "race": prow.get("race", game.DEFAULT_RACE),
        # 坐标一律头部中心（§11.1）；旧客户端（< 0.2.0）下发时自动减 1.65m 回脚底
        "pos_x": prow.get("pos_x", 0.0),
        "pos_y": game.from_head_y(prow.get("pos_y", 0.0), session.coord_base),
        "pos_z": prow.get("pos_z", 0.0),
        "coord_base": session.coord_base,
        "yaw": prow.get("yaw", 0.0),
        "server_push": False,
        "push_hz": 0,
        "session_token": session.session_token,
        **_version_block(),
    })


@action("logout")
def handle_logout(req, session, ctx) -> bytes:
    """正常下线（flows.md 流程 3，动作顺序严格）。

    1. 停止本会话的认证（解绑账号 ⇒ 不再是已认证会话）
    2. player.online = False
    3. player 内存状态 flush 进库
    4. 销毁 player 热缓存行（重连时从库重载）
    5. 作废 session_token（拿旧 token 再来的请求会被拒）
    6. （v1.3）不再广播 leave：其他客户端拉 peers 时自然感知
    7. 回 OK，等客户端 close（服务端不抢关，避免 OK 帧被丢）
    """
    if not session.authenticated:
        session.session_token = ""
        return ok("logout", {"authenticated": False, "saved": False})

    user_id, user_name = session.user_id, session.user_name

    # 1. 停推送
    session.unbind_account()

    # 2. 在线标记转 False（rev +1，下一步才能把这一变化带进库）
    game.mark_offline(user_id)

    # 3. 落库（必须在销毁内存行之前）
    saved = game.save_player(user_id, ctx.store)

    # 4. 销毁 player 内存
    game.destroy_player(user_id)

    # 5. 销毁 token
    session.session_token = ""

    # 6. （v1.3）不再主动广播 leave：其他客户端下次拉 peers 时自然看不到他

    log.info("session#%s 退出登录 %s（落库=%s）", session.sid, user_id, saved)
    return ok("logout", {"authenticated": False, "saved": bool(saved), "user_id": user_id})


@action("whoami")
def handle_whoami(req, session, ctx) -> bytes:
    """当前会话的账号信息。"""
    return ok("whoami", {
        "authenticated": session.authenticated,
        "user_id": session.user_id or None,
        "user_name": session.user_name or None,
        "device_id_len": len(session.device_id_hex) // 2,
        "client_version": session.client_version or None,
        "session_id": session.sid,
        **_version_block(),
    })


# ---------------------------------------------------------------------------
# 世界 / 玩家
# ---------------------------------------------------------------------------

@action("state")
def handle_state(req, session, ctx) -> bytes:
    """上报自身位置/状态。

    payload：``<x>&<y>&<z>&<yaw>[&hp][&state][&stamina][&mana][&pitch]``

    后五段都可省略（客户端不必每次都带三围）。第 9 段 ``pitch`` 是瞄准俯仰角
    （度，0 = 水平、正 = 抬头，protocol.md §4 / §11.3）：缺省 / 空 / 非法一律按 0，
    因此 8 段报文与旧客户端的行为完全不变；它只在内存里记住，不落库。
    ``state`` 在中间是为了与 v1.1 已有报文完全兼容。

    **坐标基准**（protocol.md §11.1）：``y`` 按本连接的基准解释——
    v0.2.0 及以上是**头部中心**，更老的客户端是**脚底**，服务端在这里 +1.65m
    换算成头部再入库（响应里的 ``pos_*`` 再换算回该客户端的基准）。
    """
    need = _require_auth(req, session)
    if need is not None:
        return need

    parts = [p.strip() for p in req.action_data.split("&")] if req.action_data else []
    if len(parts) < 4:
        return fail(
            "state", E_BAD_PAYLOAD,
            "expect <x>&<y>&<z>&<yaw>[&hp][&state][&stamina][&mana][&pitch]",
        )
    parts += [""] * (9 - len(parts))

    base = session.coord_base
    head_y = game.to_head_y(parts[1], base)
    if head_y is None:
        return fail("state", E_BAD_PAYLOAD, "坐标非法")

    row = game.set_player_state(
        session.user_id,
        session.user_name,
        session.device_id_hex,
        parts[0], head_y, parts[2], parts[3],
        hp=parts[4] or None,
        state=parts[5] or "idle",
        stamina=parts[6] or None,
        mana=parts[7] or None,
        pitch=parts[8],          # 第 9 段：缺省 / 空串 → hitbox.norm_pitch 归 0
    )
    if row is None:
        return fail("state", E_BAD_PAYLOAD, "坐标非法")
    session.touch()
    mine = game.self_payload(session.user_id, base) or {}
    return ok("state", {
        "t": int(row["updated_at"]),
        "seq": game.revisions()[1],
        "rev": int(row.get("rev", 0)),
        # 权威状态：HP / 灵力 / 等级 / 濒死 / 旁观 / 红名（客户端只读）
        "hp": mine.get("hp", row.get("hp")),
        "hp_max": mine.get("hp_max", row.get("hp_max")),
        "spirit": mine.get("spirit", row.get("spirit")),
        "level": mine.get("level", row.get("level")),
        "kills": mine.get("kills", 0),
        "deaths": mine.get("deaths", 0),
        "dying": mine.get("dying", False),
        "dying_remaining": mine.get("dying_remaining", 0.0),
        "spectating": mine.get("spectating", False),
        "spectator_remaining": mine.get("spectator_remaining", 0.0),
        "red": mine.get("red", False),
        # 服务端冻结的坐标 = 死亡点 / 复活点（旁观结束时客户端据此回位）
        "pos_x": mine.get("pos_x", row.get("pos_x", 0.0)),
        "pos_y": mine.get("pos_y", game.from_head_y(row.get("pos_y", 0.0), base)),
        "pos_z": mine.get("pos_z", row.get("pos_z", 0.0)),
        "yaw": mine.get("yaw", row.get("yaw", 0.0)),
        "coord_base": base,
    })


@action("peers")
def handle_peers(req, session, ctx) -> bytes:
    """拉一次在线玩家快照（与 PUSH world 同结构）。

    v1.4：每行新增 ``red``（红名）与 ``coord_base``（该行坐标的基准，§11.4）；
    坐标按本连接的基准下发（旧客户端自动转回脚底）。
    """
    need = _require_auth(req, session)
    if need is not None:
        return need
    world_rev, players_rev = game.revisions()
    base = session.coord_base
    return ok("peers", {
        "players": game.players_payload(coord_base=base),
        "players_rev": players_rev,
        "world_rev": world_rev,
        "coord_base": base,
        "t": int(time.time()),
    })


@action("world")
def handle_world(req, session, ctx) -> bytes:
    """拉一次世界快照（元信息 + 全部实体）。"""
    world_rev, _ = game.revisions()
    items = game.world_payload()
    session.items_rev = world_rev   # 下一次 PUSH 不用再重复下发
    return ok("world", {
        "world": game.world_meta_payload(),
        "items": items,
        "world_rev": world_rev,
        "t": int(time.time()),
    })


@action("item")
def handle_item(req, session, ctx) -> bytes:
    """增/改一个世界物品（门/箱子/杆…）。

    payload: ``<id>&<pos_x>&<pos_y>&<pos_z>&<yaw>&[state]``
    或 ``<id>&<kind>&<pos_x>&<pos_y>&<pos_z>&<yaw>&[state]``（7 段时带 kind）。
    """
    need = _require_auth(req, session)
    if need is not None:
        return need

    parts = [p.strip() for p in req.action_data.split("&")] if req.action_data else []
    if len(parts) == 7:
        item_id, kind, x, y, z, yaw, state = parts
    elif len(parts) == 6:
        item_id, x, y, z, yaw, state = parts
        kind = "generic"
    else:
        return fail("item", E_BAD_PAYLOAD,
                    "expect <id>&[kind]&<x>&<y>&<z>&<yaw>&[state]")

    row = game.upsert_item({
        "id": item_id, "kind": kind,
        "pos_x": x, "pos_y": y, "pos_z": z,
        "yaw": yaw, "state": state or "idle",
    })
    if row is None:
        return fail("item", E_BAD_PAYLOAD, "物品字段非法")
    return ok("item", {"id": row["id"], "world_rev": game.revisions()[0]})


# ---------------------------------------------------------------------------
# 消息（v4.2 世界聊天：服务端参与的发 / 收，落库持久化）
# ---------------------------------------------------------------------------

## 单条消息正文最大长度（字符）。协议帧上限 16384 字节，
## 但聊天不是文件传输，留个社交安全阈值，避免被一条超长消息刷屏。
MESSAGE_BODY_MAX_LEN = 200


@action("send_msg")
def handle_send_msg(req, session, ctx) -> bytes:
    """发一条世界消息（**服务端参与 + 落库**）。

    payload: 消息正文（原始文本，可为空串但会被拒）。

    * 必须已认证（否则 ``NOT_AUTHENTICATED``）；
    * 正文去首尾空白后非空才收，超长截断到 ``MESSAGE_BODY_MAX_LEN``；
    * 写入 ``message`` 表（`store.append_message`，进程重启后仍可 ``messages`` 拉回）；
    * 回 ``{"id", "sender_id", "sender_name", "body", "created_at"}``。

    属于 ``MUTATING_ACTIONS``（server.py）：同一秒内重发同一条会被去重为
    ``DUPLICATE_REQUEST``，防止卡顿重试刷屏。
    """
    need = _require_auth(req, session)
    if need is not None:
        return need

    body = (req.action_data or "").strip()
    if not body:
        return fail("send_msg", E_BAD_PAYLOAD, "消息不能为空")
    if len(body) > MESSAGE_BODY_MAX_LEN:
        body = body[:MESSAGE_BODY_MAX_LEN]

    row = ctx.store.append_message(
        session.user_id,
        session.user_name or session.user_id,
        body,
    )
    if not row:
        return fail("send_msg", E_INTERNAL, "消息写入失败")
    session.touch()
    log.info("%s 发送世界消息 #%s（%d 字符）", session.describe(), row.get("id"), len(body))
    return ok("send_msg", {
        "id": row.get("id"),
        "sender_id": row.get("sender_id"),
        "sender_name": row.get("sender_name", ""),
        "body": row.get("body", ""),
        "created_at": row.get("created_at"),
    })


@action("messages")
def handle_messages(req, session, ctx) -> bytes:
    """拉取世界聊天记录（v1.3 拉取模型：服务端不推送，客户端轮询）。

    payload: ``<since_id>``（可空 = 0）。返回 ``id > since_id`` 的新消息，按 id 升序。

    * 必须已认证；
    * ``since_id`` 是客户端本地「已收到的最新一条 id」，下轮传回来即可增量拉取；
    * 响应 ``{"messages": [...], "since_id": <本批最后一条 id>, "has_more": bool}``；
    * 最多返回 200 条；``has_more`` 非真说明已追上，客户端无需再连拉。
    """
    need = _require_auth(req, session)
    if need is not None:
        return need

    raw_since = req.action_data.strip() or "0"
    try:
        since_id = int(raw_since)
    except ValueError:
        return fail("messages", E_BAD_PAYLOAD, "since_id 必须是整数")
    since_id = max(0, since_id)

    rows = ctx.store.messages_since(since_id, limit=200)
    last_id = rows[-1]["id"] if rows else since_id
    return ok("messages", {
        "messages": rows,
        "since_id": last_id,
        "has_more": bool(rows) and len(rows) >= 200,
    })


# ---------------------------------------------------------------------------
# 种族 / 战斗 / 生死
# ---------------------------------------------------------------------------

@action("races")
def handle_races(req, session, ctx) -> bytes:
    """下发服务端裁定的可选种族（开发阶段只有人类）。

    不需要登录：race.tscn 在注册流程里就要用它渲染选项。
    """
    return ok("races", {"races": [dict(r) for r in RACES]})


@action("attack")
def handle_attack(req, session, ctx) -> bytes:
    """近战攻击。payload: ``<target_user_id>``。

    服务端权威判定（protocol.md §11.3 / §11.4）：射程 3m、朝向锥 60°、
    部位命中（头部 ×2 / 颈部 ×1.5 / 躯干 ×1 …）、伤害 = 25 × 倍率。
    错误码：``OUT_OF_RANGE`` / ``NOT_FACING`` / ``MISS``（其余沿用 ``BAD_PAYLOAD``）。
    """
    need = _require_auth(req, session)
    if need is not None:
        return need

    target = req.action_data.strip()
    if not target:
        return fail("attack", E_BAD_PAYLOAD, "缺少目标 player_id")
    result = game.attack(session.user_id, target)
    if not result.get("ok"):
        code = str(result.get("code") or E_BAD_PAYLOAD)
        return fail("attack", code, str(result.get("error") or "攻击失败"))
    session.touch()
    return ok("attack", result)


@action("revive")
def handle_revive(req, session, ctx) -> bytes:
    """复活类治疗。payload: ``<target_user_id>``。"""
    need = _require_auth(req, session)
    if need is not None:
        return need

    target = req.action_data.strip()
    if not target:
        return fail("revive", E_BAD_PAYLOAD, "缺少目标 player_id")
    result = game.revive(session.user_id, target)
    if not result.get("ok"):
        return fail("revive", E_BAD_PAYLOAD, str(result.get("error") or "治疗失败"))
    session.touch()
    return ok("revive", result)


# ---------------------------------------------------------------------------
# 资源下载（分块）
# ---------------------------------------------------------------------------

def _assets_root() -> Path:
    return Path(_ctx.cfg.assets_dir)


def _safe_asset_path(rel: str) -> Path | None:
    """把客户端给的相对路径映射到资源根目录下；越界返回 None。

    规则：忽略前导 ``/``；拒绝任何 ``..`` 段与盘符/绝对路径。
    """
    rel = (rel or "").replace("\\", "/").strip()
    while rel.startswith("/"):
        rel = rel[1:]
    if not rel:
        return _assets_root()
    parts = [p for p in rel.split("/") if p not in ("", ".")]
    if any(p == ".." for p in parts):
        return None
    if any(":" in p for p in parts):
        return None
    candidate = _assets_root().joinpath(*parts)
    try:
        root = _assets_root().resolve()
        resolved = candidate.resolve()
        if os.path.commonpath([str(root), str(resolved)]) != str(root):
            return None
    except (OSError, ValueError):
        return None
    return candidate


def _asset_view(path: Path, rel: str) -> dict:
    try:
        st = path.stat()
    except OSError:
        return {"path": rel, "exists": False, "is_dir": False, "size": 0, "mtime": 0}
    return {
        "path": rel,
        "exists": True,
        "is_dir": path.is_dir(),
        "size": 0 if path.is_dir() else int(st.st_size),
        "mtime": int(st.st_mtime),
    }


@action("assets")
def handle_assets(req, session, ctx) -> bytes:
    """资源下载。payload: ``<sub>&<path>[&<offset>][&<length>]``。

    sub：
      list —— 列目录（name / is_dir / size / mtime）
      stat —— 单文件/目录元信息
      get  —— 分块读取，返回 base64 数据 + total + next_offset

    分块大小由服务端定（默认 8192 字节），客户端按 ``next_offset`` 续拉。
    """
    need = _require_auth(req, session)
    if need is not None:
        return need

    parts = [p.strip() for p in req.action_data.split("&")] if req.action_data else []
    sub = parts[0].lower() if parts else ""
    rel = parts[1] if len(parts) > 1 else ""
    path = _safe_asset_path(rel)
    if path is None:
        return fail("assets", E_BAD_PAYLOAD, "非法资源路径")
    if not path.exists():
        return fail("assets", E_BAD_PAYLOAD, "资源不存在")

    if sub == "list":
        if not path.is_dir():
            return fail("assets", E_BAD_PAYLOAD, "list 只能用于目录")
        entries = []
        try:
            for child in sorted(path.iterdir(), key=lambda p: (not p.is_dir(), p.name.lower())):
                view = _asset_view(child, str(child.relative_to(_assets_root())).replace("\\", "/"))
                entries.append({
                    "name": child.name,
                    "is_dir": view["is_dir"],
                    "size": view["size"],
                    "mtime": view["mtime"],
                })
                if len(entries) >= 1000:
                    break
        except OSError:
            log.exception("读取资源目录失败: %s", path)
            return fail("assets", E_INTERNAL, "读取资源目录失败")
        return ok("assets", {
            "sub": "list",
            "path": rel,
            "root": str(_assets_root()),
            "entries": entries,
            "chunk_bytes": ctx.cfg.asset_chunk_bytes,
        })

    if sub == "stat":
        view = _asset_view(path, rel)
        view["sub"] = "stat"
        return ok("assets", view)

    if sub == "get":
        if path.is_dir():
            return fail("assets", E_BAD_PAYLOAD, "get 不能用于目录")
        try:
            offset = max(0, int(parts[2])) if len(parts) > 2 and parts[2] else 0
            length = int(parts[3]) if len(parts) > 3 and parts[3] else ctx.cfg.asset_chunk_bytes
        except ValueError:
            return fail("assets", E_BAD_PAYLOAD, "offset / length 必须是整数")
        length = max(1, min(length, ctx.cfg.asset_chunk_bytes))
        total = path.stat().st_size
        try:
            with path.open("rb") as fh:
                fh.seek(offset)
                data = fh.read(length)
        except OSError:
            log.exception("读取资源失败: %s", path)
            return fail("assets", E_INTERNAL, "读取资源失败")
        next_offset = offset + len(data)
        return ok("assets", {
            "sub": "get",
            "path": rel,
            "offset": offset,
            "length": len(data),
            "total": int(total),
            "next_offset": next_offset,
            "eof": next_offset >= total,
            "chunk_bytes": ctx.cfg.asset_chunk_bytes,
            "data": base64.b64encode(data).decode("ascii"),
        })

    return fail("assets", E_BAD_PAYLOAD, "sub 必须是 list / stat / get")

