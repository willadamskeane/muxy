# Socket Control

Muxy exposes a local Unix socket control API for creating and closing terminal panes.

## Socket location

The socket path is exported inside Muxy panes as `MUXY_SOCKET_PATH`, with the current pane id in `MUXY_PANE_ID`.

## Protocol

Send one compact JSON object per line, then wait for one response line.

Multiple newline-delimited requests may be sent on one connection. Clients that omit a trailing newline are still accepted when the connection closes.

This API is local only:

- Unix domain socket only
- private filesystem permissions
- no network listener
- `cwd` must be an existing directory

### `terminal.create`

Request fields:

| Field | Required | Notes |
| --- | --- | --- |
| `type` | yes | Must be `terminal.create` |
| `id` | no | Optional request id echoed back in the response |
| `title` | yes | Pane title |
| `command` | yes | Command to run |
| `cwd` | yes | Existing directory path |
| `split` | no | `right`, `left`, `down`, or `up`; defaults to `right` |
| `focus` | no | Defaults to `false` |
| `closeOnExit` | no | Compatibility field accepted by the API; defaults to `true` |
| `sourcePaneID` | no | UUID of the source pane for routing |

Response:

```json
{"id":"req-1","ok":true,"paneID":"..."}
```

On failure:

```json
{"id":"req-1","ok":false,"error":"routing error"}
```

### `terminal.close`

Request fields:

| Field | Required | Notes |
| --- | --- | --- |
| `type` | yes | Must be `terminal.close` |
| `id` | no | Optional request id echoed back in the response |
| `paneID` | yes | UUID of the pane to close |

Response:

```json
{"id":"req-2","ok":true}
```

## OpenCode and oh-my-opencode-slim

This requires an `oh-my-opencode-slim` version or fork that includes Muxy multiplexer support.

Use `config type: muxy` when OpenCode should always run under Muxy:

```json
{ "multiplexer": { "type": "muxy" } }
```

Use `config type: auto` when the wrapper should choose based on the current terminal:

```json
{ "multiplexer": { "type": "auto" } }
```

In Muxy-capable `oh-my-opencode-slim`, `auto` prefers:

1. Muxy when `MUXY_SOCKET_PATH` is set and `MUXY_PANE_ID` is a valid UUID
2. tmux
3. zellij
4. none

Explicit `tmux` or `zellij` config overrides `auto` when a user wants nested multiplexer panes instead of native Muxy panes.

Launch OpenCode with the same port in both places:

```bash
OPENCODE_PORT=$port opencode --port "$port"
```

Run OpenCode inside a Muxy pane so `MUXY_SOCKET_PATH`, `MUXY_PANE_ID`, `MUXY_PROJECT_ID`, `MUXY_WORKTREE_ID`, and conditional `MUXY_HOOK_SCRIPT` are exported.

## Troubleshooting

- **Socket not found:** confirm Muxy is running and `MUXY_SOCKET_PATH` points to `~/Library/Application Support/Muxy/muxy.sock`.
- **No panes appear:** check that `sourcePaneID` points to a live Muxy pane or omit it to route through the active pane.
- **OpenCode `--port` mismatch:** make sure `OPENCODE_PORT` and `--port` use the same value.
- **Nested tmux/zellij:** `auto` prefers Muxy when the Muxy env vars are valid; use explicit `tmux` or `zellij` if you want nested multiplexer panes.
