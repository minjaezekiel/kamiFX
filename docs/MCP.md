# The MCP server

`mcp/kamifx_mcp.py` lets an AI assistant (or you, from a terminal) inspect the
EA, analyse its results, change its risk settings, compile it and run backtests.

Pure Python standard library — no `pip install` anything.

## How it talks to the EA

MetaTrader runs inside Wine; the MCP server runs natively on macOS. They meet in
the terminal's `MQL5/Files/kamifx/` folder, which is a normal macOS directory:

| File | Written by | Purpose |
|---|---|---|
| `state.json` | EA, every 5s | account, risk gates, per-symbol engine state, positions |
| `trades.csv` | EA, on each close | the ledger the analytics read |
| `events.log` | EA | opens, rejections and the reason for each |
| `account_fit.csv` | fit scan | per-symbol affordability table |
| `command.ini` | MCP server | a command for the EA |
| `ack.json` | EA | the result of that command |

Commands go out as `key=value` lines rather than JSON on purpose: MQL5 has no
JSON parser worth trusting, and a malformed command must never be able to wedge
a live EA.

## Registering it with Claude Code

```bash
claude mcp add kamifx -- python3 /path/to/kamiFX/mcp/kamifx_mcp.py
```

Or add it to `~/.claude/settings.json`:

```json
{
  "mcpServers": {
    "kamifx": {
      "command": "python3",
      "args": ["/path/to/kamiFX/mcp/kamifx_mcp.py"]
    }
  }
}
```

Override the paths with environment variables if your install differs:
`KAMIFX_MT5_ROOT`, `WINEPREFIX`, `WINE_BIN`.

## Using it without an assistant

Every tool is callable straight from the shell, which is also how to debug it:

```bash
cd /path/to/kamiFX
python3 mcp/kamifx_mcp.py --selftest                 # health check
python3 mcp/kamifx_mcp.py --call kamifx_status '{}'
python3 mcp/kamifx_mcp.py --call kamifx_performance '{}'
python3 mcp/kamifx_mcp.py --call kamifx_control '{"action":"pause"}'
python3 mcp/kamifx_mcp.py --call kamifx_fit_scan '{"equity":50,"risk_pct":2}'
```

## The tools

| Tool | What it does |
|---|---|
| `kamifx_paths` | Health check: where it is looking, which bridge files exist and how fresh, whether the EA is compiled. **Start here when something is not responding.** |
| `kamifx_status` | Live snapshot: account, risk gates and why they are open or closed, per-symbol engine state, spike statistics, structure bias, open positions. |
| `kamifx_performance` | Win rate, profit factor, expectancy, drawdown, loss streaks, broken down by engine, symbol, setup-quality bucket and day. |
| `kamifx_control` | `ping`, `pause`, `resume`, `close_all`, `set_risk`, `reset_halt`, `rebuild_stats`, `enable_symbol`, `disable_symbol`. Waits for the EA's acknowledgement. |
| `kamifx_events` | Tail the event log, including every rejected signal and its reason. |
| `kamifx_fit_scan` | Run the affordability scan against the live symbol list. **Run this first for any new account size.** |
| `kamifx_account_fit` | Show the last scan's table. |
| `kamifx_backtest` | Run the Strategy Tester head-lessly and parse the report. |
| `kamifx_compile` | Compile with MetaEditor, return errors and warnings. |
| `kamifx_deploy` | Copy sources from the project into the MT5 data folder. |
| `kamifx_terminal_log` | Tail the terminal log: connection, broker rejections. |
| `kamifx_tester_log` | Tail the tester log, for a backtest that produced no report. |

## Which tools need MetaTrader closed

`kamifx_backtest` and `kamifx_fit_scan` take over the terminal — they launch it
themselves with a generated config and stop it afterwards. They refuse to run
if a terminal is already open, rather than fighting it for the data folder.

Everything else reads files or talks to the running EA, so they want MT5 **open**.

## A note on MetaTrader's own MCP server

Build 6410 ships its own MCP server, enabled in `config/assistant.ini`:

```
[MCP.MetaTrader]
Enable=1
Endpoint=http://127.0.0.1:22346/mcp
```

It only listens while the terminal is running, and it answers `401 Unauthorized`
to the key stored in that file, because the stored value is encrypted — the
usable token has to be copied out of the terminal's own interface. If you want
it, find the token in MT5 and register the endpoint as a second MCP server.

It is complementary, not a replacement: it exposes MetaTrader generically
(symbols, quotes, orders), while this server exposes *the EA* — its risk gates,
its rejection reasons, its per-engine performance and its controls.
