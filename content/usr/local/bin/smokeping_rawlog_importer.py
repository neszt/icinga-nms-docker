#!/usr/bin/env python3

import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from smokeping_rawlog_exporter import RAWLOG_ROOT, parse_rawlog_line, target_name


PROMETHEUS_ROOT = Path(os.environ.get("PROMETHEUS_DATA_DIR", "/var/lib/prometheus"))
PROMTOOL = os.environ.get("PROMTOOL", "/usr/bin/promtool")
LEGACY_MARKER = PROMETHEUS_ROOT / ".smokeping-rawlog-backfill-complete"
MARKER = PROMETHEUS_ROOT / ".smokeping-rawlog-backfill-v2-complete"
BACKFILL_SAFETY_WINDOW_SECONDS = int(
    os.environ.get("SMOKEPING_RAWLOG_BACKFILL_SAFETY_WINDOW", "10800")
)

METRIC_HELP = {
    "smokeping_up": "Whether a valid rawlog sample is available.",
    "smokeping_rawlog_timestamp_seconds": "Timestamp of the rawlog sample.",
    "smokeping_pings_sent": "Number of pings represented by the rawlog sample.",
    "smokeping_loss_packets": "Number of lost pings in the rawlog sample.",
    "smokeping_rtt_seconds": "Sorted round-trip-time samples from the rawlog sample.",
    "smokeping_rtt_median_seconds": "Median round-trip time from the rawlog sample.",
    "smokeping_rtt_average_seconds": "Average round-trip time from the rawlog sample.",
    "smokeping_rtt_min_seconds": "Minimum round-trip time from the rawlog sample.",
    "smokeping_rtt_max_seconds": "Maximum round-trip time from the rawlog sample.",
    "smokeping_rtt_stddev_seconds": "Population standard deviation within the rawlog sample.",
}


def escape_label(value):
    return value.replace("\\", "\\\\").replace("\n", "\\n").replace('"', '\\"')


def add_sample(series, metric, labels, timestamp, value):
    key = (metric, tuple(sorted(labels.items())))
    series.setdefault(key, {})[timestamp] = value


def load_series():
    series = {}
    cutoff = int(time.time()) - BACKFILL_SAFETY_WINDOW_SECONDS
    if not RAWLOG_ROOT.is_dir():
        return series

    for directory, _, filenames in os.walk(RAWLOG_ROOT):
        for name in filenames:
            filename = Path(directory) / name
            target = target_name(filename)
            if target is None:
                continue
            try:
                with filename.open("r", encoding="utf-8", errors="replace") as rawlog:
                    for line in rawlog:
                        if not line.strip():
                            continue
                        sample = parse_rawlog_line(line)
                        if sample is None:
                            continue
                        if sample["timestamp"] >= cutoff:
                            continue
                        timestamp = int(round(sample["timestamp"] * 1000))
                        labels = {"target": target}
                        add_sample(series, "smokeping_up", labels, timestamp, 1)
                        add_sample(
                            series,
                            "smokeping_rawlog_timestamp_seconds",
                            labels,
                            timestamp,
                            sample["timestamp"],
                        )
                        add_sample(
                            series,
                            "smokeping_pings_sent",
                            labels,
                            timestamp,
                            len(sample["pings"]),
                        )
                        add_sample(
                            series,
                            "smokeping_loss_packets",
                            labels,
                            timestamp,
                            sample["loss"],
                        )
                        add_sample(
                            series,
                            "smokeping_rtt_median_seconds",
                            labels,
                            timestamp,
                            sample["median"],
                        )
                        add_sample(
                            series,
                            "smokeping_rtt_average_seconds",
                            labels,
                            timestamp,
                            sample["average"],
                        )
                        add_sample(
                            series,
                            "smokeping_rtt_min_seconds",
                            labels,
                            timestamp,
                            sample["minimum"],
                        )
                        add_sample(
                            series,
                            "smokeping_rtt_max_seconds",
                            labels,
                            timestamp,
                            sample["maximum"],
                        )
                        add_sample(
                            series,
                            "smokeping_rtt_stddev_seconds",
                            labels,
                            timestamp,
                            sample["stddev"],
                        )
                        for index, value in enumerate(sample["pings"], start=1):
                            add_sample(
                                series,
                                "smokeping_rtt_seconds",
                                {"target": target, "slot": str(index)},
                                timestamp,
                                "NaN" if value is None else value,
                            )
            except OSError as error:
                print("cannot read {}: {}".format(filename, error), file=sys.stderr)

    return series


def format_value(value):
    return "NaN" if value is None else str(value)


def write_openmetrics(filename, series):
    metric_names = sorted({key[0] for key in series})
    with filename.open("w", encoding="utf-8", newline="\n") as output:
        for metric in metric_names:
            output.write("# HELP {} {}\n".format(metric, METRIC_HELP[metric]))
            output.write("# TYPE {} gauge\n".format(metric))
            metric_series = sorted(key for key in series if key[0] == metric)
            for _, label_items in metric_series:
                label_text = ",".join(
                    '{}="{}"'.format(key, escape_label(value))
                    for key, value in label_items
                )
                for timestamp, value in sorted(series[(metric, label_items)].items()):
                    output.write(
                        "{}{{{}}} {} {:.3f}\n".format(
                            metric,
                            label_text,
                            format_value(value),
                            timestamp / 1000.0,
                        )
                    )
        output.write("# EOF\n")


def import_blocks(openmetrics, output_dir):
    subprocess.run(
        [
            PROMTOOL,
            "tsdb",
            "create-blocks-from",
            "openmetrics",
            str(openmetrics),
            str(output_dir),
        ],
        check=True,
    )
    PROMETHEUS_ROOT.mkdir(parents=True, exist_ok=True)
    for block in output_dir.iterdir():
        if not block.is_dir():
            continue
        destination = PROMETHEUS_ROOT / block.name
        if destination.exists():
            raise RuntimeError("Prometheus block already exists: {}".format(destination))
        shutil.move(str(block), str(destination))


def main():
    if MARKER.exists():
        return 0
    if LEGACY_MARKER.exists():
        raise RuntimeError(
            "legacy rawlog backfill marker found; remove or move the Prometheus "
            "data directory before retrying the corrected backfill"
        )

    series = load_series()
    if not series:
        MARKER.parent.mkdir(parents=True, exist_ok=True)
        MARKER.touch()
        return 0

    with tempfile.TemporaryDirectory(prefix="smokeping-rawlog-", dir="/tmp") as temporary:
        temporary_dir = Path(temporary)
        openmetrics = temporary_dir / "smokeping.rawlog.openmetrics"
        blocks = temporary_dir / "blocks"
        blocks.mkdir()
        write_openmetrics(openmetrics, series)
        import_blocks(openmetrics, blocks)

    MARKER.parent.mkdir(parents=True, exist_ok=True)
    MARKER.touch()
    print("SmokePing rawlog history imported into Prometheus", flush=True)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as error:
        print("SmokePing rawlog history import failed: {}".format(error), file=sys.stderr)
        raise
