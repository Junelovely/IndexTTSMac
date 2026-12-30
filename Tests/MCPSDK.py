"""Run from MCPTests.py's disposable home, never against real grants."""
import asyncio
import hashlib
import json
import os
from pathlib import Path
import sys
from importlib.metadata import version
from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

async def main():
    root = Path(os.environ["INDEXTTS_ISOLATED_HOME"])
    assert (root/".mcp-test").exists() and str(root)==os.environ["CFFIXED_USER_HOME"]
    server = StdioServerParameters(command=sys.argv[1],args=["--mcp"],env={k:str(root) for k in ("HOME","CFFIXED_USER_HOME")})
    async with stdio_client(server) as (r,w), ClientSession(r,w) as client:
        hello = await client.initialize()
        assert hello.protocolVersion=="2025-06-18"
        tools = await client.list_tools()
        assert len(tools.tools)==6
        async def invoke(name,**args):
            result = await client.call_tool(name,args)
            obj = result.structuredContent
            assert not result.isError and json.loads(result.content[0].text)==obj, obj.get('error')
            return obj
        assert (await invoke("health"))["preflight"]
        voices = (await invoke("list_voices"))["voices"]
        assert all(v["name"]!="NotShared" for v in voices)
        voices = [v for v in voices if v["name"]=="Example"]
        assert len(voices)==1
        data = await invoke("synthesize",voice_id=voices[0]["voice_id"],text="早上好。\n请进。",seed="478",mood="warm",strength=.75,wait_seconds=60)
        assert data["status"]=="completed"
        audio = Path(data["items"][0]["path"]).read_bytes()
        gui = (root/"gui.wav").read_bytes()
        assert audio[:44]==gui[:44] and audio[44:]==gui[44:]
        assert hashlib.sha256(audio).hexdigest()==data["items"][0]["sha256"]
        print("PASS official Python SDK",version("mcp"),hello.protocolVersion,"6 tools, GUI vs stdio WAV identical, frames",(len(audio)-44)//2,"PCM",hashlib.sha256(audio[44:]).hexdigest())
asyncio.run(main())
