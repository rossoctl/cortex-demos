"""Print one line for each event of a Cortex session, from GET /v1/sessions/<id> on stdin.

usage: curl -s http://127.0.0.1:19094/v1/sessions/<id> | python3 -I rows.py
"""
import json, sys
d = json.load(sys.stdin)
for e in d["events"]:
    inf = e.get("inference") or {}
    recs = [(r.get("plugin"), r.get("action"), r.get("reason"), (r.get("details") or {}).get("tool"))
            for r in (e.get("invocations") or {}).get("outbound") or [] if r.get("plugin") != "inference-parser"]
    print(e["seq"], e.get("phase"), e.get("host"), e.get("httpMethod"), (e.get("httpPath") or "")[:50],
          inf.get("model"), inf.get("finishReason") or "", "sub=" + str((e.get("identity") or {}).get("subject")),
          "proc=" + str(e.get("proc")), "hdr=" + str(e.get("sessionHeader")), "stamped=" + str(e.get("stamped")),
          "status=" + str(e.get("statusCode") or ""), recs)
