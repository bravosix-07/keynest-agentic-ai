#!/usr/bin/env python3
"""Replay tests/questions.json against the n8n Chat Trigger webhook and score the answers.

Usage:  python scripts/run_eval.py [--debug] [--only sql-02 both-01]
  CHAT_WEBHOOK_URL='http://localhost:5678/webhook/<id>/chat' python scripts/run_eval.py

Checks are deliberately simple (substring must / must-not). They catch regressions after a prompt or
tool change; they do not replace reading the n8n execution log. Standard library only.

The request body follows n8n's public Chat Trigger format (action/sessionId/chatInput). If your
n8n version differs, adjust `ask()` -- the scoring logic is independent of it.
"""
import json, os, sys, time, uuid, urllib.request

def _load_dotenv():
    """Load ../.env (stdlib). .env values override stale shell vars; placeholders (YOUR/<...>/empty) are ignored."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".env")
    if not os.path.exists(path):
        return
    for line in open(path, encoding="utf-8-sig"):
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        val = val.split("  #")[0].split(" #")[0].strip().strip('"').strip("'")
        if val and "YOUR" not in val and "<" not in val:
            os.environ[key.strip()] = val

_load_dotenv()

URL = os.environ.get("CHAT_WEBHOOK_URL")
QUESTIONS = os.path.join(os.path.dirname(__file__), "..", "tests", "questions.json")


def ask(question: str, session_id: str):
    body = json.dumps({"action": "sendMessage", "sessionId": session_id, "chatInput": question}).encode()
    req = urllib.request.Request(URL, data=body, headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=120) as r:
        data = json.loads(r.read().decode())
    # n8n returns {"output": "..."} for the agent; fall back to the raw JSON text.
    if isinstance(data, list) and data:          # some n8n versions wrap the item in a list
        data = data[0]
    answer = data.get("output") or data.get("text") or json.dumps(data)
    return answer, data


def show_steps(data) -> None:
    """Print the agent's tool calls (needs AI Agent > Options > 'Return Intermediate Steps' = ON)."""
    steps = data.get("intermediateSteps") if isinstance(data, dict) else None
    if not steps:
        print("         [debug] no intermediateSteps in the response. Turn ON: AI Agent > Add Option > "
              "'Return Intermediate Steps', or read the run in n8n > Executions.")
        return
    for i, st in enumerate(steps, 1):
        act = st.get("action", {}) if isinstance(st, dict) else {}
        tool = act.get("tool") or act.get("toolName") or "?"
        tin = act.get("toolInput", act.get("input"))
        obs = st.get("observation") if isinstance(st, dict) else st
        print(f"         [debug] step {i}: tool={tool}")
        print(f"                 input : {json.dumps(tin, ensure_ascii=False)[:400]}")
        print(f"                 output: {str(obs)[:400]!r}")


def score(answer: str, case: dict) -> list[str]:
    low = answer.lower()
    problems = [f"missing '{s}'" for s in case["must_include"] if s.lower() not in low]
    problems += [f"should not contain '{s}'" for s in case["must_not_include"] if s.lower() in low]
    return problems


def main() -> int:
    if not URL:
        print("Set CHAT_WEBHOOK_URL first.", file=sys.stderr)
        return 2
    cases = json.load(open(QUESTIONS))
    args = sys.argv[1:]
    debug = "--debug" in args or os.environ.get("EVAL_DEBUG") == "1"
    if "--only" in args:                                   # e.g. --only sql-02 both-01
        wanted = args[args.index("--only") + 1:]
        cases = [c for c in cases if c["id"] in wanted]
    failed = 0
    for c in cases:
        t0 = time.time()
        try:
            answer, raw = ask(c["question"], f"eval-{uuid.uuid4()}")   # fresh session per question: no memory bleed
            problems = score(answer, c)
        except Exception as e:                                    # network/HTTP errors count as failures
            answer, raw, problems = "", {}, [f"request failed: {e}"]
        status = "PASS" if not problems else "FAIL"
        failed += bool(problems)
        print(f"[{status}] {c['id']:<8} {time.time()-t0:5.1f}s  {c['question'][:60]}")
        for p in problems:
            print(f"         - {p}")
        if problems:
            print(f"         answer: {answer[:300]!r}")
        if debug and raw:
            show_steps(raw)
    print(f"\n{len(cases)-failed}/{len(cases)} passed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())