"""A tiny fake ComfyUI server for testing ComfyGen without a GPU.

It mimics the real endpoints the app uses: /system_stats, /object_info,
/prompt, /ws (progress + binary previews), /history, /view, /interrupt, /queue.

    pip install aiohttp pillow
    python tool/mock_comfy_server.py --port 8188

Put "FAIL" in a prompt to simulate a ComfyUI execution error.
"""
import argparse
import asyncio
import io
import json
import struct
import uuid

from aiohttp import web
from PIL import Image, ImageDraw

CHECKPOINTS = ["v1-5-pruned-emaonly.safetensors", "sd_xl_base_1.0.safetensors", "flux1-dev-fp8.safetensors"]
SAMPLERS = ["euler", "euler_ancestral", "dpmpp_2m", "dpmpp_2m_sde", "lcm"]
SCHEDULERS = ["normal", "karras", "exponential", "sgm_uniform", "simple"]

sockets: dict[str, web.WebSocketResponse] = {}
history: dict[str, dict] = {}
images: dict[str, bytes] = {}
last_prompt: dict = {}
interrupted: set[str] = set()
running: set[str] = set()
counter = 0


async def system_stats(_):
    return web.json_response({
        "system": {"os": "nt", "comfyui_version": "0.3.75", "python_version": "3.12"},
        "devices": [{"name": "cuda:0 NVIDIA GeForce RTX 4090 : cudaMallocAsync", "type": "cuda"}],
    })


async def object_info(req):
    cls = req.match_info["cls"]
    if cls == "CheckpointLoaderSimple":  # classic combo format
        return web.json_response({cls: {"input": {"required": {"ckpt_name": [CHECKPOINTS, {"tooltip": "x"}]}}}})
    if cls == "KSampler":  # newer COMBO format
        return web.json_response({cls: {"input": {"required": {
            "sampler_name": ["COMBO", {"options": SAMPLERS}],
            "scheduler": ["COMBO", {"options": SCHEDULERS}],
        }}}})
    return web.json_response({})


async def ws_handler(req):
    ws = web.WebSocketResponse()
    await ws.prepare(req)
    cid = req.query.get("clientId", "anon")
    sockets[cid] = ws
    await ws.send_json({"type": "status", "data": {"status": {"exec_info": {"queue_remaining": 0}}, "sid": cid}})
    async for _ in ws:
        pass
    sockets.pop(cid, None)
    return ws


def render(text, w, h, step=None):
    img = Image.new("RGB", (w, h), (40 + (step or 0) * 8 % 200, 60, 120))
    d = ImageDraw.Draw(img)
    d.text((20, 20), (f"step {step}: " if step is not None else "") + text[:60], fill=(255, 255, 255))
    buf = io.BytesIO()
    if step is None:
        img.save(buf, "PNG")
    else:
        img.resize((w // 8, h // 8)).save(buf, "JPEG")
    return buf.getvalue()


async def run(pid, cid, prompt):
    async def send(obj):
        ws = sockets.get(cid)
        if ws is not None and not ws.closed:
            if isinstance(obj, bytes):
                await ws.send_bytes(obj)
            else:
                await ws.send_json(obj)

    text = next((n["inputs"].get("text", "") for n in prompt.values()
                 if n.get("class_type") == "CLIPTextEncode"), "")
    size = next((n["inputs"] for n in prompt.values() if n.get("class_type") == "EmptyLatentImage"),
                {"width": 512, "height": 512})
    steps = next((n["inputs"].get("steps", 20) for n in prompt.values() if "Sampler" in n.get("class_type", "")), 20)
    sampler_id = next((k for k, n in prompt.items() if "Sampler" in n.get("class_type", "")), None)
    await asyncio.sleep(0.2)
    await send({"type": "execution_start", "data": {"prompt_id": pid}})
    for nid in prompt:
        if pid in interrupted:
            await send({"type": "execution_interrupted", "data": {"prompt_id": pid, "node_id": nid}})
            history[pid] = {"prompt": [], "outputs": {}, "status": {"status_str": "error", "completed": False, "messages": []}}
            return
        await send({"type": "executing", "data": {"node": nid, "display_node": nid, "prompt_id": pid}})
        if nid == sampler_id:
            if "FAIL" in text:
                err = {"prompt_id": pid, "node_id": nid, "node_type": "KSampler",
                       "exception_message": "CUDA out of memory (simulated)"}
                await send({"type": "execution_error", "data": err})
                history[pid] = {"prompt": [], "outputs": {}, "status": {
                    "status_str": "error", "completed": False, "messages": [["execution_error", err]]}}
                return
            for s in range(1, steps + 1):
                await asyncio.sleep(0.05)
                await send({"type": "progress", "data": {"value": s, "max": steps, "prompt_id": pid, "node": nid}})
                if s % 4 == 0:
                    await send(struct.pack(">II", 1, 1) + render(text, size["width"], size["height"], s))
        await asyncio.sleep(0.05)
    global counter
    counter += 1
    fname = f"ComfyGen_{counter:05d}_.png"
    images[fname] = render(text, size["width"], size["height"])
    save_id = next(k for k, n in prompt.items() if n.get("class_type") == "SaveImage")
    history[pid] = {
        "prompt": [counter, pid, prompt, {}, [save_id]],
        "outputs": {save_id: {"images": [{"filename": fname, "subfolder": "", "type": "output"}]}},
        "status": {"status_str": "success", "completed": True, "messages": []},
    }
    await send({"type": "executing", "data": {"node": None, "prompt_id": pid}})
    await send({"type": "execution_success", "data": {"prompt_id": pid}})


async def post_prompt(req):
    body = await req.json()
    prompt = body.get("prompt", {})
    last_prompt.clear()
    last_prompt.update(body)
    for nid, n in prompt.items():
        if n.get("class_type") == "CheckpointLoaderSimple" and n["inputs"].get("ckpt_name") not in CHECKPOINTS:
            return web.json_response({
                "error": {"type": "prompt_outputs_failed_validation", "message": "Prompt outputs failed validation", "details": ""},
                "node_errors": {nid: {"errors": [{"type": "value_not_in_list", "message": "Value not in list",
                                                  "details": f"ckpt_name: '{n['inputs'].get('ckpt_name')}' not in list"}],
                                      "dependent_outputs": [], "class_type": "CheckpointLoaderSimple"}},
            }, status=400)
    if not any(n.get("class_type") == "SaveImage" for n in prompt.values()):
        return web.json_response({"error": {"type": "prompt_no_outputs", "message": "Prompt has no outputs", "details": ""},
                                  "node_errors": {}}, status=400)
    pid = str(uuid.uuid4())
    running.add(pid)
    task = asyncio.create_task(run(pid, body.get("client_id", ""), prompt))
    task.add_done_callback(lambda _: running.discard(pid))
    return web.json_response({"prompt_id": pid, "number": counter, "node_errors": {}})


async def get_history(req):
    pid = req.match_info["pid"]
    return web.json_response({pid: history[pid]} if pid in history else {})


async def view(req):
    data = images.get(req.query.get("filename", ""))
    if data is None:
        return web.Response(status=404)
    return web.Response(body=data, content_type="image/png")


async def interrupt(_):
    interrupted.update(running)
    return web.Response()


async def queue(req):
    body = await req.json()
    interrupted.update(body.get("delete", []))
    return web.Response()


async def debug_last(_):
    return web.json_response(last_prompt)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=8188)
    args = ap.parse_args()
    app = web.Application()
    app.router.add_get("/system_stats", system_stats)
    app.router.add_get("/object_info/{cls}", object_info)
    app.router.add_get("/ws", ws_handler)
    app.router.add_post("/prompt", post_prompt)
    app.router.add_get("/history/{pid}", get_history)
    app.router.add_get("/view", view)
    app.router.add_post("/interrupt", interrupt)
    app.router.add_post("/queue", queue)
    app.router.add_get("/_debug/last", debug_last)
    web.run_app(app, host="127.0.0.1", port=args.port, print=None)


if __name__ == "__main__":
    main()
