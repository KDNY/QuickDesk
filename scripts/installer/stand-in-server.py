"""Stand-in for the support server in test-install.ps1: gives a device ID and accepts the host's connection.

Usage: python stand-in-server.py <certificate.pem> <key.pem> [API key it asks for], prints a line for every step. Never use it for anything else.
"""
import ssl
import sys

from aiohttp import web


@web.middleware
async def check_api_key(request, handler):
    if len(sys.argv) > 3 and request.method == "POST" and request.headers.get("X-API-Key") != sys.argv[3]:
        print("refused", request.path, flush=True)
        return web.json_response({"status": 403, "code": "INVALID_API_KEY"}, status=403)
    return await handler(request)


async def provision(request):
    print("provision", flush=True)
    return web.json_response({"device_id": "100000001", "device_secret": "x" * 43, "is_new": True})


async def signal_token(request):
    print("signal token", flush=True)
    return web.json_response({"signal_token": "t" * 32, "expires_at": "2099-01-01T00:00:00Z"})


async def signal(request):
    socket = web.WebSocketResponse()
    await socket.prepare(request)
    hello = await socket.receive_json()
    await socket.send_json({"type": "auth_ok"})
    print("online:", hello.get("role"), flush=True)
    async for _ in socket:
        pass
    print("offline:", hello.get("role"), flush=True)
    return socket


async def anything(request):
    return web.json_response({})


app = web.Application(middlewares=[check_api_key])
app.router.add_post("/v1/devices:provision", provision)
app.router.add_post("/v1/devices/{id}/signal-tokens", signal_token)
app.router.add_get("/v1/realtime/signal", signal)
app.router.add_route("*", "/{path:.*}", anything)
tls = ssl.create_default_context(ssl.Purpose.CLIENT_AUTH)
tls.load_cert_chain(sys.argv[1], sys.argv[2])
web.run_app(app, host="127.0.0.1", port=443, ssl_context=tls, print=None)
