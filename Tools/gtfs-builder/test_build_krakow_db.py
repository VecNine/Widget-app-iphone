#!/usr/bin/env python3
"""Unit tests for Krakow GTFS SQLite builder (runs 100% offline using synthetic GTFS zips)."""

import datetime
import sqlite3
import tempfile
import textwrap
import unittest
import zipfile
from pathlib import Path

from build_krakow_db import (
    build_database,
    build_display_name,
    extract_platform_code,
    line_sort_key,
    normalize_polish,
    parse_gtfs_time_seconds,
)


def _write_gtfs_zip(path: Path, files: dict[str, str]) -> None:
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for name, content in files.items():
            zf.writestr(name, textwrap.dedent(content).lstrip("\n"))


class BuildKrakowDBTests(unittest.TestCase):
    def test_polish_normalization_and_platform_extraction(self) -> None:
        self.assertEqual(normalize_polish("Bieżanowska 05"), "biezanowska 05")
        self.assertEqual(normalize_polish("Łagiewniki 02"), "lagiewniki 02")
        self.assertEqual(extract_platform_code("Bieżanowska", "646-05", "05"), "05")
        self.assertEqual(extract_platform_code("Bieżanowska", "646-05", ""), "05")
        self.assertEqual(build_display_name("Bieżanowska", "05"), "Bieżanowska 05")
        self.assertEqual(build_display_name("Bieżanowska 05", "05"), "Bieżanowska 05")

    def test_gtfs_time_parsing_including_after_midnight(self) -> None:
        self.assertEqual(parse_gtfs_time_seconds("08:15:30"), 8 * 3600 + 15 * 60 + 30)
        self.assertEqual(parse_gtfs_time_seconds("24:10:00"), 24 * 3600 + 10 * 60)
        self.assertEqual(parse_gtfs_time_seconds("25:05:00"), 25 * 3600 + 5 * 60)
        self.assertIsNone(parse_gtfs_time_seconds("invalid"))

    def test_line_sort_key(self) -> None:
        lines = ["179", "4", "173", "LR0", "52", "102"]
        self.assertEqual(sorted(lines, key=line_sort_key), ["4", "52", "102", "173", "179", "LR0"])

    def test_separates_poles_merges_mpk_and_mobilis_and_keeps_trams_separate(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            zip_a = tmp_dir / "GTFS_KRK_A.zip"
            zip_m = tmp_dir / "GTFS_KRK_M.zip"
            zip_t = tmp_dir / "GTFS_KRK_T.zip"
            out_db = tmp_dir / "krakow_transit.sqlite"

            _write_gtfs_zip(
                zip_a,
                {
                    "stops.txt": """
                        stop_id,stop_code,stop_name,stop_desc,stop_lat,stop_lon,location_type,platform_code
                        10244,646-05,Bieżanowska,05,50.0235,19.9791,0,
                        10245,646-06,Bieżanowska,06,50.0239,19.9789,0,
                    """,
                    "routes.txt": """
                        route_id,route_short_name,route_long_name
                        R173,173,Nowy Bieżanów - Azory
                        R179,179,Kurdwanów - Dworzec
                    """,
                    "calendar.txt": """
                        service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date
                        S_A,0,0,0,0,0,0,0,20261223,20270131
                        S_OLD,0,0,0,0,0,0,0,20250101,20250131
                    """,
                    "calendar_dates.txt": """
                        service_id,date,exception_type
                        S_A,20261223,1
                        S_OLD,20250110,1
                    """,
                    "trips.txt": """
                        trip_id,route_id,service_id,trip_headsign
                        T_A_1,R173,S_A,Azory
                        T_A_2,R179,S_A,Nowy Bieżanów Południe
                        T_OLD,R173,S_OLD,Expired
                    """,
                    "stop_times.txt": """
                        trip_id,arrival_time,departure_time,stop_id,stop_sequence
                        T_A_1,08:05:00,08:05:00,10244,5
                        T_A_2,08:12:00,08:12:00,10245,8
                        T_OLD,08:00:00,08:00:00,10244,5
                    """,
                    "shapes.txt": "shape_id,shape_pt_lat,shape_pt_lon,shape_pt_sequence\nSH1,50.0,19.9,1\n",
                },
            )

            _write_gtfs_zip(
                zip_m,
                {
                    "stops.txt": """
                        stop_id,stop_code,stop_name,stop_desc,stop_lat,stop_lon,location_type,platform_code
                        2967,646-05,Bieżanowska,05,50.0235,19.9791,0,
                    """,
                    "routes.txt": """
                        route_id,route_short_name,route_long_name
                        R152,152,Czyżyny - Cmentarz Olszanica
                    """,
                    "calendar.txt": """
                        service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date
                        S_M,0,0,0,0,0,0,0,20261223,20270131
                    """,
                    "calendar_dates.txt": """
                        service_id,date,exception_type
                        S_M,20261223,1
                    """,
                    "trips.txt": """
                        trip_id,route_id,service_id,trip_headsign
                        T_M_1,R152,S_M,Cmentarz Olszanica
                    """,
                    "stop_times.txt": """
                        trip_id,arrival_time,departure_time,stop_id,stop_sequence
                        T_M_1,08:08:00,08:08:00,2967,3
                    """,
                },
            )

            _write_gtfs_zip(
                zip_t,
                {
                    "stops.txt": """
                        stop_id,stop_code,stop_name,stop_desc,stop_lat,stop_lon,location_type,platform_code
                        stop_298_63019,646-05,Bieżanowska,05,50.0230,19.9817,0,
                    """,
                    "routes.txt": """
                        route_id,route_short_name,route_long_name
                        R3,3,Nowy Bieżanów P+R - Krowodrza Górka
                    """,
                    "calendar.txt": """
                        service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date
                        S_T,0,0,0,0,0,0,0,20261223,20270131
                    """,
                    "calendar_dates.txt": """
                        service_id,date,exception_type
                        S_T,20261223,1
                    """,
                    "trips.txt": """
                        trip_id,route_id,service_id,trip_headsign
                        T_T_1,R3,S_T,Krowodrza Górka
                    """,
                    "stop_times.txt": """
                        trip_id,arrival_time,departure_time,stop_id,stop_sequence
                        T_T_1,08:03:00,08:03:00,stop_298_63019,10
                    """,
                },
            )

            stats = build_database(
                [("A", zip_a, "bus"), ("M", zip_m, "bus"), ("T", zip_t, "tram")],
                out_db,
                window_days=14,
                reference_date=datetime.date(2026, 12, 23),
            )
            # 2 bus poles (646-05 merged A+M, 646-06 A) + 1 separate tram platform (646-05 T)
            self.assertEqual(stats["stops"], 3)
            # Expired S_OLD trip pruned out!
            self.assertEqual(stats["trips"], 4)
            self.assertEqual(stats["stop_times"], 4)

            conn = sqlite3.connect(str(out_db))
            try:
                stops = conn.execute(
                    "SELECT stop_uid, name, transport_mode, line_summary, source_feeds FROM stops ORDER BY stop_uid"
                ).fetchall()
                self.assertEqual(
                    stops,
                    [
                        ("bus:646-05", "Bieżanowska 05", "bus", "152, 173", "A,M"),
                        ("bus:646-06", "Bieżanowska 06", "bus", "179", "A"),
                        ("tram:646-05", "Bieżanowska 05", "tram", "3", "T"),
                    ],
                )

                # Verify stop_feed_refs preserved raw stop IDs for GTFS-RT correlation
                refs = conn.execute(
                    """
                    SELECT r.feed, r.raw_stop_id
                    FROM stop_feed_refs r
                    JOIN stops s ON s.stop_pk = r.stop_pk
                    WHERE s.stop_uid = 'bus:646-05'
                    ORDER BY r.feed
                    """
                ).fetchall()
                self.assertEqual(refs, [("A", "10244"), ("M", "2967")])
            finally:
                conn.close()


if __name__ == "__main__":
    unittest.main()
