# MCP server

Meeting Transcriber exposes a local [Model Context Protocol](https://modelcontextprotocol.io)
server while the app is running so Claude Code (or any other MCP-aware
client on the same Mac) can list, read, filter, and tag your transcripts.

## What it is

- **Where it runs:** in-process inside Meeting Transcriber, on a tiny
  HTTP listener at `http://127.0.0.1:47823/mcp`.
- **Started/stopped with the app.** No menu toggle, no settings UI.
  Quit the app and the endpoint goes away.
- **Localhost only.** The listener is bound to the loopback interface,
  and the MCP transport rejects requests whose `Origin` header isn't
  localhost. Other devices on your network cannot reach it.
- **Mostly read-only.** Tools cannot record, delete, or summarize. The
  `set_tags` tool can replace a transcript's tag list through the running
  app, and persists the updated transcript JSON/Markdown. A
  [read-only endpoint](#read-only-endpoint-and-chatgpt) leaves it out.

## Tools

| Tool | Args | Returns |
| --- | --- | --- |
| `list_transcripts` | `query` (optional substring on title), `tags` (optional array; transcript must contain all listed tags) | JSON array of `{ id, title, date, durationSeconds, language, hasSummary, tags }`, newest first |
| `list_tags` | none | JSON array of `{ name, color, count }`, sorted by usage count |
| `get_transcript` | `id` (required) | The full markdown transcript |
| `get_summary` | `id` (required) | Markdown with the LLM summary, action items, and the model + timestamp. Errors if the transcript hasn't been summarized yet. |
| `set_tags` | `id` (required), `tags` (required array) | Replaces the transcript's full tag list and returns `{ id, tags }`. Unknown tag names are auto-created in the managed catalog. |
| `get_live_transcript` | `cursor` (optional integer from the previous call) | JSON `{ recording, status, cursor, recordingStartedAt, transcript }`. `transcript` is Markdown of the live draft added after `cursor`. Live text exists only when the user turned on **Live transcript** on the Record tab; it comes from Azure Speech real-time recognition when an Azure Speech key is set (about 1 s behind), otherwise from Parakeet on device (about 15 s behind), and only separates the user (mic) from "Others" (system audio). Text still being spoken is never returned. |

`set_tags` uses replace semantics: to add one tag, first read the current
`tags` field from `list_transcripts`, append the new tag client-side, then
send the complete replacement list.

## Connecting Claude Code

Once, from any directory:

```sh
claude mcp add --transport http meeting-transcriber http://127.0.0.1:47823/mcp
```

Verify:

```sh
claude mcp list
```

You should see `meeting-transcriber` and, while the app is running,
its status as connected. Inside a Claude Code session you can then
ask things like:

- "Find my meeting with Acme last week and summarize the action items."
- "Pull the transcript of `<title>` and quote the part where we discussed pricing."
- "List my available tags, then show transcripts tagged `Client`."
- "Set the tags on transcript `<id>` to `Client` and `Follow-up`."

If the app isn't running, Claude Code will mark the server as down —
launch Meeting Transcriber and re-run the request.

### Project-scoped alternative

If you'd rather have Claude Code register it per-project, drop a
`.mcp.json` at your repo root:

```json
{
  "mcpServers": {
    "meeting-transcriber": {
      "type": "http",
      "url": "http://127.0.0.1:47823/mcp"
    }
  }
}
```

## Smoke test without a client

Curl the `tools/list` method directly:

```sh
curl -sS http://127.0.0.1:47823/mcp \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json' \
  -H 'MCP-Protocol-Version: 2025-11-25' \
  -H 'Origin: http://localhost' \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'
```

A healthy response is a JSON-RPC envelope listing the five tools
above.

## Read-only endpoint and ChatGPT

The same listener also serves `http://127.0.0.1:47823/mcp-readonly`. It
lists only tools annotated `readOnlyHint: true`, so `set_tags` is absent
and calling it returns an error. Use it for any client that should read
transcripts but never change them.

ChatGPT can reach it through the
[OpenAI Secure MCP Tunnel](https://developers.openai.com/api/docs/guides/secure-mcp-tunnels):
`tunnel-client` runs on the Mac, makes only outbound connections to
OpenAI, and forwards ChatGPT's MCP requests to the local endpoint. No
port is opened to the internet.

1. Create a tunnel at platform.openai.com → Settings → Tunnels, and a
   runtime API key with Tunnels Read + Use.
2. Create a profile pointing at the read-only endpoint:

   ```sh
   tunnel-client init --sample sample_mcp_remote_no_auth \
     --profile meeting-transcriber --tunnel-id tunnel_... \
     --mcp-server-url http://127.0.0.1:47823/mcp-readonly \
     --health-listen-addr 127.0.0.1:47824
   tunnel-client doctor --profile meeting-transcriber
   tunnel-client run --profile meeting-transcriber
   ```

   `tunnel-client` reads the key from `CONTROL_PLANE_API_KEY` (or a
   `file:` reference). To keep it in the Keychain, have a launchd agent
   run a wrapper that exports it from `security find-generic-password -w`.
   Store it with `security add-generic-password -w "$(pbpaste)"`: the
   interactive `-w` prompt silently truncates input to 128 characters,
   shorter than an OpenAI project key.
3. In ChatGPT: Plugins → + → Add custom MCP server → Connection: Tunnel,
   pick the tunnel, Authentication: none.

It works only while the Mac is awake and both the app and
`tunnel-client` are running.

Two compatibility shims make the handshake work with ChatGPT's client.
It probes with `server/discover` and an `MCP-Protocol-Version` newer
than the SDK knows; the server drops unknown version headers so the
probe gets "method not found" and the client falls back to
`initialize`. Its `initialize` sends nested objects in
`capabilities.experimental`, which swift-sdk 0.12.x cannot decode; the
server strips that field before the SDK sees it.

Each request is logged as one line (path, JSON-RPC method and id,
protocol version, HTTP status, never arguments or results) to
`/tmp/meeting-transcriber-mcp.log`.

## Limits and non-goals

- **Stateless transport.** No server-initiated notifications, no SSE,
  no session resumption. Each tool call is one round-trip.
- **No auth.** The localhost-only binding is the only fence. Don't
  open the port in a firewall or expose it through a public tunnel
  (ngrok and the like) without adding a bearer token first. The OpenAI
  tunnel above is different: only your OpenAI organization can use it,
  and it should point at `/mcp-readonly`.
- **Fixed port.** If `47823` is already taken by another process, the
  listener fails silently and the rest of the app keeps working —
  check `Console.app` for an `MCP: NWListener init failed` line.
