"""Generate Lab 3 read, booking, and booking-conflict traffic against the API."""

import argparse
from collections import Counter
from datetime import datetime, time as day_time, timedelta, timezone
from http.client import HTTPConnection, HTTPException, HTTPSConnection
import json
import math
import sys
import time
from urllib.parse import urlsplit
from uuid import uuid4


OPEN_HOUR = 8
CLOSE_HOUR = 22
SLOTS_PER_DAY = (CLOSE_HOUR - OPEN_HOUR) * 60
EXPECTED_STATUSES = {"read": 200, "create": 201, "conflict": 409}


def request(target, method, path, payload=None):
    connect = HTTPSConnection if target.scheme == "https" else HTTPConnection
    connection = connect(target.hostname, target.port, timeout=5)
    headers = {"Connection": "close"}
    body = None
    if payload is not None:
        headers["Content-Type"] = "application/json"
        body = json.dumps(payload).encode("utf-8")
    try:
        connection.request(method, path, body=body, headers=headers)
        response = connection.getresponse()
        return response.status, response.read()
    finally:
        connection.close()


def create_test_venue(target, run_id):
    status, body = request(target, "POST", "/api/venues", {
        "name": f"Lab3 load test {run_id}",
        "location": "Lab3 test",
        "capacity": 12,
        "openingTime": f"{OPEN_HOUR:02d}:00",
        "closingTime": f"{CLOSE_HOUR:02d}:00",
        "status": "OPEN",
    })
    if status != 201:
        raise ValueError(f"expected HTTP 201 when creating the test venue, got HTTP {status}")
    venue = json.loads(body)
    if not isinstance(venue, dict) or type(venue.get("id")) is not int or venue["id"] <= 0:
        raise ValueError("the new venue response has no valid id")
    return venue["id"]


def reservation(venue_id, first_day, slot, run_id):
    day_offset, minute_offset = divmod(slot, SLOTS_PER_DAY)
    reservation_day = first_day + timedelta(days=day_offset)
    start = datetime.combine(reservation_day, day_time(OPEN_HOUR)) + timedelta(minutes=minute_offset)
    end = start + timedelta(minutes=1)
    return {
        "venueId": venue_id,
        "organizer": "Lab3 load test",
        "reservationDate": reservation_day.isoformat(),
        "startTime": start.strftime("%H:%M"),
        "endTime": end.strftime("%H:%M"),
        "purpose": f"Lab3 load test {run_id}",
    }


def record_request(target, counts, operation, method, path, payload=None):
    try:
        status, _ = request(target, method, path, payload)
    except (OSError, HTTPException) as error:
        if not counts[operation]["transport_error"]:
            print(f"{operation}: {error}", file=sys.stderr)
        counts[operation]["transport_error"] += 1
        return None
    counts[operation][status] += 1
    return status


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--url", default="http://127.0.0.1:8080", help="API origin")
    parser.add_argument("--duration", type=int, default=240, help="load duration in seconds")
    parser.add_argument("--interval", type=float, default=0.25, help="minimum seconds between cycles")
    args = parser.parse_args()
    try:
        target = urlsplit(args.url)
        port = target.port
    except ValueError as error:
        parser.error(f"invalid --url: {error}")
    if (target.scheme not in {"http", "https"} or not target.hostname or port == 0
            or target.username is not None or target.path not in {"", "/"} or target.query or target.fragment):
        parser.error("--url must be an HTTP(S) origin, for example http://api:8080")
    if args.duration <= 0 or not math.isfinite(args.interval) or args.interval <= 0:
        parser.error("--duration and --interval must be positive")

    run_id = uuid4().hex[:12]
    try:
        venue_id = create_test_venue(target, run_id)
    except (OSError, HTTPException, ValueError) as error:
        print(f"could not prepare the test venue: {error}", file=sys.stderr)
        return 1

    started_at = datetime.now(timezone.utc)
    first_day = started_at.date() + timedelta(days=1)
    print(json.dumps({"event": "start", "runId": run_id, "venueId": venue_id,
                      "timeUtc": started_at.isoformat(timespec="seconds"),
                      "durationSeconds": args.duration, "cycleIntervalSeconds": args.interval}), flush=True)

    counts = {operation: Counter() for operation in EXPECTED_STATUSES}
    started = time.monotonic()
    deadline = started + args.duration
    slot = 0
    while (cycle_start := time.monotonic()) < deadline:
        record_request(target, counts, "read", "GET", "/api/venues?limit=20")
        payload = reservation(venue_id, first_day, slot, run_id)
        if record_request(target, counts, "create", "POST", "/api/reservations", payload) == 201:
            # The first write has committed. An immediate duplicate must hit the time conflict.
            record_request(target, counts, "conflict", "POST", "/api/reservations", payload)
        slot += 1
        remaining = min(deadline, cycle_start + args.interval) - time.monotonic()
        if remaining > 0:
            time.sleep(remaining)

    unexpected = sum(sum(counts[operation].values()) - counts[operation][status]
                     for operation, status in EXPECTED_STATUSES.items())
    print(json.dumps({"event": "finish", "runId": run_id, "venueId": venue_id,
                      "timeUtc": datetime.now(timezone.utc).isoformat(timespec="seconds"),
                      "elapsedSeconds": round(time.monotonic() - started, 2),
                      "statusCounts": counts, "unexpectedResponses": unexpected}), flush=True)
    return int(unexpected > 0 or any(counts[name][status] == 0 for name, status in EXPECTED_STATUSES.items()))


if __name__ == "__main__":
    sys.exit(main())
