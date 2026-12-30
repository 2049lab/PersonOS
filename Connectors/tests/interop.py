"""Optional interoperability checks with the official Python SDKs (see ../README.md)."""

from __future__ import annotations

import asyncio
import json
import os
import secrets
import tempfile
from pathlib import Path
from urllib.parse import urlsplit

import httpx
from a2a.client import A2ACardResolver, ClientConfig, ClientFactory
from a2a.types import SendMessageRequest
from google.protobuf.json_format import MessageToDict, ParseDict
from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

ENTRY = Path(__file__).resolve().parents[1] / "plugins/personos-local/personos.py"
PYTHON = "/usr/bin/python3"
ARGS = ["-IB", str(ENTRY)]
QUERY = {"purpose": "核对参观日期", "scope": "note", "query": "蓝鲸展 开放时间", "limit": 1}
RESULT = {
    "status": "approved",
    "items": [
        {"id": "demo", "kind": "note", "title": "蓝鲸展", "text": "周六", "source": "手记", "created": 1234.5}
    ],
}


async def approve(reader, writer):
    try:
        query = json.loads(await reader.readline())
        if query.pop("client", "") and query == QUERY:
            writer.write(json.dumps(RESULT).encode() + b"\n")
            await writer.drain()
    finally:
        writer.close()


async def mcp(env):
    server = StdioServerParameters(command=PYTHON, args=[*ARGS, "mcp"], env=env)
    async with stdio_client(server) as (reader, writer), ClientSession(reader, writer) as session:
        hello = await session.initialize()
        listed = await session.list_tools()
        assert [tool.name for tool in listed.tools] == ["context_read"]
        assert "hybrid search by default" in listed.tools[0].inputSchema["properties"]["query"]["description"]
        message = await session.call_tool("context_read", QUERY)
        assert not message.isError and message.structuredContent == RESULT
        print("MCP", hello.protocolVersion, "OK")


async def a2a(env):
    token = secrets.token_hex(32)
    server = await asyncio.create_subprocess_exec(
        PYTHON,
        *ARGS,
        "a2a",
        "--port",
        "0",
        stderr=asyncio.subprocess.PIPE,
        env={**env, "PERSONOS_A2A_TOKEN": token},
    )
    try:
        url = urlsplit((await server.stderr.readline()).decode().strip())
        assert url.hostname == "127.0.0.1"
        async with httpx.AsyncClient(trust_env=False, headers={"Authorization": "Bearer " + token}) as http:
            card = await A2ACardResolver(http, f"http://{url.netloc}").get_agent_card()
            assert "hybrid search by default" in card.skills[0].description
            client = ClientFactory(ClientConfig(streaming=False, httpx_client=http)).create(card)
            message = {"role": "ROLE_USER", "messageId": "fixture", "parts": [{"data": QUERY}]}
            request = ParseDict({"message": message}, SendMessageRequest())
            responses = [MessageToDict(response) async for response in client.send_message(request)]
            assert len(responses) == 1 and responses[0]["message"]["parts"][0]["data"] == RESULT
            print("A2A", card.supported_interfaces[0].protocol_version, "OK")
    finally:
        if server.returncode is None:
            server.terminate()
        await server.wait()


async def check():
    with tempfile.TemporaryDirectory(dir="/tmp") as home:
        env = {"HOME": home, "PERSONOS_HOME": home, "PATH": os.environ["PATH"]}
        async with await asyncio.start_unix_server(approve, str(Path(home) / "access.sock")):
            await asyncio.wait_for(mcp(env), 10)
            await asyncio.wait_for(a2a(env), 10)


if __name__ == "__main__":
    asyncio.run(check())
