#!/usr/bin/env python3
"""Exercise the installed portable UI using tauri-driver and its bundled demo."""
import json
import re
import sys
import time
import urllib.error
import urllib.request

base = "http://127.0.0.1:4444"


def request(method, path, body=None):
    raw = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(base + path, raw, {"Content-Type": "application/json"}, method=method)
    try:
        with urllib.request.urlopen(req, timeout=30) as reply:
            return json.load(reply)["value"]
    except urllib.error.HTTPError as error:
        raise RuntimeError(error.read().decode()) from error


def wait(check, timeout=60):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            result = check()
        except (OSError, RuntimeError):
            result = None
        if result:
            return result
        time.sleep(0.35)
    raise RuntimeError("The installed application did not reach the expected state.")


def verify_agent(port):
    endpoint = f"http://127.0.0.1:{port}/mcp"
    headers = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
    def call(method, params, identifier=None):
        body = {"jsonrpc": "2.0", "method": method, "params": params}
        if identifier is not None:
            body["id"] = identifier
        req = urllib.request.Request(endpoint, json.dumps(body).encode(), headers, method="POST")
        with urllib.request.urlopen(req, timeout=30) as reply:
            if session := reply.headers.get("Mcp-Session-Id"):
                headers["Mcp-Session-Id"] = session
            if identifier is None:
                return
            if reply.headers.get_content_type() == "text/event-stream":
                for line in reply:
                    if line.startswith(b"data:") and line[5:].strip():
                        message = json.loads(line[5:])
                        if message.get("id") == identifier:
                            return message["result"]
                raise RuntimeError("MCP stream ended before returning a result")
            return json.load(reply)["result"]
    hello = call("initialize", {"protocolVersion": "2025-11-25", "capabilities": {},
                                "clientInfo": {"name": "Portable replay check", "version": "1"}}, 1)
    headers["MCP-Protocol-Version"] = hello["protocolVersion"]
    call("notifications/initialized", {})
    names = {t["name"] for t in call("tools/list", {}, 2)["tools"]}
    assert {"read_trouble_codes", "read_sensors", "show_code_explanation"} <= names, names
    result = call("tools/call", {"name": "read_trouble_codes", "arguments": {}}, 3)
    assert not result.get("isError") and "P0301" in str(result) and "P0420" in str(result), result
    print("Loopback MCP initialized, listed tools and read both demo codes.")


if __name__ == "__main__":
    wait(lambda: request("GET", "/status"), 15)
    session = request("POST", "/session", {"capabilities": {"alwaysMatch": {"tauri:options": {"application": sys.argv[1]}}}})
    path = "/session/" + session["sessionId"]
    def js(script):
        return request("POST", path + "/execute/sync", {"script": script, "args": []})
    try:
        wait(lambda: js("return document.getElementById('workshop-import') !== null"))
        js("window.__TAURI__.event.emit('connect-elm', {serialPort:'DEMO MODE', baudRate:38400, protocol:0}); return true;")
        wait(lambda: js("return !!window.connected"))
        js("document.getElementById('dtc-scan-button').click(); return true;")
        result = wait(lambda: js("const s=document.getElementById('dtc-list').textContent; return s.includes('P0301') && s.includes('P0420') ? s : null;"))
        print("Installed demo connected and displayed P0301 and P0420. UI result length", len(result))
        js("document.getElementById('agent-start').click(); return true;")
        port = wait(lambda: re.search(r"PORT (\d+)", js("return document.getElementById('agent-status-line').textContent")))
        try:
            verify_agent(int(port.group(1)))
        finally:
            js("document.getElementById('agent-stop').click(); return true;")
    finally:
        request("DELETE", path)
