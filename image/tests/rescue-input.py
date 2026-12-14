#!/usr/bin/env python3
"""Tests for image/installer/rescue/input.py's event mapping (no /dev/input needed).
  python3 image/tests/rescue-input.py
"""
import importlib.util
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("rescue_input", os.path.join(HERE, "..", "installer", "rescue", "input.py"))
ri = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ri)

KEY, ABS = ri.EV_KEY, ri.EV_ABS
PAD, KBD, IMU = 1, 2, 3


def mapper(hold=3.0):
    m = ri.Mapper(hold)
    m.add_device(PAD, True, {0: (-32768, 32767), 1: (-32768, 32767)})
    m.add_device(KBD, False)
    m.add_device(IMU, False)   # an accelerometer: has ABS axes, no A button
    return m


class Mapping(unittest.TestCase):
    def test_a_short_press_is_a_on_release(self):
        m = mapper()
        self.assertEqual(m.feed(PAD, KEY, 304, 1, 10.0), [])
        self.assertEqual(m.feed(PAD, KEY, 304, 0, 10.2), ["a"])

    def test_a_hold_fires_once_and_release_is_silent(self):
        m = mapper()
        m.feed(PAD, KEY, 304, 1, 10.0)
        self.assertEqual(m.tick(12.9), [])
        self.assertEqual(m.deadline(), 13.0)
        self.assertEqual(m.tick(13.0), ["ahold"])
        self.assertEqual(m.tick(14.0), [])
        self.assertEqual(m.feed(PAD, KEY, 304, 0, 15.0), [])
        self.assertIsNone(m.deadline())

    def test_keyboard_enter_with_repeat_gives_ahold(self):
        m = mapper()
        m.feed(KBD, KEY, 28, 1, 0.0)
        for t in (0.5, 0.55, 0.6, 1.0, 2.0):
            self.assertEqual(m.feed(KBD, KEY, 28, 2, t), [])   # repeats ignored
        self.assertEqual(m.tick(3.0), ["ahold"])
        self.assertEqual(m.feed(KBD, KEY, 28, 0, 3.1), [])

    def test_release_then_press_resets(self):
        m = mapper()
        m.feed(PAD, KEY, 304, 1, 0.0)
        self.assertEqual(m.feed(PAD, KEY, 304, 0, 2.0), ["a"])
        m.feed(PAD, KEY, 304, 1, 2.5)
        self.assertEqual(m.tick(4.0), [])            # 1.5 s since the second press
        self.assertEqual(m.tick(5.5), ["ahold"])

    def test_release_just_under_hold_is_a(self):
        m = mapper()
        m.feed(PAD, KEY, 304, 1, 0.0)
        self.assertEqual(m.feed(PAD, KEY, 304, 0, 2.99), ["a"])

    def test_late_release_without_tick_is_ahold(self):
        m = mapper()
        m.feed(PAD, KEY, 304, 1, 0.0)
        self.assertEqual(m.feed(PAD, KEY, 304, 0, 3.5), ["ahold"])
        self.assertEqual(m.feed(PAD, KEY, 304, 0, 3.6), [])

    def test_unplug_while_a_held_does_not_leave_a_stuck_hold(self):
        m = mapper()
        m.add_device(9, True)
        m.feed(PAD, KEY, 304, 1, 0.0)
        m.remove_device(PAD)
        self.assertEqual(m.tick(5.0), [])
        self.assertIsNone(m.deadline())
        m.feed(9, KEY, 304, 1, 6.0)
        self.assertEqual(m.feed(9, KEY, 304, 0, 6.1), ["a"])

    def test_unplug_while_direction_held_stops_repeating(self):
        m = mapper()
        m.feed(PAD, ri.EV_ABS, 17, 1, 0.0)
        m.remove_device(PAD)
        self.assertEqual(m.tick(10.0), [])
        self.assertIsNone(m.deadline())

    def test_other_buttons_and_keys(self):
        m = mapper()
        self.assertEqual(m.feed(PAD, KEY, 305, 1, 0), ["b"])
        self.assertEqual(m.feed(PAD, KEY, 305, 0, 0), [])
        self.assertEqual(m.feed(KBD, KEY, 1, 1, 0), ["b"])      # Esc
        self.assertEqual(m.feed(KBD, KEY, 14, 1, 0), ["b"])     # Backspace
        self.assertEqual(m.feed(PAD, KEY, 307, 1, 0), ["x"])
        self.assertEqual(m.feed(PAD, KEY, 308, 1, 0), ["y"])
        self.assertEqual(m.feed(KBD, KEY, 57, 1, 0), [])        # Space is an A key
        self.assertEqual(m.feed(KBD, KEY, 57, 0, 0.1), ["a"])

    def test_hat(self):
        m = mapper()
        self.assertEqual(m.feed(PAD, ABS, 17, -1, 0), ["up"])
        self.assertEqual(m.feed(PAD, ABS, 17, 0, 0.1), [])
        self.assertEqual(m.feed(PAD, ABS, 17, 1, 0.2), ["down"])
        self.assertEqual(m.feed(PAD, ABS, 16, -1, 0.3), ["left"])
        self.assertEqual(m.feed(PAD, ABS, 16, 1, 0.4), ["right"])

    def test_stick_is_edge_triggered_past_half_range(self):
        m = mapper()
        self.assertEqual(m.feed(PAD, ABS, 1, 10000, 0), [])      # under 50%
        self.assertEqual(m.feed(PAD, ABS, 1, 20000, 0.1), ["down"])
        self.assertEqual(m.feed(PAD, ABS, 1, 32767, 0.2), [])    # still the same edge
        self.assertEqual(m.feed(PAD, ABS, 1, 0, 0.3), [])
        self.assertEqual(m.feed(PAD, ABS, 0, -30000, 0.4), ["left"])
        self.assertEqual(m.feed(PAD, ABS, 0, 30000, 0.5), ["right"])

    def test_stick_range_from_device(self):
        m = ri.Mapper()
        m.add_device(PAD, True, {0: (0, 255)})                  # unsigned 8-bit stick, centre 127.5
        self.assertEqual(m.feed(PAD, ABS, 0, 128, 0), [])
        self.assertEqual(m.feed(PAD, ABS, 0, 250, 0.1), ["right"])
        self.assertEqual(m.feed(PAD, ABS, 0, 5, 0.2), ["left"])

    def test_imu_abs_is_ignored(self):
        m = mapper()
        for code in (0, 1, 16, 17):
            self.assertEqual(m.feed(IMU, ABS, code, 32767, 0), [])
        self.assertEqual(m.feed(IMU, ABS, 0, -32768, 0), [])

    def test_unknown_device_is_ignored(self):
        self.assertEqual(mapper().feed(99, KEY, 304, 1, 0), [])

    def test_keyboard_arrows(self):
        m = mapper()
        for code, name in ((103, "up"), (108, "down"), (105, "left"), (106, "right")):
            self.assertEqual(m.feed(KBD, KEY, code, 1, 0), [name])
            self.assertEqual(m.feed(KBD, KEY, code, 0, 0.1), [])

    def test_directional_autorepeat(self):
        m = mapper()
        self.assertEqual(m.feed(PAD, ABS, 17, 1, 0.0), ["down"])
        self.assertEqual(m.tick(0.39), [])
        self.assertEqual(m.tick(0.4), ["down"])
        self.assertEqual(m.tick(0.5), [])
        self.assertEqual(m.tick(0.55), ["down"])
        self.assertEqual(m.tick(0.71), ["down"])
        m.feed(PAD, ABS, 17, 0, 0.8)
        self.assertEqual(m.tick(2.0), [])
        self.assertIsNone(m.deadline())

    def test_keyboard_arrow_repeat_values_do_not_double_up(self):
        m = mapper()
        m.feed(KBD, KEY, 108, 1, 0.0)
        self.assertEqual(m.feed(KBD, KEY, 108, 2, 0.5), [])
        self.assertEqual(m.tick(0.5), ["down"])      # only our own timer repeats

    def test_deadline_is_earliest(self):
        m = mapper()
        m.feed(PAD, KEY, 304, 1, 0.0)
        m.feed(PAD, ABS, 17, 1, 1.0)
        self.assertEqual(m.deadline(), 1.4)


if __name__ == "__main__":
    unittest.main(verbosity=2)
