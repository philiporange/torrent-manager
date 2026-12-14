# Torrent Manager Usage Reference

Practical reference for running the server, using the CLI and Python client, calling the REST API, writing lifecycle callbacks, and configuring environment variables.

## Running the Server

Start the FastAPI server using any of the following commands:

```bash
torrent-manager-server
python run.py
python -m torrent_manager.server
```

### Server CLI Flags

| Flag | Default | Description |
|------|---------|-------------|
| `--host` | `0.0.0.0` (or `HOST` env var) | Interface to bind to |
| `--port` | `8144` (or `PORT` env var) | Port to listen on |
| `--reload` | `False` | Enable uvicorn auto-reload for development |
| `--workers` | `1` | Number of uvicorn worker processes |

Examples:

```bash
torrent-manager-server --port 8080 --host 127.0.0.1
python -m torrent_manager.server --reload
```

Before starting, the launcher checks port availability with up to 5 retries (2 seconds apart) to accommodate restarts.

On startup, the server launches background services:
- Expired session, remember-me token, and API key cleanup
- `media_server` HLS transcoding worker (output served at `/media`)
- Public tracker list fetch (`AUGMENT_TRACKERS`)
- Seeding duration monitor (`seeding_monitor_task`)
- Torrent poller (`TorrentPoller`)
- File transfer service (`TransferService`)
- RSS feed polling service (`RSSService`)

## CLI (`torrent-manager`)

Installed as `torrent-manager` (or run via `python -m torrent_manager.cli`).

### Global Flags

| Flag | Default | Description |
|------|---------|-------------|
| `--url` | `http://localhost:8144` | API base URL |
| `--api-key` | None | Bearer API key (skips saved session cookies) |

Session cookies from `login` are persisted to `~/.torrent_manager_session`.

### Authentication & API Key Commands

```bash
torrent-manager register <username> <password>
torrent-manager login <username> <password>
torrent-manager logout
torrent-manager whoami

torrent-manager create-key <name> [--days N]
torrent-manager list-keys
torrent-manager revoke-key <prefix>
```

### Server Management Commands

```bash
torrent-manager servers
torrent-manager server <server_id>
torrent-manager test-server <server_id>
torrent-manager remove-server <server_id>

torrent-manager add-server <name> <rtorrent|transmission> <host> <port> \
  [--username USER] [--password PASS] [--rpc-path /RPC2] [--ssl] \
  [--http-host HOST] [--http-port PORT] [--http-path PATH] \
  [--http-username USER] [--http-password PASS] [--http-ssl]

torrent-manager update-server <server_id> \
  [--name NAME] [--host HOST] [--port PORT] \
  [--username USER] [--password PASS] [--rpc-path PATH] \
  [--ssl | --no-ssl] [--enable | --disable] \
  [--http-host HOST] [--http-port PORT] [--http-path PATH] \
  [--http-username USER] [--http-password PASS] [--http-ssl | --no-http-ssl]
```

### Torrent Commands

```bash
torrent-manager list [--server <server_id>]
torrent-manager add <magnet_or_url_or_file_path> --server <server_id> [--no-start]
torrent-manager info <info_hash> [--server <server_id>]
torrent-manager start <info_hash> [--server <server_id>]
torrent-manager stop <info_hash> [--server <server_id>]
torrent-manager remove <info_hash> [--server <server_id>]
```

When the `uri` argument to `add` exists on the local filesystem, the CLI uploads it as a `.torrent` file; otherwise it sends it as a magnet URI, info hash, or HTTP(S) URL.

### File Commands

```bash
torrent-manager files <info_hash> [--server <server_id>]
torrent-manager browse <server_id> [path]
torrent-manager download <server_id> <file_path> [-o OUTPUT]
```

### Helper CLIs

#### Local Docker rTorrent Launcher

```bash
python -m torrent_manager.rtorrent_server start
python -m torrent_manager.rtorrent_server stop
python -m torrent_manager.rtorrent_server status
python -m torrent_manager.rtorrent_server test [-v] [-f]
```

- `-v, --verbose`: Print full JSON details for each torrent.
- `-f, --files`: Include file listings for each torrent.

#### Direct Maintenance CLI

```bash
python -m torrent_manager get <section> <key>
python -m torrent_manager set <section> <key> <value>
python -m torrent_manager maintenance
```

Reads/writes INI settings in `CONFIG_PATH` (default `~/.rtorrent_manager.conf`) and runs `Manager.run_maintenance()`.

## Python Client (`TorrentManagerClient`)

Import from `torrent_manager` or `torrent_manager.client`:

```python
from torrent_manager import TorrentManagerClient

# Default base_url is "http://localhost:8144"
client = TorrentManagerClient(base_url="http://localhost:8144", api_key="your-api-key")
```

### Authentication & API Keys

```python
client = TorrentManagerClient("http://localhost:8144")

client.register("alice", "secretpassword")
client.login("alice", "secretpassword", remember_me=True)
me = client.get_me()

# Create an API key (requires authenticated session; full key returned once)
key = client.create_api_key("automation", expires_days=90)
api_key = key["api_key"]

keys = client.list_api_keys()
client.revoke_api_key(api_key[:8])
client.logout()
```

### Server Management

```python
server = client.add_server(
    name="My rTorrent",
    server_type="rtorrent",       # "rtorrent" or "transmission"
    host="192.168.1.10",
    port=8080,
    username="rpc_user",
    password="rpc_password",
    rpc_path="/RPC2",
    use_ssl=False,
    http_host="192.168.1.10",
    http_port=80,
    http_path="/downloads",
    http_username="http_user",
    http_password="http_password",
    http_use_ssl=False,
)
server_id = server["id"]

servers = client.list_servers()
details = client.get_server(server_id)
status = client.test_server(server_id)
client.update_server(server_id, name="Primary Seedbox", enabled=True)
client.delete_server(server_id)
```

### Torrent Operations

```python
# List torrents (all servers or filtered by server_id)
torrents = client.list_torrents()
torrents = client.list_torrents(server_id=server_id)

# Add by magnet URI, info hash, or HTTP(S) URL
client.add_torrent("magnet:?xt=urn:btih:...", server_id=server_id, start=True, labels=["movies"])
client.add_magnet("magnet:?xt=urn:btih:...", server_id=server_id, start=True)
client.add_url("https://example.com/file.torrent", server_id=server_id, start=True)

# Upload local .torrent file
client.upload_torrent("/path/to/file.torrent", server_id=server_id, start=True)

# Inspect and control torrents (server_id is optional; searches all servers if omitted)
info = client.get_torrent(info_hash, server_id=server_id)
client.start_torrent(info_hash, server_id=server_id)
client.stop_torrent(info_hash, server_id=server_id)
client.delete_torrent(info_hash, server_id=server_id)
```

### File Browsing and Downloads

```python
# List files belonging to a torrent
torrent_files = client.list_torrent_files(info_hash, server_id=server_id)

# Browse server HTTP/mount directory
listing = client.list_server_files(server_id, path="downloads")

# Download a file to disk
saved_path = client.download_file(server_id, "downloads/example.mkv", output_path="example.mkv")

# Stream a file (caller must close response)
with client.download_file_stream(server_id, "downloads/example.mkv") as resp:
    for chunk in resp.iter_content(chunk_size=65536):
        pass
```

## REST API Reference

All endpoints except `/auth/register`, `/auth/login`, `/health`, `/config.js`, and HTML pages require authentication via session cookie or `Authorization: Bearer <api_key>` header. Interactive OpenAPI docs are available at `http://localhost:8144/docs`.

### Authentication & API Keys

| Method | Endpoint | Description |
|--------|----------|-------------|
| `POST` | `/auth/register` | Register user (`username`, `password`) |
| `POST` | `/auth/login` | Login (`username`, `password`, optional `remember_me`) |
| `POST` | `/auth/logout` | Destroy session and clear cookies |
| `GET` | `/auth/me` | Current user info and auth method |
| `POST` | `/auth/api-keys` | Create API key (`name`, optional `expires_days`) |
| `GET` | `/auth/api-keys` | List current user's API keys |
| `DELETE` | `/auth/api-keys/{key_prefix}` | Revoke API key by prefix |

### Servers, Files & Streaming

| Method | Endpoint | Description |
|--------|----------|-------------|
| `POST` | `/servers` | Add server (`name`, `server_type`, `host`, `port`, optional RPC/HTTP/SSH/auto-download fields) |
| `GET` | `/servers` | List user's servers |
| `GET` | `/servers/{server_id}` | Get server details |
| `PUT` | `/servers/{server_id}` | Update server configuration |
| `DELETE` | `/servers/{server_id}` | Delete server |
| `POST` | `/servers/{server_id}/test` | Test server RPC connectivity |
| `GET` | `/servers/{server_id}/files?path=` | List files via mount path or HTTP server |
| `GET` | `/servers/{server_id}/download/{file_path}` | Download a file |
| `POST` | `/servers/{server_id}/stream/{file_path}` | Start or retrieve an HLS transcode job |
| `GET` | `/servers/{server_id}/stream/{job_id}/info` | Poll HLS transcode job status/playlist |

### Torrents, Labels, Settings & Metadata

| Method | Endpoint | Description |
|--------|----------|-------------|
| `GET` | `/torrents` | List torrents (optional `server_id` query param) |
| `POST` | `/torrents` | Add torrent (`uri`, `server_id`, optional `start`, `labels`) |
| `POST` | `/torrents/upload` | Upload a `.torrent` file (`server_id`, `start` query params) |
| `POST` | `/torrents/upload/batch` | Upload multiple `.torrent` files |
| `GET` | `/torrents/{info_hash}` | Get torrent details |
| `POST` | `/torrents/{info_hash}/start` | Start torrent |
| `POST` | `/torrents/{info_hash}/stop` | Stop/pause torrent |
| `DELETE` | `/torrents/{info_hash}` | Remove torrent |
| `GET` | `/torrents/{info_hash}/files` | List files in a torrent |
| `GET` | `/torrents/{info_hash}/labels` | Get torrent labels |
| `PUT` | `/torrents/{info_hash}/labels` | Replace labels (`{"labels": [...]}`) |
| `POST` | `/torrents/{info_hash}/labels` | Add a label (`{"label": "..."}`) |
| `DELETE` | `/torrents/{info_hash}/labels/{label}` | Remove a label |
| `GET` | `/torrents/{info_hash}/settings` | Get per-torrent transfer settings |
| `PUT` | `/torrents/{info_hash}/settings` | Update per-torrent `download_path`, `auto_download`, `auto_delete_remote` |
| `GET` | `/torrents/{info_hash}/metadata` | Get media identification metadata status |
| `POST` | `/torrents/{info_hash}/identify?force=false` | Trigger media identification |
| `PUT` | `/torrents/{info_hash}/metadata?media_id=...` | Manually assign a media ID (e.g. `id:imdb:tt0133093`) |

### Transfers

| Method | Endpoint | Description |
|--------|----------|-------------|
| `GET` | `/transfers` | List file transfer jobs |
| `POST` | `/transfers` | Start manual transfer (`torrent_hash`, `server_id`, optional `download_path`) |
| `GET` | `/transfers/{job_id}` | Get transfer job status |
| `DELETE` | `/transfers/{job_id}` | Cancel/delete transfer job |

### RSS Feeds

| Method | Endpoint | Description |
|--------|----------|-------------|
| `GET` | `/rss/feeds` | List user's RSS feeds |
| `POST` | `/rss/feeds` | Create RSS feed (`name`, `url`, `server_id`, `delay_hours`, `enabled`) |
| `GET` | `/rss/feeds/{feed_id}` | Get feed details |
| `PUT` | `/rss/feeds/{feed_id}` | Update feed |
| `DELETE` | `/rss/feeds/{feed_id}` | Delete feed |
| `POST` | `/rss/feeds/{feed_id}/refresh` | Trigger immediate feed poll |
| `GET` | `/rss/items` | List tracked RSS feed items |

### Admin

All admin endpoints require an admin user.

| Method | Endpoint | Description |
|--------|----------|-------------|
| `GET` | `/admin/users` | List all users |
| `POST` | `/admin/users` | Create user (`username`, `password`, `is_admin`) |
| `PUT` | `/admin/users/{user_id}` | Update user (`password`, `is_admin`) |
| `DELETE` | `/admin/users/{user_id}` | Delete user (cannot delete self) |
| `WS` | `/admin/logs/ws` | Stream server logs (authenticates via session cookie) |
| `GET` | `/admin/console` | Serve admin web console |

### curl Examples

```bash
# List torrents with an API key
curl -H "Authorization: Bearer <api_key>" \
  http://localhost:8144/torrents

# Add a magnet URI to a specific server
curl -X POST http://localhost:8144/torrents \
  -H "Authorization: Bearer <api_key>" \
  -H "Content-Type: application/json" \
  -d '{"uri": "magnet:?xt=urn:btih:...", "server_id": "<server_id>", "start": true}'

# Upload a .torrent file
curl -X POST "http://localhost:8144/torrents/upload?server_id=<server_id>&start=true" \
  -H "Authorization: Bearer <api_key>" \
  -F "file=@example.torrent"

# Manually set media metadata ID
curl -X PUT "http://localhost:8144/torrents/<info_hash>/metadata?media_id=id:imdb:tt0133093" \
  -H "Authorization: Bearer <api_key>"
```

## Lifecycle Callbacks

Python files placed in `CALLBACK_DIR` (default `~/.torrent_manager/callbacks`) that subclass `TorrentCallback` are loaded automatically and invoked asynchronously.

Supported methods on `TorrentCallback` (matching `TorrentEvent`):
- `on_added(torrent_info)`
- `on_started(torrent_info)`
- `on_stopped(torrent_info)`
- `on_completed(torrent_info)`
- `on_removed(torrent_info)`
- `on_error(torrent_info)`
- `on_transfer_started(torrent_info)`
- `on_transfer_completed(torrent_info)`

Example (`~/.torrent_manager/callbacks/notify.py`):

```python
from torrent_manager.callbacks import TorrentCallback, TorrentInfo

class LogCompletedCallback(TorrentCallback):
    async def on_completed(self, torrent_info: TorrentInfo) -> None:
        print(f"Completed: {torrent_info.name} on {torrent_info.server_name}")
```

`TorrentInfo` provides core client state (`info_hash`, `name`, `server_id`, `server_name`, `server_type`, `size`, `progress`, `state`, `is_active`, `is_complete`, `is_private`, `download_rate`, `upload_rate`, `seeders`, `leechers`, `ratio`, `base_path`, `labels`), database records (`db_torrent`, `db_statuses`, `db_actions`, `db_server`, `db_transfers`, `db_settings`), and event metadata (`event`, `event_time`, `error_message`). See `examples/example_callback.py` for more patterns.

## Configuration & Environment Variables

Configuration is loaded from `~/.env` and then the project `.env` (project `.env` overrides `~/.env`), with environment variables taking precedence. Defaults are defined in `torrent_manager/config.py`.

### Server, API & Security

| Variable | Default | Description |
|----------|---------|-------------|
| `HOST` | `0.0.0.0` | Server bind host |
| `PORT` | `8144` | Server bind port |
| `API_HOST` | `localhost` | Host advertised in `/config.js` |
| `API_PORT` | `8144` | Port advertised in `/config.js` |
| `API_BASE_PATH` | `""` | Optional URL prefix for reverse proxies |
| `COOKIE_SECURE` | `false` | Set `true` in production behind HTTPS |

### Storage & Logging

| Variable | Default | Description |
|----------|---------|-------------|
| `DEBUG` | `True` | Debug mode |
| `VERBOSE` | `False` | Verbose logging |
| `LOG_PATH` | `rtorrent_manager.log` | Log file path |
| `LOG_LEVEL` | `DEBUG` (if `DEBUG`) else `INFO` | Loguru log level |
| `LOG_ROTATION` | `1 week` | Log rotation policy |
| `LOG_RETENTION` | `1 month` | Log retention policy |
| `SQLITE_DB_PATH` | temporary file | Path to SQLite database (set persistently in `.env`) |
| `REDISLITE_DB_PATH` | temporary file | Path to Redislite database |
| `DB_PATH` | `activity_logs.db` | Legacy activity DB path |
| `CONFIG_PATH` | `~/.rtorrent_manager.conf` | INI config path for `python -m torrent_manager` |
| `INCOMPLETE_PATH` | `~/downloads` | Incomplete downloads directory |
| `COMPLETE_PATH` | `~/complete` | Completed downloads directory |

### Seeding, Polling & Timeouts

| Variable | Default | Description |
|----------|---------|-------------|
| `AUTO_PAUSE_SEEDING` | `true` | Automatically pause torrents after seed duration |
| `PUBLIC_SEED_DURATION` | `0` | Seconds to seed public torrents before pausing |
| `PRIVATE_SEED_DURATION` | `604800` | Seconds to seed private torrents (7 days) |
| `SEEDING_CHECK_INTERVAL` | `60` | Seeding monitor interval (seconds) |
| `MAX_INTERVAL` | `300` | Max status gap counted toward seeding duration (seconds) |
| `POLL_SERVER_IDLE_INTERVAL` | `60` | Server poll interval when idle (seconds) |
| `POLL_SERVER_ACTIVE_INTERVAL` | `15` | Server poll interval with active downloads (seconds) |
| `CLIENT_TIMEOUT` | `30` | Timeout for user-initiated client RPC calls (seconds) |
| `MONITOR_TIMEOUT` | `30` | Timeout for background monitor RPC calls (seconds) |

### Transfers, RSS & Trackers

| Variable | Default | Description |
|----------|---------|-------------|
| `TRANSFER_MAX_CONCURRENT` | `2` | Maximum concurrent rsync transfers |
| `TRANSFER_MAX_RETRIES` | `3` | Retry count for failed transfers |
| `RSS_POLL_INTERVAL` | `300` | RSS feed polling interval (seconds) |
| `RSS_RETRY_DELAY` | `900` | Delay before retrying failed RSS additions (seconds) |
| `RSS_429_BACKOFF_BASE` | `1800` | Base backoff on HTTP 429 responses (seconds) |
| `RSS_429_BACKOFF_MULTIPLIER` | `2` | Exponential backoff multiplier for 429s |
| `RSS_429_BACKOFF_MAX` | `21600` | Maximum 429 backoff cap (seconds) |
| `RSS_RATE_LIMIT_DELAY` | `2.0` | Delay between processing RSS items (seconds) |
| `RSS_MAX_ITEMS_PER_CYCLE` | `50` | Maximum RSS items processed per cycle |
| `TORRENT_URL_MIN_INTERVAL` | `5` | Minimum seconds between HTTP `.torrent` fetches per host |
| `AUGMENT_TRACKERS` | `true` | Append public trackers to public torrents |
| `TRACKERS_LIST_URL` | ngosang `trackers_best.txt` | URL for public tracker list |

### Magnet Resolver, Callbacks & Metadata

| Variable | Default | Description |
|----------|---------|-------------|
| `MAGNET_RESOLVER_ENABLED` | `true` | Resolve magnets to `.torrent` via `magnet2torrent` |
| `MAGNET_RESOLVER_TIMEOUT` | `300` | Magnet resolution timeout (seconds) |
| `MAGNET_RESOLVER_ENABLE_DHT` | `false` | Enable DHT in magnet resolver |
| `MAGNET_RESOLVER_PROXY_HOST` | `None` | Optional proxy host for magnet resolver |
| `MAGNET_RESOLVER_PROXY_PORT` | `None` | Optional proxy port for magnet resolver |
| `MAGNET_RESOLVER_HTTP_PROXY` | `None` | Optional HTTP proxy URL for magnet resolver |
| `CALLBACK_DIR` | `~/.torrent_manager/callbacks` | Directory scanned for `TorrentCallback` scripts |
| `METADATA_AUTO_IDENTIFY` | `true` | Auto-identify media when torrents are added |
| `METADATA_MIN_CONFIDENCE` | `0.7` | Minimum confidence required to write metadata files |
| `METADATA_DOWNLOAD_ARTWORK` | `true` | Download poster and fanart images |
| `METADATA_GENERATE_NFO` | `true` | Generate Jellyfin-compatible NFO files |
| `METADATA_USE_LLM_FALLBACK` | `false` | Enable LLM fallback for low-confidence matches |
| `TMDB_API_KEY` | `None` | TMDB API key for metadata enrichment |

### Direct Client Defaults

| Variable | Default | Description |
|----------|---------|-------------|
| `RTORRENT_RPC_URL` | `http://localhost:9080/RPC2` | Default rTorrent XML-RPC URL |
| `TRANSMISSION_HOST` | `localhost` | Default Transmission host |
| `TRANSMISSION_PORT` | `9091` | Default Transmission port |
| `TRANSMISSION_USERNAME` | `""` | Default Transmission username |
| `TRANSMISSION_PASSWORD` | `""` | Default Transmission password |
| `CONTAINER_NAME` | `rtorrent-manager` | Docker container name for `rtorrent_server` |

## Troubleshooting

- **Database resets between runs**: `SQLITE_DB_PATH` defaults to a temporary file in `config.py`. Set `SQLITE_DB_PATH` in `.env` (for example `/tmp/torrent_manager/db.sqlite` or a persistent path) so users, servers, and history persist across restarts.
- **Cookies not stored in browser over HTTP**: Ensure `COOKIE_SECURE=false` when accessing the server over plain HTTP. Set `COOKIE_SECURE=true` only when serving over HTTPS.
- **Private tracker IP mismatch on URL add**: When adding torrents by HTTP(S) URL, the Torrent Manager server fetches the `.torrent` file. If a private tracker rejects the server's IP, download the `.torrent` file locally and use `POST /torrents/upload` or `torrent-manager add /path/to/file.torrent --server <server_id>`.
- **Manual media identification**: If automatic identification has low confidence, assign a media ID via a label (`id:imdb:tt0133093`, `tt0133093`, `id:tmdb:movie:603`, or `id:tmdb:tv:1396`) or call `PUT /torrents/{info_hash}/metadata?media_id=...`.
