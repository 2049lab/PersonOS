"""Read only the user's authorized WeFlow loopback API. See docs/wechat.md."""
from __future__ import annotations

import http.client
import json
import re
import time

MAX_RESPONSE = 64 * 1024 * 1024


class Issue(Exception):
    """A safe error description, without a URL, token, contact, or response body."""


class TooLarge(Issue):
    pass


def decode(data: bytes) -> dict:
    try:
        result = json.loads(data)
    except (ValueError, RecursionError) as exc:
        raise Issue("本机返回的内容无法解析。") from exc
    if not isinstance(result, dict):
        raise Issue("本机返回的格式无法识别。")
    return result


class Loopback:
    """IPv4 loopback only. No redirects, cookies or proxy."""

    routes: tuple[str, ...] = ()
    public = None

    def __init__(self, token: str, port: int):
        self.token, self.port = token.strip(), port

    def failure(self, response: http.client.HTTPResponse) -> Issue:
        if response.status in (401, 403):
            return Issue("未获本机接口授权")
        return Issue(f"HTTP {response.status}")

    def request(self, path: str, payload: dict | None = None) -> bytes:
        if path.split("?")[0] not in self.routes:
            raise Issue("不支持的本机接口。")
        headers = {}
        if path != self.public:
            if not self.token or not re.fullmatch("[!-~]+", self.token):
                raise Issue("请输入本机服务的访问令牌。")
            headers["Authorization"] = "Bearer " + self.token
        if payload is not None:
            headers["Content-Type"] = "application/json"
        for attempt in range(2):
            conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=35 if payload or "?" in path else 12)
            try:
                conn.request("POST" if payload else "GET", path, headers=headers,
                             body=json.dumps(payload).encode() if payload else None)
                response = conn.getresponse()
                if response.status == 413 or (response.length or 0) > MAX_RESPONSE:
                    raise TooLarge("Response too large")
                if response.status == 400 and payload and "cursor" in payload["input"]:
                    raise CursorExpired("分页已失效，下次重新读取。")
                if response.status == 429:
                    raise Issue("请求过于频繁，稍后重试。")
                if response.status != 200:
                    raise self.failure(response)
                raw = response.read(MAX_RESPONSE + 1)
                if len(raw) > MAX_RESPONSE:
                    raise TooLarge("Response too large")
                if response.length:
                    raise Issue("Short response")
                return raw
            except (OSError, http.client.HTTPException) as exc:
                if attempt:
                    raise Issue("请确认本机服务已启动，接口和端口可用。") from exc
                time.sleep(0.4)
            finally:
                conn.close()
        raise Issue("本机读取失败")

class CursorExpired(Issue):
    pass


class WeFlow(Loopback):
    """WeFlow Lite 1.6 Integration API, using only account, directory and message reads."""

    routes = ("/v1/query", "/v1/capabilities")
    operations = {"accounts.list": "授权账号信息", "conversations.list": "会话列表", "messages.list": "消息分页"}
    last_request = 0.0

    @staticmethod
    def probe(port: int) -> None:
        """Check the v1.6 challenge before supplying a credential to a local service."""
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        try:
            conn.request("GET", "/v1/capabilities")
            response = conn.getresponse()
            if (response.status != 401 or
                    response.getheader("WWW-Authenticate") != 'Bearer realm="WeFlow-Lite integrations"'):
                raise Issue("端口上的服务与 WeFlow Lite 不匹配，请核对端口。")
        except (OSError, http.client.HTTPException) as exc:
            raise Issue("未检测到服务，请检查 WeFlow 是否已开启服务并核对端口。") from exc
        finally:
            conn.close()

    # Only fixed local text reaches the UI. Never echo server-supplied content.
    guidance = {
        "APPLICATION_LOCKED": "请先解锁 WeFlow，再重试。",
        "ACCOUNT_NOT_ACTIVE": "请在 WeFlow 切换到创建授权时的微信账号。",
        "ACCOUNT_CONTEXT_CHANGED": "WeFlow 当前账号已变化，请切回授权账号再试。",
        "AUTHORIZATION_REVOKED": "授权已过期或撤销，请在 WeFlow 重新创建授权并用新凭据连接。",
        "SCOPE_DENIED": "请重新授权账号信息、会话列表和消息分页，再用新凭据连接。",
        "CONVERSATION_DENIED": "请在 WeFlow 检查授权的会话范围，再刷新会话目录。",
        "TIME_RANGE_DENIED": "请核对授权的消息时间范围。同步全部历史时，创建授权时留空起止时间。",
        "CAPABILITY_UNAVAILABLE": "请确认 WeFlow 版本支持数据集成，并能在其中查看微信会话。",
        "SERVICE_STOPPED": "请在 WeFlow 的「数据集成中心」点「开启服务」。",
        "BACKEND_UNAVAILABLE": "请确认 WeFlow 能显示微信会话，服务已开启，再重试。",
    }

    def failure(self, response: http.client.HTTPResponse) -> Issue:
        try:
            body = decode(response.read(4096))
        except Issue:
            body = {}
        error = body.get("error")
        code = error.get("code") if isinstance(error, dict) else None
        if isinstance(code, str) and code in self.guidance:
            return Issue(self.guidance[code])
        if response.status == 401:
            return Issue("应用凭据无效或已过期，请在 WeFlow 重新创建授权并复制新凭据。")
        if response.status == 403:
            return Issue(self.guidance["SCOPE_DENIED"])
        if response.status >= 500:
            return Issue(self.guidance["BACKEND_UNAVAILABLE"])
        return Issue(f"WeFlow 请求失败（HTTP {response.status}），请检查本机服务版本。")

    def page(self, operation, **params):
        if operation not in self.operations:
            raise Issue("只支持读取微信。")
        # Leave headroom under WeFlow's per-application limit of 120 calls per minute.
        wait = self.last_request + 0.56 - time.monotonic()
        if wait > 0:
            time.sleep(wait)
        self.last_request = time.monotonic()
        raw = self.request("/v1/query", {"operation": operation, "input": params})
        body = decode(raw)
        data = body.get("data")
        if (body.get("schema") != "weflow-lite.integration.result.v1" or body.get("operation") != operation
                or not isinstance(data, dict) or not isinstance(data.get("items"), list)
                or not all(isinstance(row, dict) for row in data["items"])):
            raise Issue("WeFlow 返回格式不匹配，请检查版本。")
        cursor = data.get("nextCursor", "")
        if not isinstance(cursor, str) or len(cursor) > 16384 or cursor and cursor == params.get("cursor"):
            raise Issue("WeFlow 分页位置无效。")
        return data["items"], cursor

    def account(self):
        self.probe(self.port)
        body = decode(self.request("/v1/capabilities"))
        caps = body.get("capabilities")
        if body.get("version") != "1" or not isinstance(caps, list):
            raise Issue("无法读取授权信息，请检查 WeFlow 版本。")
        available = set()
        for item in caps:
            if not isinstance(item, dict) or not isinstance(item.get("operation"), str):
                raise Issue("WeFlow 返回的授权信息不完整。")
            if item["operation"] not in self.operations:
                continue
            if item.get("available") is not True:
                reason = item.get("reason")
                if isinstance(reason, str) and reason in self.guidance:
                    raise Issue(self.guidance[reason])
                raise Issue(self.guidance["BACKEND_UNAVAILABLE"])
            available.add(item["operation"])
        missing = [label for key, label in self.operations.items() if key not in available]
        if missing:
            raise Issue("缺少「" + "」「".join(missing) + "」权限，请在 WeFlow 补齐授权后用新凭据连接。")
        rows, _ = self.page("accounts.list")
        if len(rows) != 1 or not rows[0].get("id") or rows[0].get("ready") is not True:
            raise Issue("请确认 WeFlow 的授权账号已就绪。")
        return rows[0]["id"]

    def directory(self):
        entries = {}
        cursor = ""
        visited = set()
        while True:
            params = dict(limit=200)
            if cursor:
                params["cursor"] = cursor
            items, cursor = self.page("conversations.list", **params)
            for row in items:
                key = row.get("id")
                if not isinstance(key, str) or not key or key in entries:
                    raise Issue("会话编号缺失或重复，请刷新。")
                kinds = {1: ("1", "私聊"), 2: ("2", "群聊"), 3: ("service", "公众号"), 4: ("service", "系统")}
                kind, label = kinds.get(row.get("kind"), ("service", "其他"))
                entries[key] = (row.get("displayName") or key, kind, label, len(entries))
            if not cursor:
                return entries
            if cursor in visited:
                raise Issue("WeFlow 会话目录分页重复。")
            visited.add(cursor)

    def messages(self, key, since, cursor, limit):
        params = dict(conversationId=key, limit=limit)
        if since:
            params["startTimeUnixMs"] = since * 1000
        if cursor:
            params["cursor"] = cursor
        rows, next_cursor = self.page("messages.list", **params)
        if any(row.get("conversationId") != key for row in rows):
            raise Issue("WeFlow 返回了其他会话的消息。")
        return rows, next_cursor
