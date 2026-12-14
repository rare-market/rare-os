#!/usr/bin/env python3
"""Rare Rescue: handheld pad and keyboard input as one name per line on stdout.

  python3 -I input.py [--hold SECONDS] [--list]

Names: up down left right a b x y ahold
  a      A (pad), Enter, Space: emitted on release when held less than --hold seconds
  ahold  A held for --hold seconds (default 3), emitted once while still held; its release is silent
  b      B (pad), Esc, Backspace
Reads /dev/input/event* directly (no evdev module, python3 stdlib only). Pads and keyboards are
opened; other devices (IMUs and accelerometers have ABS axes too) are ignored, and ABS axes count
only from a device that also has the pad's A button. Rescans every 2 s for hot-plugged devices.
Never exits on its own; exit 0 on SIGTERM. --list prints the devices it opens to stderr.
"""
import glob
import os
import select
import signal
import struct
import sys
import time

EV_KEY, EV_ABS = 1, 3
BTN_SOUTH, BTN_EAST, BTN_NORTH, BTN_WEST = 304, 305, 307, 308
KEY_ENTER = 28
A_KEYS = {BTN_SOUTH, KEY_ENTER, 96, 57}          # + KPENTER, SPACE
B_KEYS = {BTN_EAST, 1, 14}                       # + ESC, BACKSPACE
BUTTON_KEYS = {BTN_NORTH: "x", BTN_WEST: "y"}
ARROW_KEYS = {103: "up", 108: "down", 105: "left", 106: "right"}
HAT = {16: ("left", "right"), 17: ("up", "down")}
STICK = {0: ("left", "right"), 1: ("up", "down")}
REPEAT_AFTER, REPEAT_EVERY, RESCAN = 0.4, 0.15, 2.0
EVENT = struct.Struct("llHHi")


class Mapper:
    """Pure event -> name logic. feed() and tick() return lists of names; deadline() says when
    tick() next has something to do. Time is always passed in (seconds, any monotonic clock)."""

    def __init__(self, hold=3.0):
        self.hold = hold
        self.devices = {}      # id -> {"pad": bool, "abs": {code: (min, max)}}
        self.a_since = None
        self.a_fired = False
        self.held = {}         # source -> [direction, since, last_emit]
        self.stick = {}        # (dev, axis) -> -1 / 0 / 1
        self.a_dev = None

    def add_device(self, dev, pad, abs_range=None):
        self.devices[dev] = {"pad": pad, "abs": abs_range or {}}

    def remove_device(self, dev):
        """Forget a device that went away, with anything it was holding down."""
        self.devices.pop(dev, None)
        for k in [k for k in self.held if k[0] == dev]:
            del self.held[k]
        for k in [k for k in self.stick if k[0] == dev]:
            del self.stick[k]
        if self.a_dev == dev:
            self.a_since, self.a_fired, self.a_dev = None, False, None

    def _direction(self, source, direction, now, out):
        cur = self.held.get(source)
        if direction is None:
            self.held.pop(source, None)
        elif cur is None or cur[0] != direction:
            self.held[source] = [direction, now, now + REPEAT_AFTER - REPEAT_EVERY]
            out.append(direction)

    def feed(self, dev, typ, code, value, now):
        out = []
        info = self.devices.get(dev)
        if info is None:
            return out
        if typ == EV_KEY:
            if value == 2:                      # key repeat: our own timer does repeating
                return out
            if code in A_KEYS:
                if value == 1:
                    if self.a_since is None:
                        self.a_since, self.a_fired, self.a_dev = now, False, dev
                elif value == 0 and self.a_since is not None:
                    if not self.a_fired:
                        out.append("a" if now - self.a_since < self.hold else "ahold")
                    self.a_since, self.a_fired, self.a_dev = None, False, None
            elif value == 1 and code in B_KEYS:
                out.append("b")
            elif value == 1 and code in BUTTON_KEYS:
                out.append(BUTTON_KEYS[code])
            elif code in ARROW_KEYS:
                self._direction((dev, "key", code), ARROW_KEYS[code] if value == 1 else None, now, out)
        elif typ == EV_ABS and info["pad"]:
            if code in HAT:
                lo, hi = HAT[code]
                d = lo if value < 0 else hi if value > 0 else None
                self._direction((dev, "hat", code), d, now, out)
            elif code in STICK:
                vmin, vmax = info["abs"].get(code, (-32768, 32767))
                mid, half = (vmin + vmax) / 2.0, (vmax - vmin) / 2.0
                state = -1 if value < mid - 0.5 * half else 1 if value > mid + 0.5 * half else 0
                if self.stick.get((dev, code)) != state:
                    self.stick[(dev, code)] = state
                    lo, hi = STICK[code]
                    self._direction((dev, "stick", code), lo if state < 0 else hi if state > 0 else None, now, out)
        return out

    def tick(self, now):
        out = []
        if self.a_since is not None and not self.a_fired and now - self.a_since >= self.hold:
            self.a_fired = True
            out.append("ahold")
        for h in self.held.values():
            if now - h[1] >= REPEAT_AFTER and now - h[2] >= REPEAT_EVERY:
                h[2] = now
                out.append(h[0])
        return out

    def deadline(self):
        """Time at which tick() next produces something, or None."""
        times = []
        if self.a_since is not None and not self.a_fired:
            times.append(self.a_since + self.hold)
        for h in self.held.values():
            times.append(max(h[1] + REPEAT_AFTER, h[2] + REPEAT_EVERY))
        return min(times) if times else None


# ---------------------------------------------------------------- devices (Linux only)

def _ioc_read(nr, size):
    return (2 << 30) | (size << 16) | (ord("E") << 8) | nr


def probe(fd):
    """(relevant, is_pad, {abs code: (min, max)}) for an open event device."""
    import fcntl
    buf = bytearray(96)
    try:
        fcntl.ioctl(fd, _ioc_read(0x20 + EV_KEY, len(buf)), buf)
    except OSError:
        return False, False, {}
    bit = lambda n: bool(buf[n // 8] & (1 << (n % 8)))  # noqa: E731
    pad, keyboard = bit(BTN_SOUTH), bit(KEY_ENTER)
    ranges = {}
    if pad:
        for axis in STICK:
            ab = bytearray(24)
            try:
                fcntl.ioctl(fd, _ioc_read(0x40 + axis, 24), ab)
                _, vmin, vmax = struct.unpack("3i", bytes(ab[:12]))
                if vmax > vmin:
                    ranges[axis] = (vmin, vmax)
            except OSError:
                pass
    return pad or keyboard, pad, ranges


def main(argv):
    hold, list_devices = 3.0, False
    args = list(argv)
    while args:
        a = args.pop(0)
        if a == "--hold" and args:
            hold = float(args.pop(0))
        elif a == "--list":
            list_devices = True
        else:
            print(__doc__, file=sys.stderr)
            return 2
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    mapper = Mapper(hold)
    fds = {}          # fd -> path
    ignored = set()
    next_scan = 0.0
    while True:
        now = time.monotonic()
        if now >= next_scan:
            next_scan = now + RESCAN
            paths = set(glob.glob("/dev/input/event*"))
            ignored &= paths
            for fd, p in list(fds.items()):
                if p not in paths:
                    os.close(fd)
                    del fds[fd]
                    mapper.remove_device(fd)
            for p in sorted(paths - set(fds.values()) - ignored):
                try:
                    fd = os.open(p, os.O_RDONLY | os.O_NONBLOCK)
                except OSError:
                    continue            # retry at the next scan
                ok, pad, ranges = probe(fd)
                if not ok:
                    os.close(fd)
                    ignored.add(p)
                    continue
                fds[fd] = p
                mapper.add_device(fd, pad, ranges)
                if list_devices:
                    print(f"input: {p} {'pad' if pad else 'keyboard'}", file=sys.stderr, flush=True)
        dl = mapper.deadline()
        timeout = max(0.0, min(next_scan, dl if dl is not None else next_scan) - time.monotonic())
        try:
            ready = select.select(list(fds), [], [], timeout)[0] if fds else (time.sleep(timeout) or [])
        except (OSError, ValueError):
            ready = []
            time.sleep(min(timeout, 0.2))
        names = []
        for fd in ready:
            try:
                data = os.read(fd, EVENT.size * 64)
            except BlockingIOError:
                continue
            except OSError:             # unplugged
                os.close(fd)
                fds.pop(fd, None)
                mapper.remove_device(fd)
                continue
            for off in range(0, len(data) - EVENT.size + 1, EVENT.size):
                _, _, typ, code, value = EVENT.unpack_from(data, off)
                names += mapper.feed(fd, typ, code, value, time.monotonic())
        names += mapper.tick(time.monotonic())
        if names:
            sys.stdout.write("".join(n + "\n" for n in names))
            sys.stdout.flush()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
