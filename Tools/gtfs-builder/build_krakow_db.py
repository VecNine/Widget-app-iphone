#!/usr/bin/env python3
"""
Builds a compact, indexed SQLite database (`krakow_transit.sqlite`) from official
ZTP Krakow GTFS static archives:
  - GTFS_KRK_A.zip (MPK buses)
  - GTFS_KRK_M.zip (Mobilis buses)
  - GTFS_KRK_T.zip (MPK trams)

Real ZTP Krakow GTFS specifics verified against live feeds:
- `stops.txt` keeps the base stop name in `stop_name` (e.g. "Bieżanowska"),
  the 2-digit physical pole number in `stop_desc` (e.g. "05"), and the
  municipal stop-pole key in `stop_code` (e.g. "646-05") consistently across
  A, M, and T feeds.
- Bus poles (`A` + `M`) with the same `stop_code` are merged into one bus stop
  so MPK and Mobilis lines departing from the same physical pole appear together,
  while tram platforms (`T`) remain strictly separate stops (`transport_mode = 'tram'`).
- `stop_times` stores only 4 compact integers (`stop_pk`, `trip_pk`, `stop_sequence`,
  `departure_sec`) to keep the SQLite file small and widget RAM usage < 2 MB.
- `stop_feed_refs` maps `(stop_pk, feed)` -> `raw_stop_id` for exact GTFS-RT matching.
"""

from __future__ import annotations

import argparse
import csv
import datetime
import io
import json
import re
import sqlite3
import sys
import unicodedata
import urllib.error
import urllib.request
import zipfile
from collections import Counter, defaultdict
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Sequence, Set, Tuple

DEFAULT_BASE_URL = "https://gtfs.ztp.krakow.pl"

FEED_SPECS: Tuple[Tuple[str, str, str], ...] = (
    ("A", "GTFS_KRK_A.zip", "bus"),
    ("M", "GTFS_KRK_M.zip", "bus"),
    ("T", "GTFS_KRK_T.zip", "tram"),
)

PLATFORM_SUFFIX_RE = re.compile(r"\s+(\d{2,3}[A-Za-z]?)$")
STOP_CODE_POLE_RE = re.compile(r"-(\d{2,3}[A-Za-z]?)$")


@dataclass(frozen=True)
class RawStop:
    feed: str
    stop_id: str
    stop_code: str
    name: str
    stop_desc: str
    platform_col: str
    lat: Optional[float]
    lon: Optional[float]
    transport_mode: str


def normalize_polish(text: str) -> str:
    """Lowercase, ASCII-folded text for forgiving stop search (e.g. 'biezanowska')."""
    text = text.replace("ł", "l").replace("Ł", "L")
    decomposed = unicodedata.normalize("NFKD", text)
    stripped = "".join(ch for ch in decomposed if not unicodedata.combining(ch))
    return re.sub(r"\s+", " ", stripped).strip().lower()


def extract_platform_code(name: str, stop_code: str, stop_desc: str = "", platform_col: str = "") -> str:
    """Extracts short pole/platform number such as '01' or '05'."""
    for candidate in (platform_col.strip(), stop_desc.strip()):
        if candidate and len(candidate) <= 5 and re.match(r"^[0-9A-Za-z]+$", candidate):
            return candidate
    code_match = STOP_CODE_POLE_RE.search(stop_code.strip())
    if code_match:
        return code_match.group(1)
    name_match = PLATFORM_SUFFIX_RE.search(name.strip())
    if name_match:
        return name_match.group(1)
    cleaned_code = stop_code.strip()
    if cleaned_code and len(cleaned_code) <= 4:
        return cleaned_code
    return ""


def build_display_name(base_name: str, platform_code: str) -> str:
    """Formats 'Bieżanowska' + '05' -> 'Bieżanowska 05' without duplicating suffix."""
    cleaned_name = base_name.strip()
    if not platform_code:
        return cleaned_name
    if cleaned_name.lower().endswith(f" {platform_code.lower()}"):
        return cleaned_name
    return f"{cleaned_name} {platform_code}"


def parse_gtfs_time_seconds(raw: str) -> Optional[int]:
    """Parses 'HH:MM:SS' (including >= 24:00:00 for night runs) to seconds since midnight."""
    raw = raw.strip()
    if not raw:
        return None
    parts = raw.split(":")
    if len(parts) != 3:
        return None
    try:
        hours = int(parts[0])
        minutes = int(parts[1])
        seconds = int(parts[2])
    except ValueError:
        return None
    if hours < 0 or minutes < 0 or minutes >= 60 or seconds < 0 or seconds >= 60:
        return None
    return hours * 3600 + minutes * 60 + seconds


def parse_optional_float(raw: str) -> Optional[float]:
    raw = raw.strip()
    if not raw:
        return None
    try:
        return float(raw)
    except ValueError:
        return None


def line_sort_key(line_code: str) -> Tuple[int, int, str]:
    """Natural transit line ordering: 1, 4, 52, 144, 173, 179, 601, 904, LR0."""
    match = re.match(r"^(\d+)(.*)$", line_code.strip())
    if match:
        return (0, int(match.group(1)), match.group(2))
    return (1, 0, line_code.strip())


def canonical_stop_uid(stop: RawStop, platform_code: str) -> str:
    """
    Computes a stable canonical stop UID.
    - Strictly separates bus vs tram stops (`bus:` vs `tram:`).
    - Prefers municipal `stop_code` (e.g. '646-05'), which identifies the exact physical
      pole identically across Krakow A, M, and T feeds.
    - Falls back to normalized name + platform code if `stop_code` is missing.
    """
    cleaned_code = stop.stop_code.strip()
    if cleaned_code:
        return f"{stop.transport_mode}:{cleaned_code}"
    norm_name = normalize_polish(stop.name)
    if norm_name:
        if platform_code and not norm_name.endswith(platform_code.lower()):
            return f"{stop.transport_mode}:{norm_name}|{platform_code.lower()}"
        return f"{stop.transport_mode}:{norm_name}"
    return f"{stop.transport_mode}:{stop.feed}:{stop.stop_id}"


def download_feed_zip(
    base_url: str,
    filename: str,
    cache_dir: Path,
    timeout: int = 45,
) -> Path:
    """Downloads a GTFS zip archive using ETag/Last-Modified conditional requests."""
    cache_dir.mkdir(parents=True, exist_ok=True)
    target_path = cache_dir / filename
    meta_path = cache_dir / f"{filename}.meta.json"

    headers = {"User-Agent": "WidgetNineHub-GTFSBuilder/1.0"}
    if meta_path.exists() and target_path.exists():
        try:
            meta = json.loads(meta_path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            meta = {}
        if etag := meta.get("etag"):
            headers["If-None-Match"] = etag
        if last_mod := meta.get("last_modified"):
            headers["If-Modified-Since"] = last_mod

    url = f"{base_url.rstrip('/')}/{filename}"
    req = urllib.request.Request(url, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            data = resp.read()
            tmp_path = target_path.with_suffix(".zip.tmp")
            tmp_path.write_bytes(data)
            tmp_path.replace(target_path)
            new_meta = {
                "etag": resp.headers.get("ETag", ""),
                "last_modified": resp.headers.get("Last-Modified", ""),
                "downloaded_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
            }
            meta_path.write_text(json.dumps(new_meta, indent=2), encoding="utf-8")
            print(f"[download] {filename}: {len(data) / 1024:.1f} KB")
    except urllib.error.HTTPError as err:
        if err.code == 304 and target_path.exists():
            print(f"[cache hit] {filename}: not modified (304)")
        else:
            raise RuntimeError(f"Failed downloading {url}: HTTP {err.code}") from err

    return target_path


def iter_csv_from_zip(zf: zipfile.ZipFile, member_name: str) -> Iterable[Dict[str, str]]:
    """Streams rows from a CSV file inside a GTFS zip archive (UTF-8 with optional BOM)."""
    if member_name not in zf.namelist():
        return
    with zf.open(member_name, "r") as raw_file:
        text_stream = io.TextIOWrapper(raw_file, encoding="utf-8-sig", newline="")
        reader = csv.DictReader(text_stream)
        if reader.fieldnames:
            reader.fieldnames = [name.strip() for name in reader.fieldnames]
        for row in reader:
            yield row


def create_schema(conn: sqlite3.Connection) -> None:
    conn.executescript(
        """
        PRAGMA journal_mode = OFF;
        PRAGMA synchronous = OFF;
        PRAGMA temp_store = MEMORY;
        PRAGMA page_size = 4096;

        CREATE TABLE metadata (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );

        CREATE TABLE stops (
            stop_pk INTEGER PRIMARY KEY,
            stop_uid TEXT NOT NULL UNIQUE,
            name TEXT NOT NULL,
            normalized_name TEXT NOT NULL,
            platform_code TEXT NOT NULL,
            transport_mode TEXT NOT NULL,
            direction_hint TEXT NOT NULL,
            line_summary TEXT NOT NULL,
            source_feeds TEXT NOT NULL,
            lat REAL,
            lon REAL
        );

        CREATE TABLE stop_feed_refs (
            stop_pk INTEGER NOT NULL,
            feed TEXT NOT NULL,
            raw_stop_id TEXT NOT NULL,
            PRIMARY KEY (stop_pk, feed, raw_stop_id)
        );

        CREATE TABLE stop_lines (
            stop_pk INTEGER NOT NULL,
            line_code TEXT NOT NULL,
            feed TEXT NOT NULL,
            transport_mode TEXT NOT NULL,
            headsigns TEXT NOT NULL,
            PRIMARY KEY (stop_pk, line_code, feed)
        );

        CREATE TABLE services (
            service_pk INTEGER PRIMARY KEY,
            feed TEXT NOT NULL,
            service_id TEXT NOT NULL,
            weekday_mask INTEGER NOT NULL,
            start_date INTEGER NOT NULL,
            end_date INTEGER NOT NULL,
            UNIQUE (feed, service_id)
        );

        CREATE TABLE service_exceptions (
            service_pk INTEGER NOT NULL,
            date INTEGER NOT NULL,
            exception_type INTEGER NOT NULL,
            PRIMARY KEY (service_pk, date)
        );

        CREATE TABLE trips (
            trip_pk INTEGER PRIMARY KEY,
            feed TEXT NOT NULL,
            trip_id TEXT NOT NULL,
            service_pk INTEGER NOT NULL,
            line_code TEXT NOT NULL,
            transport_mode TEXT NOT NULL,
            headsign TEXT NOT NULL
        );

        -- Compact integer-only table for minimal storage & ultra-fast B-tree index seeks.
        CREATE TABLE stop_times (
            stop_pk INTEGER NOT NULL,
            departure_sec INTEGER NOT NULL,
            trip_pk INTEGER NOT NULL,
            stop_sequence INTEGER NOT NULL,
            PRIMARY KEY (stop_pk, departure_sec, trip_pk, stop_sequence)
        ) WITHOUT ROWID;
        """
    )


def create_indexes(conn: sqlite3.Connection) -> None:
    conn.executescript(
        """
        CREATE INDEX idx_stops_search ON stops(transport_mode, normalized_name);
        CREATE INDEX idx_stop_lines_stop ON stop_lines(stop_pk);
        CREATE INDEX idx_service_exceptions_date ON service_exceptions(date);
        ANALYZE;
        VACUUM;
        """
    )


def compute_active_services_in_window(
    services: Dict[str, Tuple[int, int, int]],
    exceptions: Dict[str, List[Tuple[int, int]]],
    window_start: Optional[datetime.date],
    window_end: Optional[datetime.date],
) -> Optional[Set[str]]:
    """
    Returns the subset of service_ids active at least once in [window_start, window_end].
    If window_start is None, returns None (meaning keep all services).
    """
    if window_start is None or window_end is None:
        return None

    active: Set[str] = set()
    start_int = int(window_start.strftime("%Y%m%d"))
    end_int = int(window_end.strftime("%Y%m%d"))

    # Any service explicitly added within the window via calendar_dates
    for service_id, exc_list in exceptions.items():
        for date_int, exc_type in exc_list:
            if exc_type == 1 and start_int <= date_int <= end_int:
                active.add(service_id)
                break

    # Any service active via weekday_mask in calendar.txt within the window
    cur = window_start
    while cur <= window_end:
        d_int = int(cur.strftime("%Y%m%d"))
        weekday_bit = 1 << cur.weekday()
        for service_id, (mask, s_start, s_end) in services.items():
            if service_id in active:
                continue
            if mask & weekday_bit and s_start <= d_int <= s_end:
                removed = any(dt == d_int and et == 2 for dt, et in exceptions.get(service_id, []))
                if not removed:
                    active.add(service_id)
        cur += datetime.timedelta(days=1)

    return active


def build_database(
    feed_archives: Sequence[Tuple[str, Path, str]],
    output_path: Path,
    window_days: Optional[int] = 35,
    reference_date: Optional[datetime.date] = None,
) -> Dict[str, int]:
    """
    Parses provided GTFS archives and writes a compact indexed SQLite database.

    When `window_days` is set (default 35 days: yesterday .. today+34), only services
    active in that rolling window are kept, keeping the SQLite file compact for iOS bundles.
    Pass `window_days=None` to include every service present in the feed.
    """
    output_path.parent.mkdir(parents=True, exist_ok=True)
    tmp_output = output_path.with_suffix(".sqlite.tmp")
    if tmp_output.exists():
        tmp_output.unlink()

    window_start: Optional[datetime.date] = None
    window_end: Optional[datetime.date] = None
    if window_days is not None:
        ref = reference_date or datetime.date.today()
        window_start = ref - datetime.timedelta(days=1)
        window_end = ref + datetime.timedelta(days=window_days)

    conn = sqlite3.connect(str(tmp_output))
    try:
        create_schema(conn)

        canonical_stops: Dict[str, Dict[str, object]] = {}
        stop_uid_to_pk: Dict[str, int] = {}
        stop_feeds_map: Dict[int, Set[str]] = defaultdict(set)
        stop_feed_refs: Set[Tuple[int, str, str]] = set()
        stop_headsign_counts: Dict[int, Counter[str]] = defaultdict(Counter)
        stop_line_headsigns: Dict[Tuple[int, str, str, str], Counter[str]] = defaultdict(Counter)
        stops_with_departures: Set[int] = set()

        next_stop_pk = 1
        next_service_pk = 1
        next_trip_pk = 1
        min_valid_date: Optional[int] = None
        max_valid_date: Optional[int] = None
        total_trips = 0
        total_stop_times = 0
        feeds_used: List[str] = []

        for feed_code, zip_path, transport_mode in feed_archives:
            feeds_used.append(feed_code)
            with zipfile.ZipFile(zip_path, "r") as zf:
                # 1. Load stops for this feed -> map raw stop_id to canonical stop_pk
                feed_stop_pk_map: Dict[str, int] = {}
                for row in iter_csv_from_zip(zf, "stops.txt"):
                    location_type = (row.get("location_type") or "0").strip()
                    if location_type not in ("", "0"):
                        continue
                    stop_id = (row.get("stop_id") or "").strip()
                    stop_name = (row.get("stop_name") or "").strip()
                    stop_code = (row.get("stop_code") or "").strip()
                    stop_desc = (row.get("stop_desc") or "").strip()
                    platform_col = (row.get("platform_code") or "").strip()
                    if not stop_id or not stop_name:
                        continue

                    raw_stop = RawStop(
                        feed=feed_code,
                        stop_id=stop_id,
                        stop_code=stop_code,
                        name=stop_name,
                        stop_desc=stop_desc,
                        platform_col=platform_col,
                        lat=parse_optional_float(row.get("stop_lat") or ""),
                        lon=parse_optional_float(row.get("stop_lon") or ""),
                        transport_mode=transport_mode,
                    )
                    platform_code = extract_platform_code(stop_name, stop_code, stop_desc, platform_col)
                    uid = canonical_stop_uid(raw_stop, platform_code)
                    display_name = build_display_name(stop_name, platform_code)

                    if uid not in stop_uid_to_pk:
                        stop_pk = next_stop_pk
                        next_stop_pk += 1
                        stop_uid_to_pk[uid] = stop_pk
                        canonical_stops[uid] = {
                            "stop_pk": stop_pk,
                            "stop_uid": uid,
                            "name": display_name,
                            "normalized_name": normalize_polish(display_name),
                            "platform_code": platform_code,
                            "transport_mode": transport_mode,
                            "lat": raw_stop.lat,
                            "lon": raw_stop.lon,
                        }
                    else:
                        stop_pk = stop_uid_to_pk[uid]

                    feed_stop_pk_map[stop_id] = stop_pk
                    stop_feeds_map[stop_pk].add(feed_code)
                    stop_feed_refs.add((stop_pk, feed_code, stop_id))

                # 2. Load routes -> route_id -> line_code
                routes_map: Dict[str, str] = {}
                for row in iter_csv_from_zip(zf, "routes.txt"):
                    route_id = (row.get("route_id") or "").strip()
                    short_name = (row.get("route_short_name") or "").strip()
                    long_name = (row.get("route_long_name") or "").strip()
                    line_code = short_name or long_name or route_id
                    if route_id:
                        routes_map[route_id] = line_code

                # 3. Load calendar.txt & calendar_dates.txt in memory first to allow window pruning
                raw_services: Dict[str, Tuple[int, int, int]] = {}
                for row in iter_csv_from_zip(zf, "calendar.txt"):
                    service_id = (row.get("service_id") or "").strip()
                    if not service_id:
                        continue
                    days = (
                        "monday",
                        "tuesday",
                        "wednesday",
                        "thursday",
                        "friday",
                        "saturday",
                        "sunday",
                    )
                    mask = 0
                    for idx, day_col in enumerate(days):
                        if (row.get(day_col) or "0").strip() == "1":
                            mask |= 1 << idx
                    try:
                        start_date = int((row.get("start_date") or "0").strip())
                        end_date = int((row.get("end_date") or "0").strip())
                    except ValueError:
                        continue
                    raw_services[service_id] = (mask, start_date, end_date)

                raw_exceptions: Dict[str, List[Tuple[int, int]]] = defaultdict(list)
                for row in iter_csv_from_zip(zf, "calendar_dates.txt"):
                    service_id = (row.get("service_id") or "").strip()
                    if not service_id:
                        continue
                    try:
                        date_int = int((row.get("date") or "0").strip())
                        exc_type = int((row.get("exception_type") or "0").strip())
                    except ValueError:
                        continue
                    if date_int > 0 and exc_type in (1, 2):
                        raw_exceptions[service_id].append((date_int, exc_type))
                        if service_id not in raw_services:
                            raw_services[service_id] = (0, date_int, date_int)

                allowed_services = compute_active_services_in_window(
                    raw_services, raw_exceptions, window_start, window_end
                )
                # Fallback if feed dates don't overlap reference window (e.g. archived test feed)
                if allowed_services is not None and not allowed_services:
                    allowed_services = None

                service_id_to_pk: Dict[str, int] = {}
                service_rows: List[Tuple[int, str, str, int, int, int]] = []
                exception_rows: List[Tuple[int, int, int]] = []
                for service_id, (mask, s_start, s_end) in raw_services.items():
                    if allowed_services is not None and service_id not in allowed_services:
                        continue
                    service_pk = next_service_pk
                    next_service_pk += 1
                    service_id_to_pk[service_id] = service_pk
                    if s_start > 0:
                        min_valid_date = s_start if min_valid_date is None else min(min_valid_date, s_start)
                    if s_end > 0:
                        max_valid_date = s_end if max_valid_date is None else max(max_valid_date, s_end)
                    service_rows.append((service_pk, feed_code, service_id, mask, s_start, s_end))
                    for date_int, exc_type in raw_exceptions.get(service_id, []):
                        min_valid_date = date_int if min_valid_date is None else min(min_valid_date, date_int)
                        max_valid_date = date_int if max_valid_date is None else max(max_valid_date, date_int)
                        exception_rows.append((service_pk, date_int, exc_type))

                conn.executemany(
                    "INSERT INTO services (service_pk, feed, service_id, weekday_mask, start_date, end_date) VALUES (?, ?, ?, ?, ?, ?)",
                    service_rows,
                )
                conn.executemany(
                    "INSERT OR REPLACE INTO service_exceptions (service_pk, date, exception_type) VALUES (?, ?, ?)",
                    exception_rows,
                )

                # 4. Load trips.txt (only kept services)
                trip_id_to_meta: Dict[str, Tuple[int, str, str]] = {}
                trip_rows: List[Tuple[int, str, str, int, str, str, str]] = []
                for row in iter_csv_from_zip(zf, "trips.txt"):
                    trip_id = (row.get("trip_id") or "").strip()
                    route_id = (row.get("route_id") or "").strip()
                    service_id = (row.get("service_id") or "").strip()
                    headsign = (row.get("trip_headsign") or "").strip()
                    service_pk = service_id_to_pk.get(service_id)
                    if not trip_id or service_pk is None:
                        continue
                    line_code = routes_map.get(route_id, route_id)
                    trip_pk = next_trip_pk
                    next_trip_pk += 1
                    trip_id_to_meta[trip_id] = (trip_pk, line_code, headsign)
                    trip_rows.append(
                        (trip_pk, feed_code, trip_id, service_pk, line_code, transport_mode, headsign)
                    )

                conn.executemany(
                    "INSERT INTO trips (trip_pk, feed, trip_id, service_pk, line_code, transport_mode, headsign) VALUES (?, ?, ?, ?, ?, ?, ?)",
                    trip_rows,
                )
                total_trips += len(trip_rows)

                # 5. Stream stop_times.txt in batches (integers only!)
                stop_time_batch: List[Tuple[int, int, int, int]] = []
                BATCH_SIZE = 50_000
                for row in iter_csv_from_zip(zf, "stop_times.txt"):
                    trip_id = (row.get("trip_id") or "").strip()
                    raw_stop_id = (row.get("stop_id") or "").strip()
                    trip_meta = trip_id_to_meta.get(trip_id)
                    stop_pk = feed_stop_pk_map.get(raw_stop_id)
                    if trip_meta is None or stop_pk is None:
                        continue

                    dep_str = (row.get("departure_time") or row.get("arrival_time") or "").strip()
                    dep_sec = parse_gtfs_time_seconds(dep_str)
                    if dep_sec is None:
                        continue

                    try:
                        stop_seq = int((row.get("stop_sequence") or "0").strip())
                    except ValueError:
                        continue

                    trip_pk, line_code, headsign = trip_meta
                    stop_time_batch.append((stop_pk, dep_sec, trip_pk, stop_seq))
                    stops_with_departures.add(stop_pk)
                    if headsign:
                        stop_headsign_counts[stop_pk][headsign] += 1
                    stop_line_headsigns[(stop_pk, line_code, feed_code, transport_mode)][headsign] += 1

                    if len(stop_time_batch) >= BATCH_SIZE:
                        conn.executemany(
                            "INSERT OR IGNORE INTO stop_times (stop_pk, departure_sec, trip_pk, stop_sequence) VALUES (?, ?, ?, ?)",
                            stop_time_batch,
                        )
                        total_stop_times += len(stop_time_batch)
                        stop_time_batch.clear()

                if stop_time_batch:
                    conn.executemany(
                        "INSERT OR IGNORE INTO stop_times (stop_pk, departure_sec, trip_pk, stop_sequence) VALUES (?, ?, ?, ?)",
                        stop_time_batch,
                    )
                    total_stop_times += len(stop_time_batch)
                    stop_time_batch.clear()

        # 6. Populate stop_lines, stop_feed_refs, and stops (only stops with departures)
        lines_by_stop: Dict[int, Set[str]] = defaultdict(set)
        stop_line_rows: List[Tuple[int, str, str, str, str]] = []
        for (stop_pk, line_code, feed_code, transport_mode), headsign_counter in stop_line_headsigns.items():
            lines_by_stop[stop_pk].add(line_code)
            top_headsigns = [hs for hs, _ in headsign_counter.most_common(3) if hs]
            stop_line_rows.append(
                (stop_pk, line_code, feed_code, transport_mode, " / ".join(top_headsigns))
            )

        conn.executemany(
            "INSERT INTO stop_lines (stop_pk, line_code, feed, transport_mode, headsigns) VALUES (?, ?, ?, ?, ?)",
            stop_line_rows,
        )

        active_feed_refs = [ref for ref in stop_feed_refs if ref[0] in stops_with_departures]
        conn.executemany(
            "INSERT INTO stop_feed_refs (stop_pk, feed, raw_stop_id) VALUES (?, ?, ?)",
            active_feed_refs,
        )

        stop_rows: List[Tuple[int, str, str, str, str, str, str, str, str, Optional[float], Optional[float]]] = []
        for info in canonical_stops.values():
            stop_pk = int(info["stop_pk"])  # type: ignore[arg-type]
            if stop_pk not in stops_with_departures:
                continue
            top_dirs = [hs for hs, _ in stop_headsign_counts[stop_pk].most_common(2) if hs]
            sorted_lines = sorted(lines_by_stop[stop_pk], key=line_sort_key)
            feeds_csv = ",".join(sorted(stop_feeds_map[stop_pk]))
            stop_rows.append(
                (
                    stop_pk,
                    str(info["stop_uid"]),
                    str(info["name"]),
                    str(info["normalized_name"]),
                    str(info["platform_code"]),
                    str(info["transport_mode"]),
                    ", ".join(top_dirs),
                    ", ".join(sorted_lines),
                    feeds_csv,
                    info["lat"],  # type: ignore[arg-type]
                    info["lon"],  # type: ignore[arg-type]
                )
            )

        conn.executemany(
            """
            INSERT INTO stops (
                stop_pk, stop_uid, name, normalized_name, platform_code, transport_mode,
                direction_hint, line_summary, source_feeds, lat, lon
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            stop_rows,
        )

        # 7. Write metadata
        generated_at = datetime.datetime.now(datetime.timezone.utc).isoformat()
        metadata_rows = [
            ("schema_version", "2"),
            ("city_id", "krakow"),
            ("city_name", "Kraków"),
            ("generated_at_iso", generated_at),
            ("feeds_included", ",".join(feeds_used)),
            ("valid_from_yyyymmdd", str(min_valid_date or 0)),
            ("valid_until_yyyymmdd", str(max_valid_date or 0)),
        ]
        conn.executemany("INSERT INTO metadata (key, value) VALUES (?, ?)", metadata_rows)

        conn.commit()
        create_indexes(conn)
        conn.commit()
    finally:
        conn.close()

    tmp_output.replace(output_path)
    return {
        "stops": len(stop_rows),
        "stop_lines": len(stop_line_rows),
        "trips": total_trips,
        "stop_times": total_stop_times,
        "size_bytes": output_path.stat().st_size,
    }


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Build compact Krakow GTFS SQLite DB for WidgetNineHub.")
    parser.add_argument(
        "--output",
        type=Path,
        default=Path("WidgetNineHub/SharedResources/krakow_transit.sqlite"),
        help="Destination SQLite file path.",
    )
    parser.add_argument(
        "--base-url",
        default=DEFAULT_BASE_URL,
        help="ZTP GTFS base URL (default: https://gtfs.ztp.krakow.pl).",
    )
    parser.add_argument(
        "--cache-dir",
        type=Path,
        default=Path("Tools/gtfs-builder/.cache"),
        help="Cache directory for downloaded GTFS zip archives.",
    )
    parser.add_argument(
        "--local-dir",
        type=Path,
        default=None,
        help="Optional directory containing local GTFS_KRK_{A,M,T}.zip files (skips network).",
    )
    parser.add_argument(
        "--window-days",
        type=int,
        default=35,
        help="Only keep services active in [yesterday .. today + window_days]. Use 0 for all.",
    )
    args = parser.parse_args(argv)

    feed_archives: List[Tuple[str, Path, str]] = []
    for feed_code, filename, mode in FEED_SPECS:
        if args.local_dir is not None:
            archive_path = args.local_dir / filename
            if not archive_path.exists():
                print(f"[skip] Missing local feed {archive_path}", file=sys.stderr)
                continue
        else:
            archive_path = download_feed_zip(args.base_url, filename, args.cache_dir)
        feed_archives.append((feed_code, archive_path, mode))

    if not feed_archives:
        print("Error: no GTFS archives found.", file=sys.stderr)
        return 1

    window_days = None if args.window_days <= 0 else args.window_days
    stats = build_database(feed_archives, args.output, window_days=window_days)
    size_mb = stats["size_bytes"] / (1024 * 1024)
    print(
        f"[done] Built {args.output} ({size_mb:.2f} MB): "
        f"{stats['stops']} stops, {stats['stop_lines']} stop-lines, "
        f"{stats['trips']} trips, {stats['stop_times']} stop_times"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
