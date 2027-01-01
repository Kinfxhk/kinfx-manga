import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch


class ProgressTests(unittest.TestCase):
    def test_backwards_read_and_delayed_sync(self):
        with tempfile.TemporaryDirectory() as directory, patch.dict(os.environ, KINFX_MANGA_DATA=directory):
            from server import app

            first = {
                "item": {"source": "test", "id": "1"},
                "lastChapterID": "b", "lastPageIndex": 7, "totalPages": 10,
                "lastReadAt": "2026-01-01T00:00:00Z", "chapterProgress": {"a": 1, "b": 7},
            }
            newer = dict(first, lastReadAt=1800000000, lastPageIndex=3, chapterProgress={"b": 3})
            with patch.object(app, "LIBRARY_PATH", Path(directory) / "library.json"):
                for snapshot in (first, newer, first):
                    app.api_sync_library({"bookmarks": [snapshot]})
                saved = app.api_get_library()["bookmarks"][0]
            self.assertEqual(saved["lastReadAt"], newer["lastReadAt"])
            self.assertEqual(saved["lastPageIndex"], 3)
            self.assertEqual(saved["chapterProgress"], {"a": 1, "b": 3})
