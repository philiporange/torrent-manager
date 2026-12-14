# Torrent Manager

A Python application for managing multiple rTorrent and Transmission instances through a FastAPI REST API, web interface, command-line client, and native Apple (iOS/macOS) app. It supports multi-user authentication, automated seeding management, RSS ingestion, rsync-based auto-downloads, HTTP file browsing/streaming, lifecycle callbacks, and automatic media identification.

## Features

- **Multi-server torrent management**: Connect and manage multiple rTorrent and Transmission servers per user, with background polling and circuit-breaker error handling.
- **Authentication and security**: HTTP-only session cookies with sliding expiration and remember-me tokens for interactive use, plus Bearer API keys with optional expiration and revocation for programmatic access. Passwords are hashed with bcrypt.
- **Web interface**: Served directly by the FastAPI server for managing torrents, servers, API keys, RSS feeds, and an admin console with live WebSocket log streaming.
- **CLI and Python client**: `torrent-manager` CLI and `TorrentManagerClient` Python library covering authentication, API keys, servers, torrents, and file downloads.
- **Automated seeding control**: Background seeding monitor tracks seeding duration and auto-pauses public or private torrents after configurable thresholds.
- **Automated file transfers**: Optional rsync-over-SSH transfers of completed torrents to local storage, with optional remote deletion and per-torrent overrides.
- **RSS feed ingestion**: Periodic polling of RSS feeds with per-feed delay windows, rate-limit backoff, and manual refresh.
- **File access and media streaming**: Browse and download files over HTTP/sshfs mount, and stream media via HLS transcoding (`media_server`) served under `/media`.
- **Lifecycle callbacks**: Load custom Python hooks from `~/.torrent_manager/callbacks/` for torrent and transfer lifecycle events.
- **Automatic media identification**: Identifies movies and TV shows on add (via label IDs or `torrent_match`), enriches metadata from TMDB/IMDB via `media_metadata`, and writes Jellyfin-compatible NFO files and artwork.
- **Apple client**: SwiftUI client for macOS and iOS in `apple/` (see [apple/DEPLOYMENT.md](apple/DEPLOYMENT.md)).

## Installation

Requires Python 3.10 or later.

```bash
# Install dependencies
pip install -r requirements.txt

# Or install the package (registers `torrent-manager` and `torrent-manager-server` commands)
pip install -e .
```

Optional extras in `pyproject.toml`:

```bash
pip install -e ".[dev]"        # pytest, pytest-asyncio
pip install -e ".[libtorrent]" # libtorrent
```

Copy `.env.example` to `.env` and adjust settings as needed:

```bash
cp .env.example .env
```

## Quick Start

### Start the API Server and Web UI

```bash
# Using the installed console script
torrent-manager-server

# Or via the convenience script / module
python run.py
python -m torrent_manager.server --reload
```

By default the server binds to `0.0.0.0:8144`.

- Web UI: `http://localhost:8144/`
- Interactive OpenAPI docs: `http://localhost:8144/docs`
- Health check: `http://localhost:8144/health`

Web UI routes served by the server:
- `/` — Torrent dashboard
- `/login` — Login / registration
- `/manage-servers` — Server configuration
- `/manage-api-keys` — API key management
- `/manage-rss` — RSS feed management
- `/admin/console` — Admin user management and live log stream

For production deployments behind HTTPS, set `COOKIE_SECURE=true` (defaults to `false` for local HTTP development).

### Use the CLI

```bash
torrent-manager register myuser mypassword
torrent-manager login myuser mypassword
torrent-manager add-server "Seedbox" rtorrent 192.168.1.10 8080 --rpc-path /RPC2
torrent-manager servers
torrent-manager list
torrent-manager add "magnet:?xt=urn:btih:..." --server <server_id>
```

### Use the Python Client

```python
from torrent_manager import TorrentManagerClient

client = TorrentManagerClient(base_url="http://localhost:8144", api_key="your-api-key")
servers = client.list_servers()
torrents = client.list_torrents()
```

### Local Docker rTorrent Helper

To manage a local rTorrent Docker container for testing or development:

```bash
python -m torrent_manager.rtorrent_server start
python -m torrent_manager.rtorrent_server status
python -m torrent_manager.rtorrent_server test
python -m torrent_manager.rtorrent_server stop
```

## Project Structure

```
torrent_manager/
├── run.py                          # Server entry script
├── pyproject.toml                  # Package metadata and console scripts
├── requirements.txt                # Runtime and test dependencies
├── .env.example                    # Example environment configuration
├── torrent_manager/
│   ├── api/
│   │   ├── main.py                 # FastAPI app, lifespan, background tasks
│   │   ├── dependencies.py         # Auth and server lookup dependencies
│   │   ├── schemas.py              # Pydantic request models
│   │   └── routes/                 # auth, servers, torrents, rss, admin, pages
│   ├── static/                     # Web frontend (HTML, JS, CSS)
│   ├── cli.py                      # `torrent-manager` CLI
│   ├── client.py                   # `TorrentManagerClient` Python library
│   ├── server.py                   # `torrent-manager-server` launcher
│   ├── config.py                   # Defaults and environment variable loading
│   ├── models.py                   # Peewee SQLite models
│   ├── auth.py                     # Users, sessions, remember-me, API keys
│   ├── rtorrent_client.py          # rTorrent XML-RPC client
│   ├── transmission_client.py      # Transmission RPC client
│   ├── polling.py                  # Background server poller with circuit breaker
│   ├── transfer.py                 # Background rsync-over-SSH transfer service
│   ├── rss.py                      # Background RSS feed polling service
│   ├── callbacks.py                # Lifecycle callback loader and base class
│   ├── metadata_service.py         # Automatic media identification and NFO/artwork
│   └── rtorrent_server.py          # Docker rTorrent helper CLI
├── apple/                          # Native SwiftUI macOS/iOS client
├── examples/                       # Example scripts (auth, API keys, callbacks)
└── tests/                          # Pytest test suite
```

## Testing

```bash
pytest tests/
```

Run focused test suites as needed:

```bash
pytest tests/test_auth.py tests/test_api_keys.py -v
pytest tests/test_servers.py tests/test_rss.py tests/test_transfers.py -v
```

## Documentation

- [USAGE.md](USAGE.md) — Complete CLI, Python client, REST API, callbacks, and configuration reference
- [AUTHENTICATION.md](AUTHENTICATION.md) — Session, remember-me, and API key architecture
- [METADATA_PLAN.md](METADATA_PLAN.md) — Automatic media identification design
- [apple/DEPLOYMENT.md](apple/DEPLOYMENT.md) — Building and running the macOS/iOS app
