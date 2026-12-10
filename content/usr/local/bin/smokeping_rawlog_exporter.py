#!/usr/bin/env python3

import os
import re
import sys
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path


RAWLOG_ROOT = Path(os.environ.get("SMOKEPING_RAWLOG_DIR", "/var/lib/smokeping"))
LISTEN_ADDRESS = os.environ.get("SMOKEPING_RAWLOG_LISTEN_ADDRESS", "127.0.0.1")
LISTEN_PORT = int(os.environ.get("SMOKEPING_RAWLOG_PORT", "9375"))
DATE_SUFFIX = re.compile(r"\.\d{4}-\d{2}-\d{2}\.csv$")


def metric_value(value):
    if value is None or value == "U":
        return None
    try:
        return float(value)
    except ValueError:
        return None


def escape_label(value):
    return value.replace("\\", "\\\\").replace("\n", "\\n").replace('"', '\\"')


def read_last_line(filename):
    with filename.open("rb") as handle:
        handle.seek(0, os.SEEK_END)
        position = handle.tell()
        data = b""

        while position > 0:
            size = min(8192, position)
            position -= size
            handle.seek(position)
            data = handle.read(size) + data
            lines = data.splitlines()
            if len(lines) > 1:
                for line in reversed(lines):
                    if line.strip():
                        return line.decode("utf-8", errors="replace")

        for line in reversed(data.splitlines()):
            if line.strip():
                return line.decode("utf-8", errors="replace")

    return None


def parse_rawlog_line(line):
    fields = line.rstrip("\r\n").split("\t")
    if len(fields) < 5:
        fields = line.split()
    if len(fields) < 5:
        return None

    timestamp = metric_value(fields[0])
    loss = metric_value(fields[2])
    median = metric_value(fields[3])
    if timestamp is None:
        return None

    pings = [metric_value(value) for value in fields[4:]]
    valid_pings = [value for value in pings if value is not None]
    if median is None and valid_pings:
        median = valid_pings[len(valid_pings) // 2]
    if loss is None:
        loss = float(len(pings) - len(valid_pings))

    average = None
    minimum = None
    maximum = None
    stddev = None
    if valid_pings:
        average = sum(valid_pings) / len(valid_pings)
        minimum = min(valid_pings)
        maximum = max(valid_pings)
        variance = sum((value - average) ** 2 for value in valid_pings) / len(valid_pings)
        stddev = variance ** 0.5

    return {
        "timestamp": timestamp,
        "loss": loss,
        "median": median,
        "pings": pings,
        "average": average,
        "minimum": minimum,
        "maximum": maximum,
        "stddev": stddev,
    }


def target_name(filename):
    relative = filename.relative_to(RAWLOG_ROOT).as_posix()
    if not DATE_SUFFIX.search(relative):
        return None
    return DATE_SUFFIX.sub("", relative)


def load_latest_samples():
    files_by_target = {}
    if not RAWLOG_ROOT.is_dir():
        return {}

    for directory, _, filenames in os.walk(RAWLOG_ROOT):
        for name in filenames:
            filename = Path(directory) / name
            target = target_name(filename)
            if target is None:
                continue
            files_by_target.setdefault(target, []).append(filename)

    latest = {}
    for target, filenames in files_by_target.items():
        for filename in sorted(filenames, reverse=True):
            try:
                line = read_last_line(filename)
                sample = parse_rawlog_line(line) if line else None
            except OSError as error:
                print("cannot read {}: {}".format(filename, error), file=sys.stderr)
                continue
            if sample is None:
                continue
            latest[target] = sample
            break

    return latest


def format_metric(name, value, labels):
    if value is None:
        return ""
    label_text = ",".join(
        '{}="{}"'.format(key, escape_label(str(item)))
        for key, item in labels.items()
    )
    return "{}{{{}}} {}\n".format(name, label_text, value)


def render_metrics():
    samples = load_latest_samples()
    output = [
        "# HELP smokeping_up Whether a valid rawlog sample is available.\n",
        "# TYPE smokeping_up gauge\n",
        "# HELP smokeping_rawlog_timestamp_seconds Timestamp of the latest rawlog sample.\n",
        "# TYPE smokeping_rawlog_timestamp_seconds gauge\n",
        "# HELP smokeping_pings_sent Number of pings represented by the latest rawlog sample.\n",
        "# TYPE smokeping_pings_sent gauge\n",
        "# HELP smokeping_loss_packets Number of lost pings in the latest rawlog sample.\n",
        "# TYPE smokeping_loss_packets gauge\n",
        "# HELP smokeping_rtt_seconds Sorted round-trip-time samples from the latest rawlog sample.\n",
        "# TYPE smokeping_rtt_seconds gauge\n",
        "# HELP smokeping_rtt_median_seconds Median round-trip time from the latest rawlog sample.\n",
        "# TYPE smokeping_rtt_median_seconds gauge\n",
        "# HELP smokeping_rtt_average_seconds Average round-trip time from the latest rawlog sample.\n",
        "# TYPE smokeping_rtt_average_seconds gauge\n",
        "# HELP smokeping_rtt_min_seconds Minimum round-trip time from the latest rawlog sample.\n",
        "# TYPE smokeping_rtt_min_seconds gauge\n",
        "# HELP smokeping_rtt_max_seconds Maximum round-trip time from the latest rawlog sample.\n",
        "# TYPE smokeping_rtt_max_seconds gauge\n",
        "# HELP smokeping_rtt_stddev_seconds Population standard deviation within the latest rawlog sample.\n",
        "# TYPE smokeping_rtt_stddev_seconds gauge\n",
    ]

    for target in sorted(samples):
        sample = samples[target]
        labels = {"target": target}
        output.append(format_metric("smokeping_up", 1, labels))
        output.append(format_metric("smokeping_rawlog_timestamp_seconds", sample["timestamp"], labels))
        output.append(format_metric("smokeping_pings_sent", len(sample["pings"]), labels))
        output.append(format_metric("smokeping_loss_packets", sample["loss"], labels))
        output.append(format_metric("smokeping_rtt_median_seconds", sample["median"], labels))
        output.append(format_metric("smokeping_rtt_average_seconds", sample["average"], labels))
        output.append(format_metric("smokeping_rtt_min_seconds", sample["minimum"], labels))
        output.append(format_metric("smokeping_rtt_max_seconds", sample["maximum"], labels))
        output.append(format_metric("smokeping_rtt_stddev_seconds", sample["stddev"], labels))
        for index, value in enumerate(sample["pings"], start=1):
            output.append(format_metric(
                "smokeping_rtt_seconds",
                "NaN" if value is None else value,
                {"target": target, "slot": index},
            ))

    body = "".join(output)
    sample_count = sum(
        1 for line in output if line and not line.startswith("#")
    )
    return body, len(samples), sample_count


class MetricsHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/-/healthy":
            body = b"healthy\n"
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
        elif self.path == "/metrics":
            started = time.monotonic()
            metrics, target_count, sample_count = render_metrics()
            body = metrics.encode("utf-8")
            duration_ms = (time.monotonic() - started) * 1000
            print(
                "SmokePing rawlog scrape: targets={} samples={} bytes={} duration_ms={:.1f}".format(
                    target_count,
                    sample_count,
                    len(body),
                    duration_ms,
                ),
                flush=True,
            )
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
        else:
            body = b"not found\n"
            self.send_response(404)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        return


class ReusableHTTPServer(HTTPServer):
    allow_reuse_address = True


def main():
    server = ReusableHTTPServer((LISTEN_ADDRESS, LISTEN_PORT), MetricsHandler)
    print(
        "SmokePing rawlog exporter listening on {}:{}; reading {}".format(
            LISTEN_ADDRESS, LISTEN_PORT, RAWLOG_ROOT
        ),
        flush=True,
    )
    server.serve_forever()


if __name__ == "__main__":
    main()
