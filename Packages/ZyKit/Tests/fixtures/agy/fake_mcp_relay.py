"""Stands in for the app's MCP helper in the AgentHost tests (Python 3.9
standard library). Like the helper it relays newline-delimited messages
between standard input/output and the app's Unix socket, and first sends
the hello notification with the token from ZYDIVE_TOKEN. The socket path
comes from `--socket PATH` (the tests' server listens in a temporary
folder).
"""
import json
import os
import socket
import sys
import threading

path = sys.argv[sys.argv.index("--socket") + 1]
sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
sock.connect(path)
params = {"relay": "test-relay", "version": 1}
token = os.environ.get("ZYDIVE_TOKEN")
if token:
    params["token"] = token
sock.sendall((json.dumps({"jsonrpc": "2.0", "method": "zydive/hello", "params": params}) + "\n").encode())


def pump_back():
    f = sock.makefile("rb")
    for line in f:
        sys.stdout.buffer.write(line)
        sys.stdout.buffer.flush()
    os._exit(0)


threading.Thread(target=pump_back, daemon=True).start()
for line in sys.stdin.buffer:
    sock.sendall(line)
sock.shutdown(socket.SHUT_RDWR)
