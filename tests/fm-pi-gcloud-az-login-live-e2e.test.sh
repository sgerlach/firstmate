#!/usr/bin/env bash
# Default-on live guard for the Pi single-bang Google Cloud and Azure CLI login
# notices. The guarantee rests on what a real interactive Pi records for a `!`
# command, so only a running Pi can prove it: a recognized bare
# `gcloud auth login` or `az login` must keep its raw output, browser URL,
# device code and account details out of every model request and the session
# file, show that output live to the user, and notify Firstmate only after exit
# 0, while `!!`, value-carrying and application-default forms, compound
# commands, scripts and model tool calls stay exactly as stock Pi handles them.
#
# No model turn reaches any provider: a local faux provider records each request
# it receives. Fake `gcloud` and `az` print canary URL, code, account and
# result lines, and a guard proves the scratch PATH reaches them before Pi
# starts. Scratch FM_HOME, project, Pi agent directory, session directory,
# TMPDIR, CLOUDSDK_CONFIG, AZURE_CONFIG_DIR and a private tmux socket; nothing
# global is touched. tests/fm-pi-gcloud-az-login.test.sh pins the same logic
# without Pi, and tests/fm-pi-aws-sso-login-live-e2e.test.sh covers the AWS login.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fm_live_gate default-on FM_PI_GCLOUD_AZ_LOGIN_LIVE pi tmux node

PI_VERSION=$(pi --version 2>/dev/null || printf 'unknown')
SOCKET="fm-pi-gcloud-az-login-$$"
SESSION=gcloud-az-login
TMP_ROOT=$(fm_test_tmproot fm-pi-gcloud-az-login-live)
PROJECT="$TMP_ROOT/project"
PROBE="$TMP_ROOT/requests"
CONTROL="$TMP_ROOT/cli-control"
RELEASE="$TMP_ROOT/cli-release"
RUNS="$TMP_ROOT/cli-runs"
mkdir -p "$PROJECT" "$PROBE" "$TMP_ROOT/bin" "$TMP_ROOT/agent" "$TMP_ROOT/sessions" \
  "$TMP_ROOT/home/state" "$TMP_ROOT/tmp" "$TMP_ROOT/gcloud-config" "$TMP_ROOT/azure-config"

cleanup() {
  tmux -L "$SOCKET" kill-server 2>/dev/null || true
  fm_test_cleanup
}
trap cleanup EXIT

GCLOUD_LIVE_HEADER='Google Cloud CLI login output (live, kept out of model context):'
AZ_LIVE_HEADER='Azure CLI login output (live, kept out of model context):'
CANARIES='CANARY-GURL-4H7 canary-guser canary-gproject-77 CANARY-GFAIL-62D CANARYAZCODE-K9 CANARY-AZTENANT-31 canary-azuser CANARY-AZSUB-48 CANARY-AZFAIL-73M CANARY-RUN-'

# One fake serves as both CLIs. Line 1 of the control file is the exit code.
# Line 2 "hold" waits for the release file (bounded at 60 seconds) before the
# result lines. Every finished run prints CANARY-RUN-<n> last.
cat >"$TMP_ROOT/bin/fake-cloud-cli" <<'SH'
#!/bin/sh
exit_code=$(sed -n 1p "$CLI_FAKE_CONTROL")
wait_mode=$(sed -n 2p "$CLI_FAKE_CONTROL")
run=$(( $(cat "$CLI_FAKE_RUNS" 2>/dev/null || echo 0) + 1 ))
echo "$run" >"$CLI_FAKE_RUNS"
cli=$(basename "$0")
case "$cli $*" in
  "gcloud auth application-default login")
    echo "Credentials saved to file: [CANARY-GADC-19Q]"
    echo "CANARY-RUN-$run"
    exit 0
    ;;
  "gcloud "*)
    echo "Your browser has been opened to visit:" >&2
    echo "" >&2
    echo "    https://accounts.google.com/o/oauth2/auth?client_id=CANARY-GURL-4H7&state=s" >&2
    ;;
  "az "*)
    echo "To sign in, use a web browser to open the page https://microsoft.com/devicelogin and enter the code CANARYAZCODE-K9 to authenticate." >&2
    ;;
esac
if [ "$wait_mode" = hold ]; then
  i=0
  while [ ! -e "$CLI_FAKE_RELEASE" ] && [ "$i" -lt 600 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  rm -f "$CLI_FAKE_RELEASE"
fi
if [ "$exit_code" = 0 ]; then
  case "$cli" in
    gcloud)
      echo "You are now logged in as [canary-guser@example.com]." >&2
      echo "Your current project is [canary-gproject-77]." >&2
      ;;
    az)
      echo '[{"tenantId": "CANARY-AZTENANT-31", "user": {"name": "canary-azuser@example.com"}, "id": "CANARY-AZSUB-48"}]'
      ;;
  esac
else
  case "$cli" in
    gcloud) echo "ERROR: (gcloud.auth.login) CANARY-GFAIL-62D" >&2 ;;
    az) echo "ERROR: CANARY-AZFAIL-73M" >&2 ;;
  esac
fi
echo "CANARY-RUN-$run"
exit "$exit_code"
SH
chmod +x "$TMP_ROOT/bin/fake-cloud-cli"
ln -s fake-cloud-cli "$TMP_ROOT/bin/gcloud"
ln -s fake-cloud-cli "$TMP_ROOT/bin/az"

# The fakes must win on the PATH Pi gets, or a real CLI could run.
for cli in gcloud az; do
  [ "$(PATH="$TMP_ROOT/bin:$PATH" command -v "$cli")" = "$TMP_ROOT/bin/$cli" ] \
    || fail "the scratch PATH does not reach the fake $cli first"
done

cat >"$PROJECT/login.sh" <<'SH'
#!/bin/sh
az login
echo "SCRIPT-DONE-2W"
SH
chmod +x "$PROJECT/login.sh"

cat >"$PROJECT/request-probe.ts" <<'TS'
import { writeFileSync } from "node:fs";
import { createFauxCore, fauxAssistantMessage, fauxText, fauxToolCall } from "@earendil-works/pi-ai";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const dir = process.env.CLI_PROBE_DIR as string;
const TOOL_LOGINS: Record<string, string> = { RUN_TOOL_GCLOUD: "gcloud auth login", RUN_TOOL_AZ: "az login" };
let calls = 0;

export default function (pi: ExtensionAPI): void {
  const faux = createFauxCore({
    api: "cloud-cli-login-probe-api",
    provider: "cloud-cli-login-probe",
    models: [{
      id: "deterministic",
      name: "Cloud CLI login notice probe",
      reasoning: false,
      input: ["text"],
      cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
      contextWindow: 65536,
      maxTokens: 256,
    }],
    tokenSize: { min: 1, max: 1 },
  });
  const respond = (context: { messages: Array<{ role: string }> }) => {
    calls += 1;
    writeFileSync(`${dir}/request-${calls}.json`, JSON.stringify(context));
    faux.appendResponses([respond]);
    const last = context.messages[context.messages.length - 1];
    const trigger = Object.keys(TOOL_LOGINS).find((key) => last?.role === "user" && JSON.stringify(last).includes(key));
    if (trigger) {
      return fauxAssistantMessage(
        [fauxToolCall("bash", { command: TOOL_LOGINS[trigger] }, { id: `probe_tool_${calls}` })],
        { stopReason: "toolUse" },
      );
    }
    return fauxAssistantMessage([fauxText(`PROBE_REPLY_${calls}`)]);
  };
  faux.setResponses([respond]);
  pi.registerProvider("cloud-cli-login-probe", {
    baseUrl: "http://127.0.0.1/unused",
    apiKey: "test-only",
    api: faux.api,
    models: faux.models,
    streamSimple: faux.streamSimple,
  });
}
TS

printf '0\nnow\n' >"$CONTROL"
tmux -L "$SOCKET" new-session -d -s "$SESSION" -x 200 -y 50 \
  "cd '$PROJECT' && env -u FM_TASK_ID -u FM_TASK_INBOX FM_HOME='$TMP_ROOT/home' FM_STATE_OVERRIDE='$TMP_ROOT/home/state' TMPDIR='$TMP_ROOT/tmp' PATH='$TMP_ROOT/bin:$PATH' CLOUDSDK_CONFIG='$TMP_ROOT/gcloud-config' AZURE_CONFIG_DIR='$TMP_ROOT/azure-config' PI_CODING_AGENT_DIR='$TMP_ROOT/agent' PI_OFFLINE=1 PI_SKIP_VERSION_CHECK=1 CLI_PROBE_DIR='$PROBE' CLI_FAKE_CONTROL='$CONTROL' CLI_FAKE_RELEASE='$RELEASE' CLI_FAKE_RUNS='$RUNS' pi --approve --no-context-files --no-skills --no-prompt-templates --no-extensions -e ./request-probe.ts -e '$ROOT/.pi/extensions/fm-cloud-cli-login.ts' --model cloud-cli-login-probe/deterministic --session-dir '$TMP_ROOT/sessions'; sleep 60"

screen() { tmux -L "$SOCKET" capture-pane -p -J -t "$SESSION" 2>/dev/null; }
die() { fail "Pi $PI_VERSION: $1"$'\n'"$(screen)"; }
wait_screen() {  # <fixed text> <what>
  local i=0
  until screen | grep -Fq -- "$1"; do
    i=$((i + 1))
    [ "$i" -lt 300 ] || die "timed out waiting for $2"
    sleep 0.1
  done
}
wait_screen_gone() {  # <fixed text> <what>
  local i=0
  while screen | grep -Fq -- "$1"; do
    i=$((i + 1))
    [ "$i" -lt 300 ] || die "timed out waiting for $2"
    sleep 0.1
  done
}
request() { printf '%s/request-%s.json' "$PROBE" "$1"; }
wait_request() {  # <n> <what>
  local i=0
  until [ -s "$(request "$1")" ]; do
    i=$((i + 1))
    [ "$i" -lt 300 ] || die "timed out waiting for model request $1 ($2)"
    sleep 0.1
  done
}
request_count() { find "$PROBE" -name 'request-*.json' | wc -l | tr -d ' '; }
type_line() {
  tmux -L "$SOCKET" send-keys -t "$SESSION" -l "$1"
  tmux -L "$SOCKET" send-keys -t "$SESSION" Enter
}
lacks_canaries() {  # <file> <where>
  local canary
  for canary in $CANARIES; do
    ! grep -Fq -- "$canary" "$1" || die "$2 contains the raw login output marker $canary"
  done
}
envelopes() {  # <kind> <file>
  grep -o "FIRSTMATE_OP: v1 $1: " "$2" | wc -l | tr -d ' '
}
# Exactly one gcloud-auth-login and one az-login notice, and no AWS notice.
notices_are_one_each() {  # <file> <where>
  [ "$(envelopes gcloud-auth-login "$1")" = 1 ] && [ "$(envelopes az-login "$1")" = 1 ] \
    && [ "$(envelopes aws-sso-login "$1")" = 0 ] || die "$2 must carry exactly the two earlier notices"
}
session_file() { find "$TMP_ROOT/sessions" -name '*.jsonl' | head -1; }
# The text of the one user message whose bash record starts with <prefix>.
bash_record() {  # <request file> <prefix>
  node -e '
const context = JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8"));
const texts = context.messages.filter((m) => m.role === "user")
  .map((m) => (typeof m.content === "string" ? m.content : m.content.map((c) => c.text ?? "").join("")))
  .filter((t) => t.startsWith(process.argv[2]));
if (texts.length !== 1) process.exit(1);
process.stdout.write(texts[0]);
' "$1" "$2"
}
# The record of a recognized login holds only the fixed withheld-output line.
record_is_withheld() {  # <request file> <command> <label>
  local record expected
  record=$(bash_record "$1" "Ran \`$2\`") || die "the request must carry the $2 record exactly once"
  # shellcheck disable=SC2016 # Literal backticks: Pi's record quotes the command in Markdown.
  expected=$(printf 'Ran `%s`\n```\n%s\n```' "$2" \
    "Firstmate withheld this $3 output from model context; it shows live above the editor.")
  [ "$record" = "$expected" ] || die "the $2 record must hold only the withheld-output line, got: $record"
}
notice_follows_record() {  # <notice custom type> <what>
  node -e '
const lines = require("node:fs").readFileSync(process.argv[1], "utf8").trim().split("\n").map((l) => JSON.parse(l));
const bash = lines.findLastIndex((e) => e.type === "message" && e.message?.role === "bashExecution");
const notice = lines.findIndex((e) => e.type === "custom_message" && e.customType === process.argv[2]);
process.exit(bash >= 0 && notice > bash ? 0 : 1);
' "$(session_file)" "$1" || die "the session must record the $2 command before its notice"
}

wait_screen 'deterministic' 'the Pi composer'

# 1. A Google Cloud login: live output on screen while it runs, then one notice.
printf '0\nhold\n' >"$CONTROL"
type_line '!gcloud auth login'
wait_screen "$GCLOUD_LIVE_HEADER" 'the live Google Cloud login widget'
wait_screen 'CANARY-GURL-4H7' 'the browser URL in the live widget'
touch "$RELEASE"
wait_request 1 'the notice turn after a successful Google Cloud login'
R1=$(request 1)
lacks_canaries "$R1" 'the Google Cloud notice turn request'
wait_screen 'Firstmate was notified that Google Cloud CLI login exited 0.' 'the Google Cloud notice confirmation'
wait_screen_gone 'CANARY-GURL-4H7' 'the live widget to clear after the Google Cloud login'
[ "$(envelopes gcloud-auth-login "$R1")" = 1 ] || die 'the first request must carry exactly one gcloud-auth-login notice'
grep -Fq 'does not update application-default credentials' "$R1" || die 'the Google Cloud notice must name the ADC limit'
record_is_withheld "$R1" 'gcloud auth login' 'Google Cloud CLI login'
notice_follows_record fm-gcloud-auth-login 'Google Cloud login'
pass "Pi $PI_VERSION: a Google Cloud login shows its output live, withholds it from the model and notifies after its own record"

# 2. An Azure login, held so its device code shows live.
printf '0\nhold\n' >"$CONTROL"
type_line '!az login'
wait_screen "$AZ_LIVE_HEADER" 'the live Azure login widget'
wait_screen 'CANARYAZCODE-K9' 'the device code in the live widget'
touch "$RELEASE"
wait_request 2 'the notice turn after a successful Azure login'
R2=$(request 2)
lacks_canaries "$R2" 'the Azure notice turn request'
wait_screen 'Firstmate was notified that Azure CLI login exited 0.' 'the Azure notice confirmation'
wait_screen_gone 'CANARYAZCODE-K9' 'the live widget to clear after the Azure login'
notices_are_one_each "$R2" 'the second request'
record_is_withheld "$R2" 'az login' 'Azure CLI login'
notice_follows_record fm-az-login 'Azure login'
pass "Pi $PI_VERSION: an Azure login shows its device code live, withholds it from the model and notifies after its own record"

# 3. Failed logins: each output stays on screen, out of the model, and no notice.
# The Azure login replaces the kept Google Cloud failure output.
printf '1\nnow\n' >"$CONTROL"
type_line '!gcloud auth login'
wait_screen 'Google Cloud CLI login exited 1.' 'the kept Google Cloud failure output'
wait_screen 'CANARY-GFAIL-62D' 'the Google Cloud failure detail on screen'
type_line '!az login'
wait_screen 'Azure CLI login exited 1.' 'the kept Azure failure output'
wait_screen 'CANARY-AZFAIL-73M' 'the Azure failure detail on screen'
wait_screen_gone 'CANARY-GFAIL-62D' 'the Google Cloud failure output to clear at the next login'
sleep 1.5
[ "$(request_count)" = 2 ] || die 'a failed login must not notify Firstmate'
type_line 'PROBE_AFTER_FAILURE'
wait_request 3 'the prompt after the failed logins'
wait_screen_gone 'CANARY-AZFAIL-73M' 'the Azure failure output to clear at the next input'
lacks_canaries "$(request 3)" 'the request after the failed logins'
notices_are_one_each "$(request 3)" 'the request after the failed logins'
[ "$(grep -o 'Command exited with code 1' "$(request 3)" | wc -l | tr -d ' ')" = 2 ] \
  || die 'each failed login record must keep its exit code'
pass "Pi $PI_VERSION: failed Google Cloud and Azure logins keep their output on screen only, and Firstmate gets no notice"

# 4. Escape cancels a running login of either CLI: no notice, widget cleared.
for cli_login in 'gcloud auth login' 'az login'; do
  case "$cli_login" in
    gcloud*) header=$GCLOUD_LIVE_HEADER ;;
    *) header=$AZ_LIVE_HEADER ;;
  esac
  printf '0\nhold\n' >"$CONTROL"
  type_line "!$cli_login"
  wait_screen "$header" "the live widget of the $cli_login to cancel"
  tmux -L "$SOCKET" send-keys -t "$SESSION" Escape
  wait_screen_gone "$header" "the live widget to clear after Escape cancels $cli_login"
done
sleep 1.5
[ "$(request_count)" = 3 ] || die 'a cancelled login must not notify Firstmate'
type_line 'PROBE_AFTER_CANCEL'
wait_request 4 'the prompt after the cancelled logins'
lacks_canaries "$(request 4)" 'the request after the cancelled logins'
notices_are_one_each "$(request 4)" 'the request after the cancelled logins'
[ "$(grep -o '(command cancelled)' "$(request 4)" | wc -l | tr -d ' ')" = 2 ] \
  || die 'each cancelled login record must say it was cancelled'
lacks_canaries "$(session_file)" 'the session file'
if grep -rlF -e CANARY -e canary-guser -e canary-gproject -e canary-azuser "$TMP_ROOT/tmp" >/dev/null 2>&1; then
  die 'a Pi output file holds raw login output'
fi
pass "Pi $PI_VERSION: Escape cancels Google Cloud and Azure logins without a notice, and no session or output file holds their raw output"

# 5. Double bang stays stock Pi for both: output on screen, excluded from context, no notice.
printf '0\nnow\n' >"$CONTROL"
runs_before=$(cat "$RUNS")
type_line '!!gcloud auth login'
wait_screen "CANARY-RUN-$((runs_before + 1))" 'the double-bang Google Cloud output in the transcript'
type_line '!!az login'
wait_screen "CANARY-RUN-$((runs_before + 2))" 'the double-bang Azure output in the transcript'
sleep 1.5
[ "$(request_count)" = 4 ] || die 'a double-bang login must not notify Firstmate'
! screen | grep -Fq -e "$GCLOUD_LIVE_HEADER" -e "$AZ_LIVE_HEADER" || die 'a double-bang login must not use the live widget'
type_line 'PROBE_AFTER_DOUBLE_BANG'
wait_request 5 'the prompt after the double-bang logins'
lacks_canaries "$(request 5)" 'the request after the double-bang logins'
notices_are_one_each "$(request 5)" 'the request after the double-bang logins'
pass "Pi $PI_VERSION: double-bang Google Cloud and Azure logins stay stock: shown, excluded from context, and silent"

# 6. Near misses are unrecognized and run as stock single-bang Pi, so their
# canaries reach the model. These are the positive controls for every absent
# canary above.
runs_before=$(cat "$RUNS")
type_line '!gcloud auth application-default login'
wait_screen "CANARY-RUN-$((runs_before + 1))" 'the application-default login output'
type_line '!az login --tenant contoso.example'
wait_screen "CANARY-RUN-$((runs_before + 2))" 'the value-carrying Azure login output'
type_line "!gcloud auth login && printf 'COMPOUND-%s\\n' DONE-6R"
wait_screen 'COMPOUND-DONE-6R' 'the compound Google Cloud login output'
type_line '!./login.sh'
wait_screen 'SCRIPT-DONE-2W' 'the script Azure login output'
type_line 'PROBE_AFTER_NEAR_MISSES'
wait_request 6 'the prompt after the near misses'
R6=$(request 6)
notices_are_one_each "$R6" 'the request after the near misses'
near_miss() {  # <command prefix> <canary> <what>
  local record
  record=$(bash_record "$R6" "Ran \`$1") || die "$3 must be recorded as an ordinary command"
  case "$record" in
    *"$2"*) ;;
    *) die "$3 must keep its stock output, got: $record" ;;
  esac
}
near_miss 'gcloud auth application-default login' 'CANARY-GADC-19Q' 'the application-default login'
near_miss 'az login --tenant contoso.example' 'CANARYAZCODE-K9' 'the value-carrying Azure login'
near_miss 'gcloud auth login && printf' 'canary-guser@example.com' 'the compound Google Cloud login'
near_miss './login.sh' 'CANARY-AZTENANT-31' 'the script Azure login'
pass "Pi $PI_VERSION: application-default, value-carrying, compound and script logins stay stock"

# 7. Model tool calls that run the same logins are not intercepted.
type_line 'RUN_TOOL_GCLOUD'
wait_request 8 'the request after the model gcloud tool call'
grep -Fq 'CANARY-GURL-4H7' "$(request 8)" || die 'a model gcloud tool call must keep its stock output'
type_line 'RUN_TOOL_AZ'
wait_request 10 'the request after the model az tool call'
grep -Fq 'CANARYAZCODE-K9' "$(request 10)" || die 'a model az tool call must keep its stock output'
notices_are_one_each "$(request 10)" 'the request after the model tool calls'
pass "Pi $PI_VERSION: model tool calls that run gcloud auth login or az login stay stock and add no notice"
