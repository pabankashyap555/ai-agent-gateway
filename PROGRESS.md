# Progress

> Honesty note: I built the Round 0 demo with AI help the integerstion.
> Claude helped me draft the C0.1 diagram and these notes to get a understanding of the architecture.
> I redrew the diagram by hand and checked every port and key against the scripts myself.

## C0.1 – Event path diagram

Diagram: docs/c0.1-event-path.jpg.jpeg

In short: Claude Code sends its work down three paths. Tool calls and model calls
go through the gateway, which checks the key and the allowed tools. Its own local
actions (Bash, file edits) go straight to AiSOC, because they never touch the gateway.
The bridge copies the gateway's logs into AiSOC every 10 seconds. Inside AiSOC,
events go ingest → Kafka → detect
ion rules → alerts in Postgres.

### Silent failures (circled on the diagram)

- **(3) Claude Code → AiSOC logs:** If AiSOC's log receiver is switched off,
  Claude Code's logs just disappear. Claude Code shows no error. This happened
  to me: every `make up` turned the receiver off again, and I only noticed
  because Hunt was empty.
- **(4) Bridge → gateway access logs:** If the gateway runs without its log database (light mode), the bridge gets a 404. It prints one warning, then keeps running and sends nothing for tool calls. AiSOC just looks quiet, as if nothing happened.

The gateway keeps its record of tool calls in a separate database (ClickHouse, the “analytics” part). To save memory, you can start the gateway without that database. That’s what “light mode” means.

In light mode, when the bridge asks for the tool-call record, the gateway answers “404 – not found”, meaning “I don’t have that page.”

What the bridge does with that answer It prints one warning in its terminal, the first time only. It then treats every later answer as “no tool calls”. It keeps running happily and keeps sending model calls (those come from a different place, llm-logs, which still works).

So nothing crashes, nothing turns red, and the bridge looks healthy.

- **(8) Bridge → docker logs:** The gateway only writes failed logins to its own Docker container log, so the bridge reads them with docker logs. If that command fails (wrong folder, no Docker access, timeout), the bridge hides the error and reports zero failed logins, so the brute-force alert never fires and nobody notices.


### What I did
- Started from the hint in `setup_claude_code.sh`. The comment at the top shows the three paths.
- Checked each port and key in `run_bridge.sh`, `gateway_to_aisoc.py`,
  `claude-code.env` and AiSOC's `docker-compose.yml`.
- Drew it by hand, added the missing labels, and uploaded the photo.

## C0.2 – Events lost when a send to AiSOC fails

> Honesty note: Claude helped me find these bugs and write the test.
> I made the fix by hand and ran the test before and after it myself.

The bridge keeps "bookmarks" so it doesn't send the same thing twice. The rule
should be: only move a bookmark after AiSOC has accepted the send. I listed
every bookmark the main loop changes (`since`, `seen`, `auth_since`,
`_SEEN_SECRETS`). `since` and `seen` are only updated inside `if ok:`, so
they're fine. The other two are not.

### Bug 1 – failed logins are lost (arrows 8 → 5) — FIXED
- **What:** `auth_since` ("I've checked failed logins up to here") was moved
  forward before the send to AiSOC.
- **Why:** the line sat outside `if ok:`. If AiSOC was down, the send failed
  but the bookmark had already moved, so the next loop only read newer logs.
- **SOC impact:** a brute-force attempt on the gateway can disappear. The
  gateway still blocks it, but AiSOC never raises the alert, and an empty queue
  looks like "no attack".
- **Fix:** moved `auth_since = poll_started` inside `if ok:`. If the send fails,
  the next loop re-reads the same window and sends it again.
- **Proof:** `python3 demo/test_bridge_auth_cursor.py` fakes 3 failed logins and
  makes AiSOC look down for one loop, then up. Before the fix it printed FAIL
  (exit code 1). After the fix it printed PASS (exit code 0).

### Bug 2 – secret-in-prompt alerts are lost (arrows 4 → 5) — FIXED
check

> Honesty note: Claude helped me write the fix and both tests. I made the edits
> by hand, ran every test before and after, and checked the over-correction case myself.

- **Fix (bug 2):** new secret kinds go on a `_PENDING_SECRETS` list while the event
  is built. They move to `_SEEN_SECRETS` only inside `if ok:`. The pending list is
  cleared at the start of each loop, so after a failed send the secret counts as new again.
- **Test 1, `demo/test_bridge_secret_flag.py`:** AiSOC down for loop 1, up for loop 2.
  Before the fix: FAIL (exit 1), the retry lost its secret flag. After: PASS (exit 0).
- **Test 2, `demo/test_bridge_secret_dedupe.py`:** AiSOC up throughout. A second message
  in the same session carries the same secret and must not be flagged again. PASS with
  my fix; FAIL if I remove the `_SEEN_SECRETS.update` line, which is the lazy fix
  that breaks dedup.
- **Why `_SEEN_SECRETS` exists:** Claude Code resends the whole conversation every
  message, so without it one leaked key would raise an alert for every message.

### What didn't work
- When I moved the line, I accidentally pasted an extra `for rid in ... ...`
  line. I spotted it in the editor and removed it before running the test.
- `git push` failed with 403 because the codespace token only had access to
  AiSOC. I fixed it by logging in with `gh auth login`.
- I got a merge conflict in PROGRESS.md and resolved it in the editor.


## C0.3 – Three decisions I'd defend

> Honesty note: my demo was built with AI help, so "my demo uses" below means
> choices I ran and accepted, not code I wrote alone. The three ideas for
> production are mine; Claude helped me check them against the real design.
> None of the production changes are built yet.

**1. A polling bridge.** My demo uses a small Python bridge that polls the gateway
every 10 seconds and maps each log row into AiSOC's format, because the gateway
can't push logs and AiSOC has no gateway connector. It costs up to 10 seconds of
delay, one more script that can stop silently, mappings that break quietly if a
field is renamed, and the lost-event bugs from C0.2. In production I'd have the
gateway push events through OpenTelemetry into AiSOC, with a tested schema and a
durable queue. (Not built yet.)

**2. Storing prompt text.** My demo stores prompts in the gateway and sends
Claude Code's prompt text to AiSOC, because AiSOC can only alert on a secret if
the prompt is kept. It costs privacy: prompts, including any personal data, sit
in two places. Only known secret patterns are masked, only in the gateway's copy;
PII isn't masked, and the real secret still reaches the model. In production I'd
mask or block secrets and PII at the gateway before forwarding, turn prompt
logging off, and keep data briefly. (Not built yet.)

**3. An admin key for the bridge.** My demo gives the bridge a full gateway admin
key over plain HTTP, because it was the quickest key that could read logs. It
costs a lot if the bridge machine is hacked: the attacker could create keys and
change agent permissions, not just read logs. In production I'd give the bridge a
read-only role, keep a short-lived key in a secrets manager, and use mutual TLS
with a private CA that renews certificates automatically. (Not built yet.)

### Self-scores (1–4)

- **C0.1 – Event path diagram: 3/4**
  The diagram is complete: every arrow has a port and a credential, including
  inside AiSOC, and I circled three silent failures I can explain. I drew and
  committed it myself, but I needed help to understand some hops at first, and
  I haven't added a heartbeat check to catch the silent failures yet.

- **C0.2 – Lost-event bugs: 3/4**
  I found both bugs, fixed both, and proved each fix with a test that fails
  before and passes after. I also added a check that the fix doesn't cause
  duplicate secret alerts. I'm not giving it a 4 because I needed AI help to
  write the code and tests, and the tests use fakes, so I haven't yet proved
  the fix against a real AiSOC outage.

- **C0.3 – Design decisions: 3/4**
  I can explain each decision honestly: what my demo does today, why, what it
  costs, and what I'd do in production. I'm not giving it a 4 because none of
  the production changes (push instead of polling, masking before forwarding,
  a read-only key with mTLS) are built yet.
