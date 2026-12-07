#!/usr/bin/env bash
# Executes the Pi single-bang Google Cloud and Azure CLI login notices against
# fake Pi, shell and encoder objects: recognition of the bare logins only, the
# fixed notices, output withholding, the live widget shared with the AWS SSO
# login, delivery, and the paths that must stay untouched. The real
# operational-input encoder runs once per kind. No model, tmux or live home.
# tests/fm-pi-gcloud-az-login-live-e2e.test.sh proves the same contract in a
# real interactive Pi; tests/fm-pi-aws-sso-login.test.sh covers the AWS login
# and the entrypoint's worker gate.
set -eu

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# One Node process shares the imports; only completed assertions emit results.
if ! results=$(
  NODE_NO_WARNINGS=1 FM_CLI_LOGIN_TEST_ROOT="$ROOT" node --input-type=module-typescript <<'TS'
import assert from "node:assert/strict";

const root = process.env.FM_CLI_LOGIN_TEST_ROOT as string;
const lib = await import(`${root}/.pi/extensions/lib/fm-cloud-cli-login.ts`);
const providers = await import(`${root}/.pi/extensions/lib/fm-cloud-cli-login-providers.ts`);
const { runCommandAsync } = await import(`${root}/.pi/extensions/lib/fm-async-exec.ts`);
const operational = await import(`${root}/.pi/extensions/lib/fm-operational-input.ts`);
const { withheldOutputLine, liveHeader, failedLoginHeader, registerCloudCliLoginNotices } = lib;
const {
  recognizeCloudCliLogin, GCLOUD_AUTH_LOGIN, AZ_LOGIN, AWS_SSO_LOGIN,
  GCLOUD_AUTH_LOGIN_NOTICE_BODY, AZ_LOGIN_NOTICE_BODY,
} = providers;

async function check(name: string, body: () => void | Promise<void>): Promise<void> {
  try {
    await body();
  } catch (error) {
    console.error(`Assertion failed: ${name}`);
    throw error;
  }
  console.log(`pass\t${name}`);
}

const tick = () => new Promise<void>((resolve) => setTimeout(resolve, 0));
const RAW = [
  "Your browser has been opened to visit: https://accounts.example/o/oauth2/auth?client_id=RAW-URL-CANARY",
  "To sign in, enter the code RAW-CODE-CANARY to authenticate.",
  '[{"tenantId": "RAW-TENANT-CANARY", "user": {"name": "raw-user-canary@example.com"}}]',
  "",
].join("\n");
const CANARY = /RAW-(URL|CODE|TENANT)-CANARY|raw-user-canary/;

function fakeLocal(result: { exitCode: number | null } | Error, chunks: string[] = [RAW]) {
  return {
    async exec(_command: string, _cwd: string, options: any) {
      for (const chunk of chunks) options.onData(Buffer.from(chunk));
      if (result instanceof Error) throw result;
      return result;
    },
  };
}

// A login that streams and ends only when the test says so.
function heldLocal() {
  let push: (text: string) => void = () => {};
  let finish: (exitCode: number) => void = () => {};
  return {
    push: (text: string) => push(text),
    finish: (exitCode: number) => finish(exitCode),
    exec(_command: string, _cwd: string, options: any) {
      push = (text) => options.onData(Buffer.from(text));
      return new Promise<{ exitCode: number }>((resolve) => { finish = (exitCode) => resolve({ exitCode }); });
    },
  };
}

function piHarness({ mode = "tui", away = false, encode = undefined as any, local = fakeLocal({ exitCode: 0 }) as any } = {}) {
  const handlers = new Map<string, any>();
  const sends: any[] = [], widgets: any[] = [], notices: any[] = [], kinds: any[] = [];
  const ctx: any = {
    mode,
    ui: {
      setWidget(key: string, lines: unknown) { widgets.push({ key, lines }); },
      notify(text: string, level: string) { notices.push({ text, level }); },
    },
  };
  let shell = local;
  const pi: any = {
    on(name: string, fn: any) { handlers.set(name, fn); },
    getSettings() { return {}; },
    sendMessage(message: any, options: any) { sends.push({ message, options }); },
  };
  registerCloudCliLoginNotices(pi, {
    recognize: recognizeCloudCliLogin,
    createLocalShell() { return shell; },
    encodeNotice: encode ?? (async (kind: string, body: string) => { kinds.push(kind); return `ENCODED:${body}`; }),
    awayPostureActive: () => away,
  });
  const bang = (command: string, excludeFromContext = false) =>
    handlers.get("user_bash")({ type: "user_bash", command, excludeFromContext, cwd: "/fixture" }, ctx);
  async function run(command: string, options: any = {}) {
    const handled = bang(command);
    const piData: Buffer[] = [];
    const result = await handled.operations.exec(command, "/fixture", {
      onData: (data: Buffer) => piData.push(data), ...options,
    });
    return { result, piText: Buffer.concat(piData).toString("utf8") };
  }
  const useShell = (next: any) => { shell = next; };
  // The last call for each widget key, so a test can see what still shows.
  const showing = () => {
    const last = new Map<string, unknown>();
    for (const { key, lines } of widgets) last.set(key, lines);
    return [...last].filter(([, lines]) => lines !== undefined).map(([key]) => key);
  };
  return { handlers, sends, widgets, notices, kinds, ctx, bang, run, useShell, showing };
}

const CASES = [
  { command: "gcloud auth login", provider: GCLOUD_AUTH_LOGIN, body: GCLOUD_AUTH_LOGIN_NOTICE_BODY },
  { command: "az login", provider: AZ_LOGIN, body: AZ_LOGIN_NOTICE_BODY },
];

await check("each provider has its own kind, label and notice type", () => {
  assert.deepEqual(GCLOUD_AUTH_LOGIN, { kind: "gcloud-auth-login", label: "Google Cloud CLI login", noticeType: "fm-gcloud-auth-login" });
  assert.deepEqual(AZ_LOGIN, { kind: "az-login", label: "Azure CLI login", noticeType: "fm-az-login" });
  assert.equal(new Set([GCLOUD_AUTH_LOGIN, AZ_LOGIN, AWS_SSO_LOGIN].map((p: any) => p.noticeType)).size, 3);
  assert.equal(withheldOutputLine(GCLOUD_AUTH_LOGIN),
    "Firstmate withheld this Google Cloud CLI login output from model context; it shows live above the editor.");
  assert.equal(liveHeader(AZ_LOGIN), "Azure CLI login output (live, kept out of model context):");
  assert.equal(failedLoginHeader(AZ_LOGIN, 1),
    "Azure CLI login exited 1. Its output stays here, out of model context, until the next input:");
});

await check("recognizes only the bare Google Cloud and Azure logins, with any blank gaps", () => {
  for (const { command, provider, body } of CASES) {
    assert.deepEqual(recognizeCloudCliLogin(command), { provider, summary: undefined, noticeBody: body, details: {} });
  }
  assert.equal(recognizeCloudCliLogin("gcloud\tauth  login")?.provider, GCLOUD_AUTH_LOGIN);
  assert.equal(recognizeCloudCliLogin("az \t login")?.provider, AZ_LOGIN);
  assert.equal(recognizeCloudCliLogin("aws sso login")?.provider, AWS_SSO_LOGIN);
});

await check("leaves value-carrying, code-paste, ADC, wrapped and compound forms unrecognized", () => {
  const rejected = [
    // Google Cloud: other auth commands, an account, flags, ADC and variants.
    "gcloud", "gcloud auth", "gcloud login", "gcloud auth logout", "gcloud auth revoke", "gcloud auth list",
    "gcloud auth application-default login", "gcloud auth application-default login --no-launch-browser",
    "gcloud auth login --update-adc", "gcloud auth login user@example.com", "gcloud auth login --account=user@example.com",
    "gcloud auth login --no-launch-browser", "gcloud auth login --no-browser", "gcloud auth login --launch-browser",
    "gcloud auth login --cred-file=key.json", "gcloud auth login --login-config=login.json", "gcloud auth login --force",
    "gcloud auth login --brief", "gcloud auth login --enable-gdrive-access", "gcloud auth login --no-activate",
    "gcloud auth login --project p", "gcloud auth login --quiet", "gcloud --project p auth login",
    "gcloud beta auth login", "gcloud alpha auth login", "gcloud auth activate-service-account --key-file=k.json",
    "gcloud init", "GCLOUD auth login", "gcloud Auth login",
    // Azure: identifiers, secrets, service principals, managed identity and flags.
    "az", "az logout", "az account show", "az login --use-device-code", "az login --tenant contoso.example",
    "az login -t 00000000-0000-0000-0000-000000000000", "az login --subscription s", "az login -s s",
    "az login --service-principal -u app -p secret --tenant t", "az login -u user@example.com -p secret",
    "az login --identity", "az login -i", "az login --identity --client-id c", "az login --allow-no-subscriptions",
    "az login --scope https://management.core.windows.net//.default", "az login --federated-token t",
    "az login --certificate cert.pem", "az login --skip-subscription-discovery", "az login -o none",
    "az login --output none", "az login --only-show-errors", "az login --debug", "az login --query '[0]'",
    "AZ login", "az Login", "azure login",
    // Shell syntax around either command.
    " gcloud auth login", "gcloud auth login ", "gcloud auth login\n", "az login\naz account show", " az login", "az login ",
    "gcloud auth login && gcloud config list", "az login; az account show", "az login || true", "az login | cat",
    "gcloud auth login > out", "az login 2>&1", "az login &", "(az login)", "{ gcloud auth login; }",
    "CLOUDSDK_CONFIG=/x gcloud auth login", "AZURE_CONFIG_DIR=/x az login", "env az login", "sudo az login",
    "command gcloud auth login", "exec az login", "/usr/local/bin/gcloud auth login", "./az login",
    "bash -c 'az login'", "sh ./login.sh", "./login.sh", "'gcloud' auth login", "\"az\" login", "a\\z login",
    "gcloud auth login\\", "az login #note", "$(echo az) login", "`echo gcloud` auth login",
  ];
  for (const command of rejected) assert.equal(recognizeCloudCliLogin(command), undefined, JSON.stringify(command));
  assert.equal(recognizeCloudCliLogin(undefined), undefined);
  assert.equal(recognizeCloudCliLogin(7), undefined);
});

await check("the fixed notices deny proof and authority and name no identifier or URL", () => {
  for (const { body } of CASES) {
    assert.match(body, /single-bang `(gcloud auth login|az login)` in this Pi session exited 0\./);
    assert.match(body, /out of model context/);
    assert.match(body, /not proof that any dependency works/);
    assert.match(body, /grants no new authority/);
    assert.match(body, /re-verify that specific dependency with its own check/);
    assert.doesNotMatch(body, /https?:|@|\[|\]/);
  }
  assert.match(GCLOUD_AUTH_LOGIN_NOTICE_BODY, /does not update application-default credentials/);
});

for (const { command, provider, body } of CASES) {
  await check(`a successful ${command} shows live output, clears it and notifies after Pi's own record`, async () => {
    const h = piHarness();
    const { result, piText } = await h.run(command);
    assert.deepEqual(result, { exitCode: 0 });
    assert.equal(piText, withheldOutputLine(provider));
    assert.ok(h.widgets.some((w) => w.key === provider.noticeType && Array.isArray(w.lines)
      && w.lines[0] === liveHeader(provider) && w.lines.some((line: string) => line.includes("RAW-CODE-CANARY"))));
    assert.deepEqual(h.showing(), []);
    assert.equal(h.sends.length, 0, "the notice must wait for the command's own record");
    await tick();
    await tick();
    assert.equal(h.sends.length, 1);
    const [{ message, options }] = h.sends;
    assert.deepEqual(options, { triggerTurn: true, deliverAs: "followUp" });
    assert.deepEqual(message, { customType: provider.noticeType, content: `ENCODED:${body}`, display: false, details: {} });
    assert.deepEqual(h.kinds, [provider.kind]);
    assert.doesNotMatch(JSON.stringify(h.sends), CANARY);
    assert.deepEqual(h.notices, [{ text: `Firstmate was notified that ${provider.label} exited 0.`, level: "info" }]);
  });
}

await check("a parked main receives a Google Cloud or Azure notice on its next prompt", async () => {
  for (const { command, provider } of CASES) {
    const h = piHarness({ away: true });
    await h.run(command);
    await tick();
    await tick();
    assert.deepEqual(h.sends.map((s) => s.options), [{ deliverAs: "nextTurn" }]);
    assert.deepEqual(h.notices, [{ text: `${provider.label} exited 0. Firstmate gets the notice with the next prompt.`, level: "info" }]);
  }
});

await check("a failed login sends nothing and keeps its output only until the next interactive input", async () => {
  for (const { command, provider } of CASES) {
    const h = piHarness({ local: fakeLocal({ exitCode: 1 }, [RAW, "ERROR: RAW-FAILURE-CANARY\n"]) });
    const { piText } = await h.run(command);
    assert.equal(piText, withheldOutputLine(provider));
    await tick();
    await tick();
    assert.deepEqual(h.sends, []);
    assert.deepEqual(h.notices, []);
    const kept = h.widgets.at(-1);
    assert.equal(kept.key, provider.noticeType);
    assert.equal(kept.lines[0], failedLoginHeader(provider, 1));
    assert.equal(kept.lines.at(-1), "ERROR: RAW-FAILURE-CANARY");
    h.handlers.get("input")({ type: "input", text: "notice", source: "extension" }, h.ctx);
    assert.deepEqual(h.showing(), [provider.noticeType]);
    h.handlers.get("input")({ type: "input", text: "hello", source: "interactive" }, h.ctx);
    assert.deepEqual(h.showing(), []);
  }
});

await check("at most one login widget shows across providers", async () => {
  const h = piHarness({ local: fakeLocal({ exitCode: 1 }) });
  await h.run("gcloud auth login");
  assert.deepEqual(h.showing(), ["fm-gcloud-auth-login"]);
  h.useShell(fakeLocal({ exitCode: 1 }));
  await h.run("az login");
  assert.deepEqual(h.showing(), ["fm-az-login"]);
  h.useShell(fakeLocal({ exitCode: 0 }));
  await h.run("aws sso login");
  assert.deepEqual(h.showing(), []);
  await tick();
  await tick();
  assert.deepEqual(h.kinds, ["aws-sso-login"]);
  // Output from two logins that run at once replaces the shown widget rather
  // than adding a second one that nothing would clear.
  const both = piHarness();
  const gcloud = heldLocal(), az = heldLocal();
  both.useShell(gcloud);
  const gcloudRun = both.bang("gcloud auth login").operations.exec("gcloud auth login", "/fixture", { onData() {} });
  both.useShell(az);
  const azRun = both.bang("az login").operations.exec("az login", "/fixture", { onData() {} });
  az.push("az output\n");
  assert.deepEqual(both.showing(), ["fm-az-login"]);
  gcloud.push("gcloud output\n");
  assert.deepEqual(both.showing(), ["fm-gcloud-auth-login"]);
  gcloud.finish(1);
  az.finish(1);
  await Promise.all([gcloudRun, azRun]);
  assert.deepEqual(both.showing(), ["fm-az-login"]);
  both.handlers.get("input")({ type: "input", text: "next", source: "interactive" }, both.ctx);
  assert.deepEqual(both.showing(), []);
});

await check("a cancelled or errored login clears the widget and sends nothing", async () => {
  for (const { command } of CASES) {
    const controller = new AbortController();
    controller.abort();
    const cancelled = piHarness({ local: fakeLocal(new Error("aborted")) });
    await assert.rejects(cancelled.run(command, { signal: controller.signal }), /aborted/);
    const errored = piHarness({ local: fakeLocal(new Error("spawn failed")) });
    await assert.rejects(errored.run(command), /spawn failed/);
    await tick();
    await tick();
    for (const h of [cancelled, errored]) {
      assert.deepEqual(h.sends, []);
      assert.deepEqual(h.showing(), []);
    }
  }
});

await check("an encoder failure tells the user instead of sending an untyped notice", async () => {
  for (const { command, provider } of CASES) {
    const h = piHarness({ encode: async () => { throw new Error("encoder unavailable"); } });
    await h.run(command);
    await tick();
    await tick();
    assert.deepEqual(h.sends, []);
    assert.deepEqual(h.notices, [{
      text: `${provider.label} exited 0, but Firstmate could not be notified: encoder unavailable. Tell Firstmate directly.`,
      level: "warning",
    }]);
  }
});

await check("double bang, other modes and near misses return no result and touch nothing", () => {
  for (const { command } of CASES) {
    const h = piHarness();
    assert.equal(h.bang(command, true), undefined);
    assert.equal(h.bang(`${command} && true`), undefined);
    for (const mode of ["rpc", "json", "print"]) assert.equal(piHarness({ mode }).bang(command), undefined);
    assert.deepEqual(h.sends, []);
    assert.deepEqual(h.notices, []);
  }
  assert.equal(piHarness().bang("gcloud auth application-default login"), undefined);
  assert.equal(piHarness().bang("az login --tenant contoso.example"), undefined);
});

await check("the real encoder types the notices as gcloud-auth-login and az-login operational inputs", async () => {
  for (const { provider, body } of CASES) {
    const encoded = await operational.encodeFirstmateOperationalInputWith(runCommandAsync, provider.kind, body);
    assert.equal(encoded, `⁣FIRSTMATE_OP: v1 ${provider.kind}: ${body}`);
    assert.equal(operational.classifyFirstmateCurrentOperationalText(encoded)?.trim(), provider.kind);
  }
});
TS
); then
  printf '%s\n' "$results" >&2
  fail 'Google Cloud and Azure CLI login notice assertions failed'
fi
while IFS=$'\t' read -r result name; do
  case "$result" in
    pass) pass "$name" ;;
    *) fail "unexpected Google Cloud and Azure CLI login notice result: $result $name" ;;
  esac
done <<< "$results"
