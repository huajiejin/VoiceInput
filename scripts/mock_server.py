#!/usr/bin/env python3
"""模拟 OpenAI 转写接口，用于测试和排查。用法：python3 scripts/mock_server.py [端口，默认 9932]

模型名决定返回什么：good 成功、missing 模型不存在、loading 模型加载中、slow 等 5 秒、redirect 跳转。
API Key 填 bad 时返回 401。
"""
import json
import re
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Handler(BaseHTTPRequestHandler):
    def reply(self, status, body, headers=None):
        data = json.dumps(body, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        if self.path != "/v1/audio/transcriptions":
            return self.reply(404, {"error": {"message": "File Not Found", "type": "not_found_error", "code": 404}})
        auth = self.headers.get("Authorization")
        if auth == "Bearer bad":
            return self.reply(401, {"error": {"message": "Invalid API Key"}})

        boundary = re.search(r"boundary=(.+)", self.headers["Content-Type"]).group(1).encode()
        fields = {}
        for part in body.split(b"--" + boundary)[1:-1]:
            head, _, value = part[2:-2].partition(b"\r\n\r\n")
            fields[re.search(rb'name="(\w+)"', head).group(1).decode()] = value
        if fields.get("response_format") != b"json" or not fields.get("file", b"").startswith(b"RIFF"):
            return self.reply(400, {"error": {"message": "bad form"}})

        model = fields["model"].decode()
        if model == "missing":
            return self.reply(400, {"error": {"code": 400, "message": f"model '{model}' not found", "type": "invalid_request_error"}})
        if model == "loading":
            return self.reply(503, {"error": {"code": 503, "message": "Loading model", "type": "unavailable_error"}})
        if model == "redirect":
            return self.reply(307, {}, {"Location": "http://127.0.0.1:9/elsewhere"})
        if model == "slow":
            time.sleep(5)
        self.reply(200, {"text": f"你好 world {len(fields['file'])} {'auth' if auth else 'noauth'}", "usage": {}})

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 9932
    print(f"模拟服务：http://127.0.0.1:{port}/v1")
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
