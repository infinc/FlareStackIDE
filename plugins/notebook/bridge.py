import json
import os
import shutil
import signal
import sys
import tempfile
import time

LIMIT = 20_000_000
wire = os.fdopen(os.dup(1), "w", encoding="utf-8", errors="replace", newline="\n")
os.dup2(2, 1)


def emit(**event):
    wire.write(json.dumps(event, default=str, ensure_ascii=True) + "\n")
    wire.flush()


try:
    import ipykernel  # noqa: F401
    import zmq
    from jupyter_client.kernelspec import KernelSpec, NoSuchKernel
    from jupyter_client.manager import KernelManager
except ImportError as error:
    emit(ev="missing", module=error.name or str(error), python=sys.executable)
    sys.exit(0)

FORWARD = {"status", "execute_input", "stream", "display_data", "execute_result", "update_display_data", "clear_output", "error"}


def sweep():
    for entry in os.scandir("/tmp"):
        owner = entry.name.split("-")[1:2]
        if not entry.name.startswith("fsnb-") or not owner or not owner[0].isdigit():
            continue
        try:
            if entry.is_dir(follow_symlinks=False) and entry.stat(follow_symlinks=False).st_uid == os.getuid():
                os.kill(int(owner[0]), 0)
        except ProcessLookupError:
            shutil.rmtree(entry.path, ignore_errors=True)
        except OSError:
            pass


class Bridge:
    def __init__(self, language, name):
        sweep()
        self.folder = tempfile.mkdtemp(prefix=f"fsnb-{os.getpid()}-", dir="/tmp")
        self.manager = KernelManager(transport="ipc", ip=os.path.join(self.folder, "s"), connection_file=os.path.join(self.folder, "k.json"))
        self.manager.shutdown_wait_time = 3
        if language == "python":
            self.manager._kernel_spec = KernelSpec(
                argv=[sys.executable, "-m", "ipykernel_launcher", "-f", "{connection_file}"],
                display_name="Python", language="python", interrupt_mode="signal")
        else:
            self.manager.kernel_name = name
        self.client = None
        self.buffer = b""
        self.reply = None
        self.stopped = False
        self.used = {}

    def start(self):
        self.manager.start_kernel(cwd=os.getcwd())
        emit(ev="started", pid=self.pid())
        self.client = self.manager.client()
        self.client.start_channels()
        self.client.wait_for_ready(timeout=60)
        emit(ev="ready", pid=self.pid())

    def pid(self):
        return getattr(self.manager.provisioner, "pid", None)

    def stop(self):
        if self.stopped:
            return self.clean()
        self.stopped = True
        try:
            if self.client:
                self.client.stop_channels()
            if self.manager.has_kernel:
                self.manager.shutdown_kernel(now=False)
        except Exception as error:
            print(error, file=sys.stderr)
            try:
                self.manager.shutdown_kernel(now=True)
            except Exception:
                pass
        self.clean()

    def clean(self):
        shutil.rmtree(self.folder, ignore_errors=True)

    def commands(self):
        data = os.read(0, 1 << 20)
        if not data:
            return False
        self.buffer += data
        *lines, self.buffer = self.buffer.split(b"\n")
        for line in lines:
            command = json.loads(line)
            op = command["op"]
            if op == "execute":
                message = self.client.execute(command["code"], store_history=True, allow_stdin=False, stop_on_error=True)
                emit(ev="sent", key=command["key"], msg_id=message)
            elif op == "interrupt":
                self.manager.interrupt_kernel()
            elif op == "shutdown":
                return False
        return True

    def forward(self, channel, kind):
        until = time.monotonic() + 0.05
        while channel.msg_ready():
            _, parts = self.client.session.feed_identities(channel.socket.recv_multipart())
            if kind == "iopub" and self.full(parts):
                if time.monotonic() > until:
                    return False
                continue
            message = self.client.session.deserialize(parts)
            parent = message.get("parent_header", {}).get("msg_id", "")
            type_, content = message["header"]["msg_type"], message["content"]
            if kind == "stdin":
                emit(ev="input", msg_id=parent)
            elif kind == "shell":
                if type_ == "execute_reply":
                    emit(ev="reply", msg_id=parent, status=content.get("status"), execution_count=content.get("execution_count"))
            elif type_ in FORWARD:
                self.record(parent, type_, content)
            if time.monotonic() > until:
                return False
        return True

    def full(self, parts):
        if json.loads(parts[1])["msg_type"] not in ("stream", "display_data", "execute_result"):
            return False
        return self.used.get(json.loads(parts[2]).get("msg_id", ""), 0) > LIMIT

    def record(self, parent, type_, content):
        if type_ == "clear_output":
            self.used.pop(parent, None)
        elif type_ in ("stream", "display_data", "execute_result", "error", "update_display_data"):
            used = self.used.get(parent, 0)
            if used > LIMIT:
                return
            size = len(content.get("text", "")) if type_ == "stream" else len(json.dumps(content, default=str))
            if type_ != "update_display_data":
                self.used[parent] = used + size
            if used + size > LIMIT:
                if type_ == "stream":
                    content["text"] = content["text"][:LIMIT - used + 1]
                else:
                    type_, content = "oversize", {}
        emit(ev="msg", msg_id=parent, type=type_, content=content)

    def loop(self):
        client = self.client
        poller = zmq.Poller()
        poller.register(0, zmq.POLLIN)
        channels = {client.iopub_channel.socket: (client.iopub_channel, "iopub"), client.shell_channel.socket: (client.shell_channel, "shell"),
                    client.stdin_channel.socket: (client.stdin_channel, "stdin")}
        for socket in channels:
            poller.register(socket, zmq.POLLIN)
        checked, drained = time.monotonic(), True
        while True:
            ready = dict(poller.poll(200 if drained else 0))
            drained = all([self.forward(channel, kind) for channel, kind in channels.values()])
            if ready.get(0) and not self.commands():
                return
            if time.monotonic() - checked > 0.5:
                checked = time.monotonic()
                if not self.manager.is_alive():
                    while not all([self.forward(channel, kind) for channel, kind in channels.values()]):
                        pass
                    self.stopped = True
                    self.manager.cleanup_resources()
                    emit(ev="died")
                    return


def main():
    bridge = Bridge(sys.argv[1], sys.argv[2])

    def quit_(*_):
        raise SystemExit(0)

    signal.signal(signal.SIGTERM, quit_)
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    try:
        bridge.start()
        bridge.loop()
    except NoSuchKernel as error:
        emit(ev="failed", message="kernel not found: " + str(error.name))
    except (BrokenPipeError, SystemExit):
        pass
    except Exception as error:
        emit(ev="failed", message=f"{type(error).__name__}: {error}")
    finally:
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        bridge.stop()


main()
