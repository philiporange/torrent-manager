"""
Tests for the normalized torrent payload shape shared by both clients.

The API is consumed by the web frontend, the CLI and the iOS/macOS app, all of
which read `state` as a descriptive string and byte counts as ints. rTorrent
reports d.state as 0/1 and Transmission derives bytes_done as a float, so both
clients have to normalize before yielding.
"""

import unittest

from torrent_manager.rtorrent_client import RTorrentClient
from torrent_manager.transmission_client import TransmissionClient


class FakeMulticall:
    """Stands in for the xmlrpc d.multicall2 endpoint."""

    def __init__(self, rows):
        self.rows = rows

    def multicall2(self, *args):
        return self.rows


class FakeRPC:
    def __init__(self, rows):
        self.d = FakeMulticall(rows)


def rtorrent_row(state, is_active, complete):
    """One d.multicall2 row in the order list_torrents() requests them."""
    return [
        "ABCDEF0123456789ABCDEF0123456789ABCDEF01",  # d.hash
        "example.iso",                               # d.name
        "/downloads/example.iso",                    # d.base_path
        "/downloads",                                # d.directory
        1000,                                        # d.size_bytes
        0,                                           # d.is_multi_file
        500,                                         # d.bytes_done
        state,                                       # d.state
        is_active,                                   # d.is_active
        complete,                                    # d.complete
        1500,                                        # d.ratio
        10,                                          # d.up.rate
        20,                                          # d.down.rate
        3,                                           # d.peers_connected
        2,                                           # d.priority
        1,                                           # d.is_private
    ]


class TestRTorrentStateNormalization(unittest.TestCase):
    def _list(self, state, is_active, complete):
        client = RTorrentClient.__new__(RTorrentClient)
        client.client = FakeRPC([rtorrent_row(state, is_active, complete)])
        client.view = "main"
        return list(client.list_torrents())[0]

    def test_stopped(self):
        self.assertEqual(self._list(state=0, is_active=0, complete=0)["state"], "stopped")

    def test_stopped_even_when_complete(self):
        self.assertEqual(self._list(state=0, is_active=0, complete=1)["state"], "stopped")

    def test_paused_when_started_but_inactive(self):
        self.assertEqual(self._list(state=1, is_active=0, complete=0)["state"], "paused")

    def test_downloading(self):
        self.assertEqual(self._list(state=1, is_active=1, complete=0)["state"], "downloading")

    def test_seeding(self):
        self.assertEqual(self._list(state=1, is_active=1, complete=1)["state"], "seeding")

    def test_state_is_always_a_string(self):
        for state, active, complete in [(0, 0, 0), (1, 0, 0), (1, 1, 0), (1, 1, 1)]:
            self.assertIsInstance(self._list(state, active, complete)["state"], str)

    def test_other_fields_unaffected(self):
        item = self._list(state=1, is_active=1, complete=0)
        self.assertIs(item["is_active"], True)
        self.assertIs(item["complete"], False)
        self.assertIs(item["is_private"], True)
        self.assertEqual(item["progress"], 0.5)
        self.assertEqual(item["size"], 1000)


class FakeTransmissionFile:
    selected = True
    priority = "normal"
    name = "example.iso"
    size = 1000
    completed = 500


class FakeTransmissionTorrent:
    hashString = "ABCDEF0123456789ABCDEF0123456789ABCDEF01"
    name = "example.iso"
    download_dir = "/downloads"
    total_size = 1000
    file_count = 1
    status = "downloading"
    ratio = 1.5
    rate_upload = 10
    rate_download = 20
    peers_connected = 3
    magnet_link = None
    is_private = False

    def __init__(self, progress):
        self.progress = progress

    def get_files(self):
        return [FakeTransmissionFile()]


class FakeTransmissionRPC:
    def __init__(self, torrents):
        self._torrents = torrents

    def get_torrents(self):
        return self._torrents


class TestTransmissionPayload(unittest.TestCase):
    def _list(self, progress):
        client = TransmissionClient.__new__(TransmissionClient)
        client.client = FakeTransmissionRPC([FakeTransmissionTorrent(progress)])
        return list(client.list_torrents())[0]

    def test_bytes_done_is_an_int(self):
        """A fractional percentage must not leak a float byte count."""
        item = self._list(33.3)
        self.assertIsInstance(item["bytes_done"], int)
        self.assertEqual(item["bytes_done"], 333)

    def test_bytes_done_complete(self):
        self.assertEqual(self._list(100)["bytes_done"], 1000)

    def test_state_is_a_string(self):
        self.assertIsInstance(self._list(50)["state"], str)

    def test_progress_is_a_fraction(self):
        self.assertEqual(self._list(50)["progress"], 0.5)


if __name__ == "__main__":
    unittest.main()
