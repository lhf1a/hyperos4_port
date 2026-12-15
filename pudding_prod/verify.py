#!/usr/bin/env python3
"""Check the production power profile, optionally against a booted m2392."""
import argparse
import os
import re
import subprocess
from pathlib import Path
from xml.etree import ElementTree as ET


def check(test, message):
    if not test:
        raise SystemExit(message)


def verify_profile(live=None):
    root = ET.parse(Path(__file__).with_name("power_profile.xml"))
    for cluster, size in enumerate((16, 20, 21)):
        for kind in ("speeds", "power"):
            key = f"cpu.core_{kind}.cluster{cluster}"
            values = [int(e.text) for e in root.find(f"./array[@name='{key}']")]
            check(len(values) == size and values == sorted(set(values)), key)
            if live is not None:
                match = re.search(re.escape(key) + r"=\[([^]]+)\]", live)
                check(match and list(map(float, match[1].split(","))) == values, "Mismatch: " + key)
            print(f"{key}: {size} entries, last={values[-1]}")
    # EM ratios from this m2392, with the last four known points held out
    # one at a time in the original calibration. Not measured rail currents.
    for i, freq, anchor, prev_em, top_em in (
        (1, 2803200, 190, 673588, 726840),
        (2, 3187200, 274, 1483971, 1770483),
    ):
        speeds = root.find(f"./array[@name='cpu.core_speeds.cluster{i}']")
        power = root.find(f"./array[@name='cpu.core_power.cluster{i}']")
        check(int(speeds[-1].text) == freq and int(power[-2].text) == anchor, "Boost anchor changed")
        check(int(power[-1].text) == round(anchor * top_em / prev_em), "Boost estimate changed")


def check_device(serial):
    def read(*args):
        return subprocess.check_output(
            [os.environ.get("ADB", "adb"), "-s", serial, "shell", *args], text=True, timeout=30
        ).strip()

    for name, value in (
        ("ro.product.device", "meizu20Inf"),
        ("ro.boot.slot_suffix", "_a"),
        ("ro.mi.os.version.incremental", "OS4.0.8.0.XPCCNXM"),
        ("sys.boot_completed", "1"),
    ):
        check(read("getprop", name) == value, "Unexpected " + name)
    verify_profile(read("dumpsys", "batterystats", "--power-profile"))
    pins = read("ls", "-1", "/sys/fs/bpf/cputimeinstate").splitlines()
    for name in (
        "map_timeInState_uid_time_in_state_map",
        "map_timeInState_uid_concurrent_times_map",
        "prog_timeInState_tracepoint_sched_sched_switch",
        "prog_timeInState_tracepoint_power_cpu_frequency",
        "prog_timeInState_tracepoint_sched_sched_process_free",
    ):
        check(name in pins, "Missing " + name)
    print("CPU time-in-state pins present")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("-s", "--serial", help="Optional ADB serial; offline by default")
    options = parser.parse_args()
    if options.serial:
        check_device(options.serial)
    else:
        verify_profile()
