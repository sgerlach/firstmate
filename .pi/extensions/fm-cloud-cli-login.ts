// Firstmate notice for Pi's interactive single-bang cloud CLI logins.
//
// A recognized `!aws sso login`, `!gcloud auth login` or `!az login` runs
// through Pi's own local shell backend, but Pi records only a fixed
// withheld-output line, so the raw output, browser URL, login code and account
// details never reach model context, compaction or branch summaries. The raw
// output is shown live in a widget above the editor and is never written to
// the session. After exit 0, Firstmate receives a typed operational input that
// carries no command output. A failed, cancelled or errored login sends
// nothing. `!!`, unrecognized commands, non-interactive modes, task workers and
// model tool calls are untouched.
// lib/fm-cloud-cli-login-providers.ts owns which commands are logins and what
// each notice says, lib/fm-cloud-cli-login.ts owns the rest of the behavior,
// and docs/configuration.md "Pi single-bang cloud CLI login notices" owns the
// operator contract.
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { createLocalBashOperations, type ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { runCommandAsync } from "./lib/fm-async-exec.ts";
import { afkPostureRecordPresent } from "./lib/fm-branch-dispatch.ts";
import { registerCloudCliLoginNotices } from "./lib/fm-cloud-cli-login.ts";
import { recognizeCloudCliLogin } from "./lib/fm-cloud-cli-login-providers.ts";
import { encodeFirstmateOperationalInputWith } from "./lib/fm-operational-input.ts";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "../..");
const fmHome = process.env.FM_HOME || process.env.FM_ROOT_OVERRIDE || root;
const state = process.env.FM_STATE_OVERRIDE || `${fmHome}/state`;

export default function (pi: ExtensionAPI): void {
  // A task worker is not Firstmate; its single-bang commands keep stock Pi behavior.
  if (process.env.FM_TASK_ID || process.env.FM_TASK_INBOX) return;
  registerCloudCliLoginNotices(pi, {
    recognize: recognizeCloudCliLogin,
    createLocalShell: (shellPath) => createLocalBashOperations({ shellPath }),
    encodeNotice: (kind, body) => encodeFirstmateOperationalInputWith(runCommandAsync, kind, body),
    awayPostureActive: () => afkPostureRecordPresent(state),
  });
}
