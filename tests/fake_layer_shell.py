#!/usr/bin/python3 -I
"""A fake Wayland compositor that only listens: it offers wl_compositor, wl_shm, wl_output, xdg_wm_base and
zwlr_layer_shell_v1 (version 4) on a private socket, answers a layer window just enough for Quickshell to run it, and
writes one line to a log for every layer-shell request that matters:

    get_layer_surface ns=<namespace> layer=<background|bottom|top|overlay>
    set_layer <layer>
    layer_surface destroy

tests/test_notify.py runs the real, unpatched goose-notify against it to see that a change of the card stack's layer
at run time reaches the compositor as `set_layer` (offscreen Quickshell has no layer shell, and the live Hyprland is
not for tests). It speaks the wire protocol by hand, so it is no compositor: no buffers are read, nothing is drawn.

    XDG_RUNTIME_DIR=<private folder> python3 tests/fake_layer_shell.py LOGFILE [SOCKET_NAME]   # default wayland-fake
"""
import os
import select
import socket
import struct
import sys

LAYERS = {0: 'background', 1: 'bottom', 2: 'top', 3: 'overlay'}
GLOBALS = [(1, 'wl_compositor', 4), (2, 'wl_shm', 1), (3, 'wl_output', 2), (4, 'zwlr_layer_shell_v1', 4), (5, 'xdg_wm_base', 1)]


def pad(data):
    return data + b'\0' * (-len(data) % 4)


def string(text):
    data = text.encode() + b'\0'
    return struct.pack('<I', len(data)) + pad(data)


class Client:
    def __init__(self, sock, log):
        self.sock, self.log = sock, log
        self.buffer = b''
        self.objects = {1: 'wl_display'}
        self.frames = []
        self.attached = 0

    def send(self, ident, opcode, payload=b''):
        self.sock.sendall(struct.pack('<II', ident, ((8 + len(payload)) << 16) | opcode) + payload)

    def request(self, ident, opcode, data):
        kind = self.objects.get(ident)

        def word(index):
            return struct.unpack_from('<I', data, 4 * index)[0]
        if kind == 'wl_display':
            if opcode == 0:                                   # sync
                self.objects[word(0)] = 'wl_callback'
                self.send(word(0), 0, struct.pack('<I', 0))
            elif opcode == 1:                                 # get_registry
                self.objects[word(0)] = 'wl_registry'
                for name, interface, version in GLOBALS:
                    self.send(word(0), 0, struct.pack('<I', name) + string(interface) + struct.pack('<I', version))
        elif kind == 'wl_registry' and opcode == 0:           # bind
            length = word(1)
            interface = data[8:8 + length - 1].decode()
            version, new = struct.unpack_from('<II', data, 8 + len(pad(b'x' * length)))
            self.objects[new] = interface
            if interface == 'wl_output':
                self.send(new, 0, struct.pack('<iiiii', 0, 0, 340, 190, 0) + string('fake') + string('fake') + struct.pack('<i', 0))
                self.send(new, 1, struct.pack('<IiiI', 3, 1280, 720, 60000))
                self.send(new, 3, struct.pack('<i', 1))
                self.send(new, 2)
            elif interface == 'wl_shm':
                self.send(new, 0, struct.pack('<I', 0))
                self.send(new, 0, struct.pack('<I', 1))
        elif kind == 'wl_compositor':
            self.objects[word(0)] = 'wl_surface' if opcode == 0 else 'wl_region'
        elif kind == 'wl_shm' and opcode == 0:
            self.objects[word(0)] = 'wl_shm_pool'
        elif kind == 'wl_shm_pool' and opcode == 0:
            self.objects[word(0)] = 'wl_buffer'
        elif kind == 'wl_surface':
            if opcode == 1:                                   # attach
                self.attached = word(0)
            elif opcode == 3:                                 # frame
                self.objects[word(0)] = 'wl_callback'
                self.frames.append(word(0))
            elif opcode == 6:                                 # commit: every frame callback is done, the buffer is free
                for frame in self.frames:
                    self.send(frame, 0, struct.pack('<I', 1))
                self.frames = []
                if self.attached:                             # (Qt waits for a free buffer once it has used them all)
                    self.send(self.attached, 0)
                    self.attached = 0
        elif kind == 'zwlr_layer_shell_v1' and opcode == 0:   # get_layer_surface
            new, _surface, _output, layer = struct.unpack_from('<IIII', data, 0)
            length = word(4)
            self.objects[new] = 'zwlr_layer_surface_v1'
            self.log.write(f'get_layer_surface ns={data[20:20 + length - 1].decode()} layer={LAYERS[layer]}\n')
            self.send(new, 0, struct.pack('<III', 1, 400, 300))   # configure
        elif kind == 'zwlr_layer_surface_v1':
            if opcode == 8:
                self.log.write(f'set_layer {LAYERS[word(0)]}\n')
            elif opcode == 7:
                self.log.write('layer_surface destroy\n')

    def feed(self, data):
        self.buffer += data
        while len(self.buffer) >= 8:
            ident, head = struct.unpack_from('<II', self.buffer)
            size, opcode = head >> 16, head & 0xffff
            if len(self.buffer) < size:
                break
            body, self.buffer = self.buffer[8:size], self.buffer[size:]
            try:
                self.request(ident, opcode, body)
            except Exception as error:                        # a request this stand-in does not know must not stop it
                self.log.write(f'ERROR {error!r}\n')


def main(log_path, name='wayland-fake'):
    path = os.path.join(os.environ['XDG_RUNTIME_DIR'], name)
    if os.path.exists(path):
        os.unlink(path)
    server = socket.socket(socket.AF_UNIX)
    server.bind(path)
    server.listen(4)
    clients = {}
    with open(log_path, 'w', buffering=1) as log:
        log.write('ready\n')
        while True:
            ready, _, _ = select.select([server] + list(clients), [], [])
            for sock in ready:
                if sock is server:
                    conn, _ = server.accept()
                    clients[conn] = Client(conn, log)
                    continue
                try:
                    data = sock.recvmsg(65536, 4096)[0]        # (file descriptors, if any, are ignored)
                except OSError:
                    data = b''
                if not data:
                    del clients[sock]
                    sock.close()
                    continue
                clients[sock].feed(data)


if __name__ == '__main__':
    main(*sys.argv[1:3])
