#!/usr/bin/env python3
"""
KamiFX MCP server - control and analysis bridge for the KamiFX Synthetics EA.

Zero third-party dependencies: speaks MCP (JSON-RPC 2.0) over stdio using only
the Python standard library, so it runs on any machine with python3.

It talks to the EA through files in the terminal's MQL5/Files/kamifx folder:
  state.json       written by the EA   - live account, risk and engine state
  trades.csv       written by the EA   - every closing deal
  events.log       written by the EA   - human readable event trail
  account_fit.csv  written by the scan - per-symbol affordability table
  command.ini      written by US       - a command for the EA
  ack.json         written by the EA   - the result of that command
"""

import csv
import io
import json
import os
import shutil
import statistics
import subprocess
import sys
import time
import uuid
from datetime import datetime
from pathlib import Path

SERVER_NAME = "kamifx"
SERVER_VERSION = "1.0.0"
PROTOCOL_VERSION = "2024-11-05"

# ---------------------------------------------------------------- paths ----

DEFAULT_WINEPREFIX = Path.home() / "Library/Application Support/net.metaquotes.wine.metatrader5"
DEFAULT_MT5_ROOT = DEFAULT_WINEPREFIX / "drive_c/Program Files/MetaTrader 5"
DEFAULT_WINE = Path("/Applications/MetaTrader 5.app/Contents/SharedSupport/wine/bin/wine")


def mt5_root() -> Path:
    return Path(os.environ.get("KAMIFX_MT5_ROOT", str(DEFAULT_MT5_ROOT)))


def wine_prefix() -> Path:
    return Path(os.environ.get("WINEPREFIX", str(DEFAULT_WINEPREFIX)))


def wine_bin() -> Path:
    return Path(os.environ.get("WINE_BIN", str(DEFAULT_WINE)))


def bridge_dir() -> Path:
    return mt5_root() / "MQL5" / "Files" / "kamifx"


def tester_bridge_dirs() -> list:
    """The Strategy Tester writes to its agents' own Files folders."""
    out = []
    tester = mt5_root() / "Tester"
    if tester.is_dir():
        for agent in sorted(tester.glob("Agent-*")):
            d = agent / "MQL5" / "Files" / "kamifx"
            if d.is_dir():
                out.append(d)
    return out


# ------------------------------------------------------------- helpers ----

class ToolError(Exception):
    pass


def read_text(path: Path, limit: int = None) -> str:
    if not path.is_file():
        raise ToolError(
            f"{path.name} not found at {path}.\n"
            "The EA writes it only while it is attached to a chart with "
            "EnableBridge = true. Start MT5, attach KamiFX_Synthetics, and retry."
        )
    data = path.read_bytes()
    for enc in ("utf-8", "utf-16-le", "latin-1"):
        try:
            text = data.decode(enc)
            break
        except UnicodeDecodeError:
            continue
    else:
        text = data.decode("utf-8", "replace")
    text = text.lstrip("\ufeff")
    if limit and len(text) > limit:
        text = text[-limit:]
    return text


def load_state() -> dict:
    raw = read_text(bridge_dir() / "state.json")
    try:
        return json.loads(raw)
    except json.JSONDecodeError as exc:
        raise ToolError(f"state.json is not valid JSON ({exc}). "
                        "It may have been read mid-write; retry in a second.")


def state_age_seconds(state: dict) -> float:
    try:
        t = datetime.strptime(state["time"], "%Y.%m.%d %H:%M:%S")
    except Exception:
        return -1.0
    # the EA stamps in broker server time; compare against the file mtime instead
    p = bridge_dir() / "state.json"
    return max(0.0, time.time() - p.stat().st_mtime) if p.is_file() else -1.0


def fmt_money(v, cur="USD") -> str:
    return f"{v:,.2f} {cur}"


def load_trades(include_tester: bool = False) -> list:
    paths = [bridge_dir() / "trades.csv"]
    if include_tester:
        paths += [d / "trades.csv" for d in tester_bridge_dirs()]
    rows = []
    for p in paths:
        if not p.is_file():
            continue
        text = read_text(p)
        for row in csv.DictReader(io.StringIO(text)):
            try:
                row["profit"] = float(row.get("profit") or 0)
                row["commission"] = float(row.get("commission") or 0)
                row["swap"] = float(row.get("swap") or 0)
                row["volume"] = float(row.get("volume") or 0)
                row["balance"] = float(row.get("balance") or 0)
            except ValueError:
                continue
            row["net"] = row["profit"] + row["commission"] + row["swap"]
            row["source"] = "tester" if "Agent-" in str(p) else "live"
            rows.append(row)
    return rows


def engine_of(tag: str) -> str:
    # comments look like  KFX|SMC|Q72
    parts = (tag or "").split("|")
    return parts[1] if len(parts) > 1 and parts[1] else "unknown"


def quality_of(tag: str):
    for part in (tag or "").split("|"):
        if part.startswith("Q"):
            try:
                return float(part[1:])
            except ValueError:
                return None
    return None


def summarise(rows: list) -> dict:
    if not rows:
        return {}
    nets = [r["net"] for r in rows]
    wins = [n for n in nets if n > 0]
    losses = [n for n in nets if n < 0]
    gross_win = sum(wins)
    gross_loss = -sum(losses)
    out = {
        "trades": len(rows),
        "wins": len(wins),
        "losses": len(losses),
        "win_rate_pct": 100.0 * len(wins) / len(rows),
        "net_profit": sum(nets),
        "gross_profit": gross_win,
        "gross_loss": gross_loss,
        "profit_factor": (gross_win / gross_loss) if gross_loss > 0 else float("inf"),
        "expectancy": sum(nets) / len(rows),
        "avg_win": statistics.mean(wins) if wins else 0.0,
        "avg_loss": statistics.mean(losses) if losses else 0.0,
        "largest_win": max(nets),
        "largest_loss": min(nets),
    }
    if out["avg_loss"]:
        out["payoff_ratio"] = abs(out["avg_win"] / out["avg_loss"])
    else:
        out["payoff_ratio"] = float("inf") if wins else 0.0

    # equity curve stats off the recorded balance column
    bal = [r["balance"] for r in rows if r["balance"]]
    if bal:
        peak, maxdd, maxdd_pct = bal[0], 0.0, 0.0
        for b in bal:
            peak = max(peak, b)
            dd = peak - b
            maxdd = max(maxdd, dd)
            if peak > 0:
                maxdd_pct = max(maxdd_pct, 100.0 * dd / peak)
        out["max_drawdown"] = maxdd
        out["max_drawdown_pct"] = maxdd_pct

    # longest losing streak
    streak = worst = 0
    for n in nets:
        if n < 0:
            streak += 1
            worst = max(worst, streak)
        else:
            streak = 0
    out["longest_loss_streak"] = worst
    return out


def render_summary(title: str, s: dict) -> str:
    if not s:
        return f"{title}: no closed trades recorded yet."
    pf = s["profit_factor"]
    pf_s = "inf" if pf == float("inf") else f"{pf:.2f}"
    po = s["payoff_ratio"]
    po_s = "inf" if po == float("inf") else f"{po:.2f}"
    lines = [
        f"{title}",
        f"  trades            {s['trades']}  ({s['wins']}W / {s['losses']}L, "
        f"{s['win_rate_pct']:.1f}% win rate)",
        f"  net profit        {s['net_profit']:+,.2f}",
        f"  profit factor     {pf_s}",
        f"  expectancy/trade  {s['expectancy']:+,.4f}",
        f"  avg win / loss    {s['avg_win']:+,.2f} / {s['avg_loss']:+,.2f}  (payoff {po_s})",
        f"  best / worst      {s['largest_win']:+,.2f} / {s['largest_loss']:+,.2f}",
        f"  longest loss run  {s['longest_loss_streak']}",
    ]
    if "max_drawdown" in s:
        lines.append(f"  max drawdown      {s['max_drawdown']:,.2f} "
                     f"({s['max_drawdown_pct']:.1f}%)")
    return "\n".join(lines)


def send_command(cmd: str, args: dict = None, wait: float = 12.0) -> str:
    bd = bridge_dir()
    if not bd.is_dir():
        raise ToolError(
            f"bridge folder not found at {bd}.\n"
            "Attach the EA once with EnableBridge = true so it creates the folder."
        )
    cid = uuid.uuid4().hex[:12]
    ack = bd / "ack.json"
    if ack.is_file():
        try:
            ack.unlink()
        except OSError:
            pass

    lines = [f"id={cid}", f"cmd={cmd}"]
    for k, v in (args or {}).items():
        if v is None:
            continue
        lines.append(f"{k}={v}")
    tmp = bd / "command.ini.tmp"
    tmp.write_text("\n".join(lines) + "\n", encoding="ascii", errors="replace")
    tmp.replace(bd / "command.ini")

    deadline = time.time() + wait
    while time.time() < deadline:
        if ack.is_file():
            try:
                data = json.loads(read_text(ack))
            except Exception:
                time.sleep(0.3)
                continue
            if data.get("id") == cid:
                status = "OK" if data.get("ok") else "FAILED"
                return f"{status}: {data.get('message', '')}"
        time.sleep(0.3)

    pending = (bd / "command.ini").is_file()
    raise ToolError(
        f"no acknowledgement within {wait:.0f}s.\n"
        + ("The command file is still sitting unread, so the EA is not running "
           "or its timer is stopped. Check that MT5 is open and the EA is attached "
           "with a smiling face on the chart."
           if pending else
           "The EA consumed the command but did not reply in time; check the "
           "Experts log in MT5.")
    )


# --------------------------------------------------------------- tools ----

def tool_status(args):
    state = load_state()
    age = state_age_seconds(state)
    acc = state.get("account", {})
    risk = state.get("risk", {})
    ses = state.get("session", {})
    cur = acc.get("currency", "USD")

    out = [f"KamiFX EA {state.get('version')} - state written {age:.0f}s ago"]
    if age > 60:
        out.append("  WARNING: state is stale. The EA may be stopped or the "
                   "terminal disconnected.")
    out.append("")
    out.append(f"Account {acc.get('login')} on {acc.get('server')} "
               f"(1:{acc.get('leverage')})")
    out.append(f"  balance {fmt_money(acc.get('balance', 0), cur)}   "
               f"equity {fmt_money(acc.get('equity', 0), cur)}   "
               f"free margin {fmt_money(acc.get('margin_free', 0), cur)}")
    out.append("")
    out.append("Risk")
    out.append(f"  per trade {risk.get('risk_per_trade_pct', 0):.2f}%   "
               f"open {risk.get('open_risk_pct', 0):.2f}%   "
               f"today {risk.get('daily_pnl_pct', 0):+.2f}%   "
               f"drawdown {risk.get('drawdown_pct', 0):.2f}%")
    gate = "OPEN" if risk.get("can_trade") else "CLOSED"
    out.append(f"  gate {gate}" + (f" - {risk['gate_reason']}"
                                   if risk.get("gate_reason") else ""))
    if risk.get("halted"):
        out.append(f"  HALTED: {risk.get('halt_reason')} "
                   "(clear it with kamifx_control reset_halt)")
    if not ses.get("trading_enabled", True):
        out.append(f"  PAUSED: {ses.get('pause_reason')}")
    out.append("")
    out.append(f"Session  realised {ses.get('realised_today', 0):+.2f}  "
               f"{ses.get('wins_today', 0)}W/{ses.get('losses_today', 0)}L  "
               f"signals {ses.get('signals', 0)}  trades {ses.get('trades', 0)}  "
               f"skipped symbols {ses.get('symbols_skipped', 0)}")
    out.append("")

    syms = state.get("symbols", [])
    out.append(f"Symbols ({len(syms)} armed)")
    for s in syms:
        head = (f"  {s.get('name'):<26} {s.get('engine'):<6}"
                f" minLot {s.get('min_lot')}  spread {s.get('spread_points')}pt"
                f"  pos {s.get('open_positions')}"
                f"  sig {s.get('signals')}/trd {s.get('trades')}")
        if not s.get("enabled", True):
            head += "  [DISABLED]"
        out.append(head)
        st = s.get("structure")
        if st:
            out.append(f"      structure bias {st.get('bias')}, "
                       f"{st.get('order_blocks')} live order blocks")
        sp = s.get("spike_stats")
        if sp:
            out.append(f"      spikes n={sp.get('count')} "
                       f"median size {sp.get('median_size')} "
                       f"every ~{sp.get('median_interval_bars')} bars, "
                       f"{sp.get('bars_since_spike')} bars since the last")
        if s.get("note"):
            out.append(f"      {s['note']}")

    pos = state.get("positions", [])
    out.append("")
    out.append(f"Open positions ({len(pos)})")
    for p in pos:
        out.append(f"  #{p.get('ticket')} {p.get('type')} {p.get('volume')} "
                   f"{p.get('symbol')} @ {p.get('open')} "
                   f"SL {p.get('sl')} TP {p.get('tp')} "
                   f"-> {p.get('profit'):+.2f} {cur}")
    if not pos:
        out.append("  none")
    return "\n".join(out)


def tool_performance(args):
    rows = load_trades(include_tester=bool(args.get("include_tester")))
    symbol = args.get("symbol")
    since = args.get("since")
    if symbol:
        rows = [r for r in rows if r.get("symbol") == symbol]
    if since:
        rows = [r for r in rows if (r.get("time") or "") >= since]
    if not rows:
        return ("No closed trades recorded yet in trades.csv.\n"
                "The ledger fills as the EA closes positions. For historical "
                "results, run a backtest with kamifx_backtest instead.")

    out = [render_summary(f"Overall ({len(rows)} closing deals)", summarise(rows)), ""]

    by_engine = {}
    for r in rows:
        by_engine.setdefault(engine_of(r.get("tag", "")), []).append(r)
    if len(by_engine) > 1 or "unknown" not in by_engine:
        out.append("By engine")
        for eng, rr in sorted(by_engine.items(),
                              key=lambda kv: -sum(x["net"] for x in kv[1])):
            s = summarise(rr)
            pf = s["profit_factor"]
            out.append(f"  {eng:<8} {s['trades']:>4} trades  "
                       f"{s['win_rate_pct']:>5.1f}% win  "
                       f"net {s['net_profit']:+9.2f}  "
                       f"PF {'inf' if pf == float('inf') else f'{pf:.2f}'}")
        out.append("")

    by_symbol = {}
    for r in rows:
        by_symbol.setdefault(r.get("symbol", "?"), []).append(r)
    out.append("By symbol")
    for sym, rr in sorted(by_symbol.items(),
                          key=lambda kv: -sum(x["net"] for x in kv[1])):
        s = summarise(rr)
        pf = s["profit_factor"]
        out.append(f"  {sym:<28} {s['trades']:>4} trades  "
                   f"{s['win_rate_pct']:>5.1f}% win  "
                   f"net {s['net_profit']:+9.2f}  "
                   f"PF {'inf' if pf == float('inf') else f'{pf:.2f}'}")

    # does the quality score actually predict anything?
    buckets = {}
    for r in rows:
        q = quality_of(r.get("tag", ""))
        if q is None:
            continue
        key = f"{int(q // 10) * 10}-{int(q // 10) * 10 + 9}"
        buckets.setdefault(key, []).append(r)
    if len(buckets) > 1:
        out.append("")
        out.append("By setup quality score (does the score earn its keep?)")
        for key in sorted(buckets):
            s = summarise(buckets[key])
            out.append(f"  Q{key:<7} {s['trades']:>4} trades  "
                       f"{s['win_rate_pct']:>5.1f}% win  "
                       f"expectancy {s['expectancy']:+.4f}")

    by_day = {}
    for r in rows:
        day = (r.get("time") or "")[:10]
        by_day.setdefault(day, []).append(r)
    if len(by_day) > 1:
        wins = sum(1 for d, rr in by_day.items() if sum(x["net"] for x in rr) > 0)
        out.append("")
        out.append(f"Daily: {len(by_day)} trading days, {wins} green "
                   f"({100.0 * wins / len(by_day):.0f}% of days)")
        for day in sorted(by_day)[-14:]:
            rr = by_day[day]
            out.append(f"  {day}  {sum(x['net'] for x in rr):+9.2f}  "
                       f"({len(rr)} deals)")
    return "\n".join(out)


def tool_control(args):
    action = (args.get("action") or "").strip().lower()
    allowed = {"ping", "pause", "resume", "close_all", "set_risk",
               "reset_halt", "rebuild_stats", "status",
               "enable_symbol", "disable_symbol"}
    if action not in allowed:
        raise ToolError(f"unknown action '{action}'. Allowed: {', '.join(sorted(allowed))}")

    extra = {}
    for key in ("symbol", "reason", "risk_pct", "max_daily_loss_pct",
                "max_dd_pct", "max_total_risk_pct"):
        if args.get(key) is not None:
            extra[key] = args[key]

    if action in ("enable_symbol", "disable_symbol") and not extra.get("symbol"):
        raise ToolError(f"{action} needs a symbol")
    if action == "set_risk" and extra.get("risk_pct") is None:
        raise ToolError("set_risk needs risk_pct")

    return send_command(action, extra)


def tool_events(args):
    lines = int(args.get("lines") or 40)
    text = read_text(bridge_dir() / "events.log", limit=400_000)
    tail = text.rstrip("\n").split("\n")[-lines:]
    return "\n".join(tail) if tail else "(events.log is empty)"


def tool_account_fit(args):
    path = bridge_dir() / "account_fit.csv"
    if not path.is_file():
        raise ToolError(
            "account_fit.csv not found. Run the KamiFX_AccountFitScan script in "
            "MT5 first (Navigator > Scripts > KamiFX > KamiFX_AccountFitScan), "
            "setting Equity to your real starting balance."
        )
    rows = list(csv.DictReader(io.StringIO(read_text(path))))
    only_fit = bool(args.get("only_affordable", True))

    def flag(r, key, legacy="affordable"):
        return (r.get(key) or r.get(legacy) or "no") == "YES"

    fits = [r for r in rows if flag(r, "tradeable")]
    lot_only = [r for r in rows if flag(r, "lot_ok") and not flag(r, "spread_ok")]

    out = [f"{len(fits)} of {len(rows)} scanned symbols are tradeable: the minimum "
           f"lot fits the risk cap AND the spread is a sane share of the stop."]
    if lot_only:
        out.append(f"{len(lot_only)} more clear the lot test but are rejected on "
                   f"spread - small lots and fat spreads tend to go together.")
    out.append("")
    out.append(f"{'symbol':<30}{'engine':<7}{'min lot':>9}{'min risk %':>12}"
               f"{'spread/stop':>13}{'needs equity':>14}")
    show = fits if only_fit else rows
    show = sorted(show, key=lambda r: float(r.get("min_risk_pct") or 1e9))
    for r in show[: int(args.get("limit") or 40)]:
        sp = r.get("spread_pct_of_stop")
        sp_s = f"{float(sp):>12.1f}%" if sp else f"{'n/a':>13}"
        out.append(f"{r['symbol'][:29]:<30}{r.get('engine', ''):<7}"
                   f"{float(r.get('min_lot') or 0):>9g}"
                   f"{float(r.get('min_risk_pct') or 0):>11.2f}%"
                   f"{sp_s}"
                   f"{float(r.get('required_equity_for_risk_cap') or 0):>14.2f}")
    if lot_only and not only_fit is False:
        out.append("")
        out.append("Rejected on spread alone (consider a higher entry timeframe, "
                   "where each bar moves further relative to the same spread):")
        for r in sorted(lot_only, key=lambda r: float(r.get("spread_pct_of_stop") or 1e9))[:10]:
            out.append(f"  {r['symbol'][:29]:<30}spread is "
                       f"{float(r.get('spread_pct_of_stop') or 0):.1f}% of a "
                       f"{float(r.get('stop_points') or 0):.0f} point stop")
    if not fits:
        out.append("")
        out.append("Nothing is tradeable at this account size. The broker's minimum "
                   "lot and the spread, not the strategy, are the binding "
                   "constraints - fund the account further rather than raising risk.")
    return "\n".join(out)


def tool_capital_plan(args):
    """
    For each symbol, the cheapest timeframe at which spread is an acceptable
    share of the stop, and the capital that timeframe then demands.

    This is the question that actually decides whether a small account can
    trade a synthetic index. Two constraints pull against each other:
    a higher timeframe widens the stop, which cuts the spread's share of each
    trade - but a wider stop costs more per minimum lot, raising the capital
    floor. Both have to be satisfied at once.
    """
    import math
    path = bridge_dir() / "account_fit.csv"
    if not path.is_file():
        raise ToolError("account_fit.csv not found - run kamifx_fit_scan first")

    cost_cap = float(args.get("max_cost_r", 0.01)) * 100.0
    risk = float(args.get("risk_pct", 2.0))
    equity = args.get("equity")

    tfs = [("M15", 15), ("M30", 30), ("H1", 60), ("H2", 120),
           ("H4", 240), ("H8", 480), ("D1", 1440)]

    rows = list(csv.DictReader(io.StringIO(read_text(path))))
    plan = []
    for r in rows:
        try:
            sp = float(r.get("spread_pct_of_stop") or 0)
            stop15 = float(r.get("stop_points") or 0)
            vpp = float(r.get("value_per_point_per_lot") or 0)
            lot = float(r.get("min_lot") or 0)
        except ValueError:
            continue
        if sp <= 0 or stop15 <= 0 or vpp <= 0 or lot <= 0:
            continue
        for name, mins in tfs:
            cost = sp / math.sqrt(mins / 15.0)
            if cost <= cost_cap:
                stop = stop15 * math.sqrt(mins / 15.0)
                need = lot * stop * vpp * 100.0 / risk
                plan.append((need, r["symbol"], r.get("engine", ""), name, cost))
                break

    if not plan:
        return (f"No symbol reaches a spread cost of {cost_cap:.1f}% of R even on "
                "the daily timeframe. Lower max_cost_r or accept the drag.")

    out = [f"Cheapest economically viable timeframe per symbol",
           f"(spread <= {cost_cap:.1f}% of the stop, position sized at {risk}% risk)",
           ""]
    out.append(f"{'symbol':<30}{'engine':<7}{'timeframe':>10}{'cost':>8}"
               f"{'min capital':>13}")
    out.append("-" * 68)
    for need, sym, eng, tf, cost in sorted(plan):
        mark = ""
        if equity is not None:
            mark = "  <= affordable" if need <= float(equity) else ""
        out.append(f"{sym[:29]:<30}{eng:<7}{tf:>10}{cost:>7.2f}%{need:>12.0f}${mark}")

    if equity is not None:
        ok = [p for p in plan if p[0] <= float(equity)]
        out.append("")
        out.append(f"On ${float(equity):.0f}: {len(ok)} of {len(plan)} symbols are "
                   f"both affordable and economic.")
        for need, sym, eng, tf, cost in sorted(ok):
            out.append(f"  {sym} on {tf} using the {eng} engine "
                       f"({cost:.2f}% cost, needs ${need:.0f})")
    out.append("")
    out.append("Raising the timeframe cuts spread cost but widens the stop, and a "
               "wider stop costs more per minimum lot. That tension, not strategy "
               "quality, sets the capital floor for these instruments.")
    return "\n".join(out)


def tool_terminal_log(args):
    logdir = mt5_root() / "logs"
    if not logdir.is_dir():
        raise ToolError(f"no logs folder at {logdir}")
    logs = sorted(logdir.glob("*.log"))
    if not logs:
        raise ToolError("no terminal logs found")
    path = logs[-1]
    lines = int(args.get("lines") or 60)
    text = read_text(path, limit=2_000_000)
    rows = text.rstrip("\n").split("\n")
    needle = args.get("filter")
    if needle:
        rows = [r for r in rows if needle.lower() in r.lower()]
    shown = rows[-lines:]
    return (f"--- {path.name} (last {len(shown)} of {len(rows)} lines) ---\n"
            + "\n".join(shown))


def tool_compile(args):
    script = Path(__file__).resolve().parent.parent / "tools" / "compile.sh"
    if not script.is_file():
        raise ToolError(f"compile.sh not found at {script}")
    try:
        proc = subprocess.run([str(script)], capture_output=True, text=True,
                              timeout=600)
    except subprocess.TimeoutExpired:
        raise ToolError("compile timed out after 10 minutes")
    out = (proc.stdout or "") + (proc.stderr or "")
    verdict = "SUCCESS" if proc.returncode == 0 else "FAILED"
    return f"Compile {verdict} (exit {proc.returncode})\n\n{out.strip()}"


def tool_deploy(args):
    script = Path(__file__).resolve().parent.parent / "tools" / "deploy.sh"
    if not script.is_file():
        raise ToolError(f"deploy.sh not found at {script}")
    proc = subprocess.run([str(script)], capture_output=True, text=True, timeout=120)
    return ((proc.stdout or "") + (proc.stderr or "")).strip() or "deployed"


def _set_value(v):
    if isinstance(v, bool):
        return "true" if v else "false"
    return v


def tool_backtest(args):
    """Drive the Strategy Tester headlessly via a generated terminal config."""
    symbol = args.get("symbol")
    if not symbol:
        raise ToolError("backtest needs a symbol, e.g. 'Volatility 75 Index'")
    from_date = args.get("from_date") or "2025.01.01"
    to_date = args.get("to_date") or datetime.now().strftime("%Y.%m.%d")
    period = args.get("period") or "M1"
    model = str(args.get("model", 1))        # 0 every tick, 1 1-minute OHLC, 2 open prices
    deposit = str(args.get("deposit", 20))
    leverage = str(args.get("leverage", 500))
    optimize = str(args.get("optimization", 0))

    root = mt5_root()
    term = root / "terminal64.exe"
    if not term.is_file():
        raise ToolError(f"terminal64.exe not found at {term}")
    if not wine_bin().is_file():
        raise ToolError(f"wine not found at {wine_bin()}")

    # refuse to fight a running terminal for the same data folder
    try:
        running = subprocess.run(["pgrep", "-f", "terminal64.exe"],
                                 capture_output=True, text=True).stdout.strip()
    except Exception:
        running = ""
    if running and not args.get("force"):
        raise ToolError(
            "MetaTrader 5 is already running. The tester needs exclusive use of "
            "the data folder when driven from the command line. Close MT5 and "
            "retry, or pass force=true to try anyway."
        )

    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    name = f"kamifx-{symbol.replace(' ', '')}-{period}-{stamp}"
    # A Report path containing spaces is mangled; a bare name lands in the
    # terminal's own data folder, which is space-free enough to find afterwards.
    report_win = name
    report_host = root / f"{name}.htm"

    expert_name = args.get("expert") or "KamiFX_Synthetics.ex5"
    expert = f"KamiFX\\{expert_name}"
    if not (root / "MQL5" / "Experts" / "KamiFX" / expert_name).is_file():
        raise ToolError(f"{expert_name} is not compiled yet - run kamifx_compile first")

    cfg = [
        "[Tester]",
        f"Expert={expert}",
        f"Symbol={symbol}",
        f"Period={period}",
        f"Model={model}",
        f"FromDate={from_date}",
        f"ToDate={to_date}",
        f"Deposit={deposit}",
        f"Leverage=1:{leverage}",
        f"Optimization={optimize}",
        "ExecutionMode=0",
        f"Report={report_win}",
        "ReplaceReport=1",
        "ShutdownTerminal=1",
        "Visual=0",
    ]
    # MetaTrader remembers the last inputs used for an expert and silently
    # reapplies them, so a backtest is only reproducible if we hand it an
    # explicit parameter file every time.
    setfile = args.get("set_file")
    params = args.get("params") or {}
    if not setfile:
        setfile = f"{name}.set"
        lines = [f"{k}={_set_value(v)}" for k, v in params.items()]
        if not lines:
            lines = ["; defaults as compiled"]
        set_host = root / "MQL5" / "Profiles" / "Tester" / setfile
        set_host.parent.mkdir(parents=True, exist_ok=True)
        set_host.write_text("\n".join(lines) + "\n", encoding="utf-8")
    cfg.append(f"ExpertParameters={setfile}")

    # MetaTrader re-splits its own command line on spaces, so a /config: path
    # that contains spaces is truncated ("cannot load config"). Keep the ini in
    # a space-free folder at the root of the Wine drive.
    cfg_dir = wine_prefix() / "drive_c" / "kamifx"
    cfg_dir.mkdir(parents=True, exist_ok=True)
    cfg_host = cfg_dir / f"{name}.ini"
    cfg_host.write_text("\n".join(cfg) + "\n", encoding="utf-16")
    cfg_win = f"C:\\kamifx\\{name}.ini"

    env = dict(os.environ)
    env["WINEPREFIX"] = str(wine_prefix())
    env.setdefault("WINEDEBUG", "-all")

    timeout = int(args.get("timeout_seconds") or 1800)
    started = time.time()
    try:
        subprocess.run([str(wine_bin()), str(term), "/portable",
                        f"/config:{cfg_win}"],
                       cwd=str(root), env=env, capture_output=True,
                       text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return (f"Backtest still running after {timeout}s and was stopped.\n"
                f"Config: {cfg_host}\n"
                "Long ranges on tick-level models can take hours; try a shorter "
                "window, Model=1, or raise timeout_seconds.")
    elapsed = time.time() - started

    out = [f"Backtest finished in {elapsed:.0f}s",
           f"  symbol {symbol}  period {period}  {from_date} -> {to_date}",
           f"  deposit {deposit}  model {model}  expert {expert_name}"]
    if params:
        out.append("  overrides: " + ", ".join(f"{k}={v}" for k, v in params.items()))

    if not report_host.is_file() and (root / f"{name}.html").is_file():
        report_host = root / f"{name}.html"
    if report_host.is_file():
        out.append(f"  report: {report_host}")
        out.append("")
        out.append(_summarise_report(report_host))
    else:
        out.append("")
        out.append("No HTML report was produced. Common causes: the symbol name "
                   "is not exactly as the broker spells it, there is no history "
                   "for that range, or the terminal needed a login. Check the "
                   "tester log with kamifx_tester_log.")
    return "\n".join(out)


def _summarise_report(path: Path) -> str:
    """Pull the headline figures out of the tester's HTML report."""
    import html
    import re
    text = read_text(path, limit=4_000_000)
    plain = re.sub(r"<[^>]+>", "\t", text)
    plain = html.unescape(plain)
    cells = [c.strip() for c in plain.split("\t")]
    cells = [c for c in cells if c]

    wanted = ["Total Net Profit", "Gross Profit", "Gross Loss", "Profit Factor",
              "Expected Payoff", "Recovery Factor", "Sharpe Ratio",
              "Balance Drawdown Maximal", "Equity Drawdown Maximal",
              "Total Trades", "Short Trades (won %)", "Long Trades (won %)",
              "Profit Trades (% of total)", "Loss Trades (% of total)",
              "Largest profit trade", "Largest loss trade",
              "Maximum consecutive losses ($)", "Maximal consecutive loss (count)"]
    found = {}
    for i, c in enumerate(cells):
        key = c.rstrip(":")
        if key in wanted and i + 1 < len(cells):
            found.setdefault(key, cells[i + 1])
    if not found:
        return "(could not parse the report; open it in a browser)"
    return "Report highlights\n" + "\n".join(
        f"  {k:<34} {v}" for k, v in found.items())


def _launch_live(expert_name: str, symbol: str, period: str,
                 set_lines: str, marker: Path, timeout: int,
                 extra_startup: dict = None) -> str:
    """
    Start the terminal with a [StartUp] section so it attaches an EA to a live
    chart with no clicking, wait for the EA to drop a marker file, then stop it.

    The Strategy Tester cannot do this: it only models the chart symbol, so any
    EA that reads the whole symbol list has to run against a live connection.
    """
    root = mt5_root()
    term = root / "terminal64.exe"
    if not term.is_file():
        raise ToolError(f"terminal64.exe not found at {term}")
    if not (root / "MQL5" / "Experts" / "KamiFX" / expert_name).is_file():
        raise ToolError(f"{expert_name} is not compiled - run kamifx_compile first")

    running = subprocess.run(["pgrep", "-f", "terminal64.exe"],
                             capture_output=True, text=True).stdout.strip()
    if running:
        raise ToolError("MetaTrader 5 is already running. Close it first - this "
                        "takes over the terminal to run the EA unattended.")

    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    name = f"kamifx-live-{stamp}"

    set_rel = f"{name}.set"
    # a LIVE chart reads its inputs from MQL5/Presets (the tester uses
    # MQL5/Profiles/Tester instead)
    set_host = root / "MQL5" / "Presets" / set_rel
    set_host.parent.mkdir(parents=True, exist_ok=True)
    set_host.write_text(set_lines, encoding="utf-8")

    cfg = ["[Experts]", "Enabled=1", "AllowDllImport=0", "Account=0",
           "Profile=0", "Chart=0", "",
           "[StartUp]",
           f"Expert=KamiFX\\{expert_name}",
           f"ExpertParameters={set_rel}",
           f"Symbol={symbol}",
           f"Period={period}"]
    for k, v in (extra_startup or {}).items():
        cfg.append(f"{k}={v}")

    cfg_dir = wine_prefix() / "drive_c" / "kamifx"
    cfg_dir.mkdir(parents=True, exist_ok=True)
    cfg_host = cfg_dir / f"{name}.ini"
    cfg_host.write_text("\n".join(cfg) + "\n", encoding="utf-16")

    if marker.is_file():
        try:
            marker.unlink()
        except OSError:
            pass

    env = dict(os.environ)
    env["WINEPREFIX"] = str(wine_prefix())
    env.setdefault("WINEDEBUG", "-all")

    proc = subprocess.Popen(
        [str(wine_bin()), str(term), "/portable", f"/config:C:\\kamifx\\{name}.ini"],
        cwd=str(root), env=env,
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    verdict = "timed out"
    deadline = time.time() + timeout
    try:
        while time.time() < deadline:
            if marker.is_file():
                time.sleep(1.5)       # let the EA finish flushing its files
                verdict = "finished"
                break
            if proc.poll() is not None:
                verdict = "terminal exited early"
                break
            time.sleep(2)
    finally:
        if proc.poll() is None:
            subprocess.run(["pkill", "-f", "terminal64.exe"],
                           capture_output=True)
            for _ in range(15):
                if proc.poll() is not None:
                    break
                time.sleep(1)
            if proc.poll() is None:
                subprocess.run(["pkill", "-9", "-f", "terminal64.exe"],
                               capture_output=True)
    return verdict


def tool_fit_scan(args):
    """Run the account-fit scan on a live chart, head-less, then report."""
    equity = args.get("equity", 20)
    risk = args.get("risk_pct", 2.0)
    stop_atr = args.get("stop_atr_mult", 1.5)
    timeout = int(args.get("timeout_seconds") or 900)

    set_lines = (
        f"InpEquity={equity}\n"
        f"InpRiskPct={risk}\n"
        f"InpStopAtrMult={stop_atr}\n"
        f"InpAtrTf={args.get('atr_tf', 15)}\n"
        f"InpAtrPeriod={args.get('atr_period', 14)}\n"
        f"InpOnlySynthetic={str(bool(args.get('only_synthetic', True))).lower()}\n"
        f"InpWatchlistOnly={str(bool(args.get('watchlist_only', False))).lower()}\n"
    )
    marker = bridge_dir() / "account_fit.done"
    verdict = _launch_live("KamiFX_FitScanEA.ex5",
                           args.get("symbol") or "Volatility 75 Index",
                           "M15", set_lines, marker, timeout)

    out = [f"Account-fit scan at ${equity} with a {risk}% risk cap "
           f"(stop = {stop_atr} x ATR) - launcher {verdict}", ""]
    if marker.is_file():
        try:
            out.append(read_text(marker).strip())
            out.append("")
        except ToolError:
            pass
    try:
        out.append(tool_account_fit({"only_affordable": args.get("only_affordable", True),
                                     "limit": args.get("limit", 40)}))
    except ToolError as exc:
        out.append(str(exc))
    return "\n".join(out)


def _scan_log_lines():
    """Pull the FitScan verdict lines out of the newest tester agent log."""
    root = mt5_root()
    logs = []
    for agent in (root / "Tester").glob("Agent-*"):
        logs += list((agent / "logs").glob("*.log"))
    if not logs:
        return []
    newest = max(logs, key=lambda p: p.stat().st_mtime)
    keep = []
    for line in read_text(newest, limit=4_000_000).split("\n"):
        if "FitScan:" not in line:
            continue
        msg = line.split("FitScan:", 1)[1].strip()
        if msg.startswith("over "):
            continue          # the long tail of unaffordable symbols
        keep.append(msg)
    return keep


def tool_tester_log(args):
    logdir = mt5_root() / "Tester" / "logs"
    if not logdir.is_dir():
        logdir = mt5_root() / "logs"
    logs = sorted(logdir.glob("*.log"))
    if not logs:
        raise ToolError(f"no tester logs under {logdir}")
    path = logs[-1]
    lines = int(args.get("lines") or 80)
    rows = read_text(path, limit=2_000_000).rstrip("\n").split("\n")
    return f"--- {path} ---\n" + "\n".join(rows[-lines:])


def tool_paths(args):
    bd = bridge_dir()
    out = [
        f"MT5 data folder : {mt5_root()}   {'(ok)' if mt5_root().is_dir() else '(MISSING)'}",
        f"Wine prefix     : {wine_prefix()} {'(ok)' if wine_prefix().is_dir() else '(MISSING)'}",
        f"Wine binary     : {wine_bin()}    {'(ok)' if wine_bin().is_file() else '(MISSING)'}",
        f"Bridge folder   : {bd}            {'(ok)' if bd.is_dir() else '(not created yet)'}",
        "",
        "Bridge files:",
    ]
    for f in ("state.json", "trades.csv", "events.log", "account_fit.csv",
              "command.ini", "ack.json"):
        p = bd / f
        if p.is_file():
            age = time.time() - p.stat().st_mtime
            out.append(f"  {f:<18} {p.stat().st_size:>9,} bytes, "
                       f"updated {age:.0f}s ago")
        else:
            out.append(f"  {f:<18} absent")
    ex5 = mt5_root() / "MQL5" / "Experts" / "KamiFX" / "KamiFX_Synthetics.ex5"
    out.append("")
    out.append(f"Compiled EA     : {'present' if ex5.is_file() else 'NOT COMPILED'}"
               f" ({ex5})")
    return "\n".join(out)


TOOLS = [
    {
        "name": "kamifx_status",
        "description": "Live snapshot of the KamiFX EA: account, risk gates, per-symbol "
                       "engine state, spike statistics, market structure bias and open "
                       "positions. Use this first to see what the EA is doing.",
        "inputSchema": {"type": "object", "properties": {}},
        "handler": tool_status,
    },
    {
        "name": "kamifx_performance",
        "description": "Analyse closed trades: win rate, profit factor, expectancy, "
                       "drawdown, loss streaks, and a breakdown by engine, by symbol, "
                       "by setup-quality bucket and by day. This is the tool for "
                       "judging whether the strategy is actually working.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "symbol": {"type": "string", "description": "Restrict to one symbol"},
                "since": {"type": "string",
                          "description": "Only deals on or after this date, as YYYY.MM.DD"},
                "include_tester": {"type": "boolean",
                                   "description": "Also fold in Strategy Tester ledgers"},
            },
        },
        "handler": tool_performance,
    },
    {
        "name": "kamifx_control",
        "description": "Send a command to the running EA and wait for its acknowledgement. "
                       "Actions: ping, status, pause, resume, close_all, set_risk, "
                       "reset_halt, rebuild_stats, enable_symbol, disable_symbol.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "action": {"type": "string", "description": "The command to send"},
                "symbol": {"type": "string",
                           "description": "For close_all / enable_symbol / disable_symbol"},
                "reason": {"type": "string", "description": "For pause"},
                "risk_pct": {"type": "number",
                             "description": "For set_risk: new risk per trade, 0-10"},
                "max_daily_loss_pct": {"type": "number"},
                "max_dd_pct": {"type": "number"},
                "max_total_risk_pct": {"type": "number"},
            },
            "required": ["action"],
        },
        "handler": tool_control,
    },
    {
        "name": "kamifx_events",
        "description": "Tail the EA's event log: opens, rejections with the reason they "
                       "were rejected, risk-gate trips and command results.",
        "inputSchema": {
            "type": "object",
            "properties": {"lines": {"type": "integer", "description": "Default 40"}},
        },
        "handler": tool_events,
    },
    {
        "name": "kamifx_account_fit",
        "description": "Which synthetic indices a given account size can actually trade "
                       "inside the risk cap, from the AccountFitScan results. On a small "
                       "account the broker's minimum lot, not the strategy, decides this.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "only_affordable": {"type": "boolean", "description": "Default true"},
                "limit": {"type": "integer", "description": "Rows to show, default 40"},
            },
        },
        "handler": tool_account_fit,
    },
    {
        "name": "kamifx_capital_plan",
        "description": "For each synthetic index, the cheapest timeframe where the "
                       "spread is an acceptable share of the stop, and the capital "
                       "that timeframe then requires. Answers 'what can I actually "
                       "trade economically at my balance'. Needs a fit scan first.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "equity": {"type": "number",
                           "description": "Your balance; marks what is affordable"},
                "risk_pct": {"type": "number", "description": "Risk cap, default 2"},
                "max_cost_r": {"type": "number",
                               "description": "Max spread as share of R, default 0.01"},
            },
        },
        "handler": tool_capital_plan,
    },
    {
        "name": "kamifx_backtest",
        "description": "Run the Strategy Tester headlessly over a date range and return "
                       "the report highlights. MetaTrader must be closed first.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "symbol": {"type": "string",
                           "description": "Exact broker symbol, e.g. 'Volatility 75 Index'"},
                "from_date": {"type": "string", "description": "YYYY.MM.DD"},
                "to_date": {"type": "string", "description": "YYYY.MM.DD"},
                "period": {"type": "string", "description": "M1, M5, M15, H1 ... default M1"},
                "model": {"type": "integer",
                          "description": "0 every tick, 1 one-minute OHLC (default), 2 open prices"},
                "deposit": {"type": "number", "description": "Starting balance, default 20"},
                "leverage": {"type": "integer", "description": "Default 500"},
                "set_file": {"type": "string", "description": "Optional .set parameter file"},
                "timeout_seconds": {"type": "integer", "description": "Default 1800"},
                "expert": {"type": "string",
                           "description": "Expert file name, default KamiFX_Synthetics.ex5"},
                "params": {"type": "object",
                           "description": "EA input overrides, e.g. "
                                          "{\"InpRiskPercent\": 2.5, \"InpSymbols\": \"Jump 75 Index\"}"},
                "force": {"type": "boolean",
                          "description": "Run even if a terminal is already open"},
            },
            "required": ["symbol"],
        },
        "handler": tool_backtest,
    },
    {
        "name": "kamifx_fit_scan",
        "description": "Run the account-fit scan head-lessly against the live symbol "
                       "list and report which synthetic indices the given account size "
                       "can trade inside the risk cap. MetaTrader must be closed. This "
                       "is the first thing to run for a new account size.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "equity": {"type": "number", "description": "Account size, default 20"},
                "risk_pct": {"type": "number", "description": "Risk cap per trade, default 2"},
                "stop_atr_mult": {"type": "number", "description": "Typical stop in ATR, default 1.5"},
                "only_synthetic": {"type": "boolean", "description": "Skip forex, default true"},
                "timeout_seconds": {"type": "integer"},
            },
        },
        "handler": tool_fit_scan,
    },
    {
        "name": "kamifx_compile",
        "description": "Compile the EA and the scanner script with MetaEditor and return "
                       "the errors and warnings.",
        "inputSchema": {"type": "object", "properties": {}},
        "handler": tool_compile,
    },
    {
        "name": "kamifx_deploy",
        "description": "Copy the current sources from the project folder into the "
                       "MetaTrader data folder. Run before kamifx_compile after editing.",
        "inputSchema": {"type": "object", "properties": {}},
        "handler": tool_deploy,
    },
    {
        "name": "kamifx_terminal_log",
        "description": "Tail the MetaTrader terminal log - connection, authorisation, "
                       "order rejections from the broker.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "lines": {"type": "integer", "description": "Default 60"},
                "filter": {"type": "string", "description": "Only lines containing this"},
            },
        },
        "handler": tool_terminal_log,
    },
    {
        "name": "kamifx_tester_log",
        "description": "Tail the Strategy Tester log, for diagnosing a backtest that "
                       "produced no report.",
        "inputSchema": {
            "type": "object",
            "properties": {"lines": {"type": "integer", "description": "Default 80"}},
        },
        "handler": tool_tester_log,
    },
    {
        "name": "kamifx_paths",
        "description": "Health check: where the server is looking for MetaTrader, whether "
                       "the bridge files exist and how fresh they are, and whether the EA "
                       "is compiled. Start here when something is not responding.",
        "inputSchema": {"type": "object", "properties": {}},
        "handler": tool_paths,
    },
]

HANDLERS = {t["name"]: t["handler"] for t in TOOLS}
TOOL_SPECS = [{k: v for k, v in t.items() if k != "handler"} for t in TOOLS]


# ---------------------------------------------------------- jsonrpc io ----

def respond(msg):
    sys.stdout.write(json.dumps(msg) + "\n")
    sys.stdout.flush()


def handle(req):
    method = req.get("method")
    rid = req.get("id")

    if method == "initialize":
        return {
            "jsonrpc": "2.0", "id": rid,
            "result": {
                "protocolVersion": PROTOCOL_VERSION,
                "capabilities": {"tools": {"listChanged": False}},
                "serverInfo": {"name": SERVER_NAME, "version": SERVER_VERSION},
            },
        }

    if method in ("notifications/initialized", "initialized", "notifications/cancelled"):
        return None

    if method == "ping":
        return {"jsonrpc": "2.0", "id": rid, "result": {}}

    if method == "tools/list":
        return {"jsonrpc": "2.0", "id": rid, "result": {"tools": TOOL_SPECS}}

    if method == "tools/call":
        params = req.get("params") or {}
        name = params.get("name")
        args = params.get("arguments") or {}
        fn = HANDLERS.get(name)
        if fn is None:
            return {"jsonrpc": "2.0", "id": rid,
                    "error": {"code": -32601, "message": f"unknown tool: {name}"}}
        try:
            text = fn(args)
        except ToolError as exc:
            text = f"ERROR: {exc}"
            return {"jsonrpc": "2.0", "id": rid,
                    "result": {"content": [{"type": "text", "text": text}],
                               "isError": True}}
        except Exception as exc:  # noqa: BLE001 - surface it, don't die
            return {"jsonrpc": "2.0", "id": rid,
                    "result": {"content": [{"type": "text",
                                            "text": f"ERROR: {type(exc).__name__}: {exc}"}],
                               "isError": True}}
        return {"jsonrpc": "2.0", "id": rid,
                "result": {"content": [{"type": "text", "text": text}]}}

    if rid is None:
        return None
    return {"jsonrpc": "2.0", "id": rid,
            "error": {"code": -32601, "message": f"unknown method: {method}"}}


def main():
    if len(sys.argv) > 1 and sys.argv[1] == "--selftest":
        print(tool_paths({}))
        return
    if len(sys.argv) > 2 and sys.argv[1] == "--call":
        args = json.loads(sys.argv[3]) if len(sys.argv) > 3 else {}
        fn = HANDLERS.get(sys.argv[2])
        if not fn:
            print(f"unknown tool: {sys.argv[2]}", file=sys.stderr)
            sys.exit(1)
        try:
            print(fn(args))
        except ToolError as exc:
            print(f"ERROR: {exc}")
            sys.exit(1)
        return

    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(req, list):
            for r in req:
                out = handle(r)
                if out is not None:
                    respond(out)
            continue
        out = handle(req)
        if out is not None:
            respond(out)


if __name__ == "__main__":
    main()
