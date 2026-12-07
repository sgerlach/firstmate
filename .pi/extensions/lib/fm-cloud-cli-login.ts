// The Pi single-bang cloud CLI login notice: output withholding, the live
// widget and the notice to Firstmate, shared by every recognized login.
// ./fm-cloud-cli-login-providers.ts owns which commands are logins and what each
// notice says; ../fm-cloud-cli-login.ts supplies Pi's shell backend, the
// operational-input encoder and the away-posture check; docs/configuration.md
// "Pi single-bang cloud CLI login notices" owns the operator contract. Only type
// imports come from Pi, so tests run this without a Pi install.
import { homedir } from "node:os";
import { resolve } from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

export type CloudCliLoginKind = "aws-sso-login" | "gcloud-auth-login" | "az-login";

// One CLI whose recognized login this module withholds and reports.
export interface CloudCliLoginProvider {
  // The operational-input kind of the notice Firstmate receives.
  readonly kind: CloudCliLoginKind;
  // The login as the user-facing text names it, such as "AWS SSO login".
  readonly label: string;
  // The custom message type of the notice, and the key of the live widget.
  readonly noticeType: string;
}

// A recognized login command. Every field is fixed provider text or comes from
// the closed grammar the recognizer accepted; none comes from command output.
export interface RecognizedCloudCliLogin {
  readonly provider: CloudCliLoginProvider;
  // A parenthetical for the user-facing messages, or undefined for none.
  readonly summary: string | undefined;
  // The body of the operational input Firstmate receives after exit 0.
  readonly noticeBody: string;
  // The notice message's details, which Pi does not send to the model.
  readonly details: Readonly<Record<string, unknown>>;
}

// The only text Pi records, and so the only text the model sees, as the output
// of a recognized login.
export function withheldOutputLine(provider: CloudCliLoginProvider): string {
  return `Firstmate withheld this ${provider.label} output from model context; it shows live above the editor.`;
}

export function liveHeader(provider: CloudCliLoginProvider): string {
  return `${provider.label} output (live, kept out of model context):`;
}

export function failedLoginHeader(provider: CloudCliLoginProvider, exitCode: number | null): string {
  const result = exitCode === null ? "ended without an exit code" : `exited ${exitCode}`;
  return `${provider.label} ${result}. Its output stays here, out of model context, until the next input:`;
}

// Pi draws at most ten lines of a string widget and keeps the first ten, so
// the header plus this many output lines keeps the newest output visible.
export const LIVE_TAIL_LINES = 9;
const MAX_KEPT_LINES = 200;
const MAX_LINE_CHARS = 2000;
const MAX_PARTIAL_CHARS = MAX_LINE_CHARS * 4;
const ANSI_SEQUENCE = /\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(?:\x07|\x1b\\)|[@-Z\\-_])/g;
const CONTROL_CHARACTERS = /[\x00-\x08\x0b-\x1f\x7f-\x9f]/g;

// One output line as a terminal would leave it: a carriage return overwrites
// the line, and escape sequences and control characters never reach the TUI.
export function displayLine(raw: string): string {
  const withoutLineEnd = raw.replace(/\r+$/, "");
  const visible = withoutLineEnd.slice(withoutLineEnd.lastIndexOf("\r") + 1);
  return visible
    .replace(ANSI_SEQUENCE, "")
    .replace(CONTROL_CHARACTERS, "")
    .replace(/\t/g, "  ")
    .slice(0, MAX_LINE_CHARS);
}

// The raw login output, held only in memory for the live widget and bounded.
export class LiveOutput {
  private readonly decoder = new TextDecoder();
  private lines: readonly string[] = [];
  private partial = "";

  push(chunk: Uint8Array): void {
    const parts = (this.partial + this.decoder.decode(chunk, { stream: true })).split("\n");
    const rest = parts[parts.length - 1] ?? "";
    this.partial = rest.length > MAX_PARTIAL_CHARS ? rest.slice(-MAX_PARTIAL_CHARS) : rest;
    this.lines = [...this.lines, ...parts.slice(0, -1).map(displayLine)].slice(-MAX_KEPT_LINES);
  }

  tail(count: number): string[] {
    const current = this.partial ? [displayLine(this.partial)] : [];
    return [...this.lines, ...current].filter((line) => line.trim() !== "").slice(-count);
  }
}

export function liveWidgetLines(header: string, live: LiveOutput): string[] {
  return [header, ...live.tail(LIVE_TAIL_LINES)];
}

// The structural subset of Pi's BashOperations this module needs.
export interface ShellOperations {
  exec(
    command: string,
    cwd: string,
    options: {
      onData: (data: Buffer) => void;
      signal?: AbortSignal;
      timeout?: number;
      env?: NodeJS.ProcessEnv;
    },
  ): Promise<{ exitCode: number | null }>;
}

export type CloudCliLoginOutcome =
  | { kind: "succeeded" }
  | { kind: "failed"; exitCode: number | null }
  | { kind: "cancelled" }
  | { kind: "errored"; message: string };

export interface WithheldLoginHooks {
  onLive(live: LiveOutput): void;
  onOutcome(outcome: CloudCliLoginOutcome, live: LiveOutput): void;
}

function callHook(hook: () => void): void {
  try {
    hook();
  } catch {
    // A display or notice failure must not change the command's own result.
  }
}

// Runs the login through `local` and gives Pi only `withheldLine`. The raw
// output goes to the live widget hooks; Pi's result, exit code and
// cancellation stay exactly those of `local`.
export function withheldLoginOperations(
  local: ShellOperations,
  withheldLine: string,
  hooks: WithheldLoginHooks,
): ShellOperations {
  return {
    async exec(command, cwd, options) {
      const live = new LiveOutput();
      options.onData(Buffer.from(withheldLine));
      const onData = (data: Buffer): void => {
        live.push(data);
        callHook(() => hooks.onLive(live));
      };
      try {
        const result = await local.exec(command, cwd, { ...options, onData });
        const outcome: CloudCliLoginOutcome =
          result.exitCode === 0 && !options.signal?.aborted
            ? { kind: "succeeded" }
            : { kind: "failed", exitCode: result.exitCode };
        callHook(() => hooks.onOutcome(outcome, live));
        return result;
      } catch (error) {
        const outcome: CloudCliLoginOutcome = options.signal?.aborted
          ? { kind: "cancelled" }
          : { kind: "errored", message: error instanceof Error ? error.message : String(error) };
        callHook(() => hooks.onOutcome(outcome, live));
        throw error;
      }
    },
  };
}

// Pi expands a leading "~" in its shellPath setting before it starts a
// single-bang command, and pi.getSettings() returns the setting unexpanded.
export function expandShellPath(
  value: unknown,
  home: string = homedir(),
  platform: NodeJS.Platform = process.platform,
): string | undefined {
  if (typeof value !== "string" || value === "") return undefined;
  if (value === "~") return home;
  if (value.startsWith("~/") || (platform === "win32" && value.startsWith("~\\"))) {
    return resolve(home, value.slice(2));
  }
  return value;
}

export interface CloudCliLoginNoticeDeps {
  // The recognized login for the whole command after the single "!", if any.
  recognize(command: unknown): RecognizedCloudCliLogin | undefined;
  // Pi's own local shell backend for the given shellPath setting.
  createLocalShell(shellPath: string | undefined): ShellOperations;
  // The operational input of `kind` that carries `body`.
  encodeNotice(kind: CloudCliLoginKind, body: string): Promise<string>;
  // True while the away-posture record parks main.
  awayPostureActive(): boolean;
}

function exitedZero(login: RecognizedCloudCliLogin): string {
  const summary = login.summary === undefined ? "" : ` (${login.summary})`;
  return `${login.provider.label} exited 0${summary}`;
}

export function registerCloudCliLoginNotices(pi: ExtensionAPI, deps: CloudCliLoginNoticeDeps): void {
  // At most one login widget shows at a time; this is where it shows.
  let shown: { ctx: ExtensionContext; key: string } | undefined;

  function showWidget(
    ctx: ExtensionContext,
    provider: CloudCliLoginProvider,
    header: string,
    color: "muted" | "warning",
    live: LiveOutput,
  ): void {
    let styledHeader = header;
    try {
      styledHeader = ctx.ui.theme.fg(color, header);
    } catch {
      // Without a theme the header stays plain text.
    }
    if (shown && shown.key !== provider.noticeType) clearWidget();
    shown = { ctx, key: provider.noticeType };
    ctx.ui.setWidget(provider.noticeType, liveWidgetLines(styledHeader, live));
  }

  function clearWidget(): void {
    const current = shown;
    shown = undefined;
    try {
      current?.ctx.ui.setWidget(current.key, undefined);
    } catch {
      // A replaced session already dropped its widgets.
    }
  }

  async function notifyFirstmate(ctx: ExtensionContext, login: RecognizedCloudCliLogin): Promise<void> {
    try {
      const content = await deps.encodeNotice(login.provider.kind, login.noticeBody);
      const message = { customType: login.provider.noticeType, content, display: false, details: login.details };
      // A parked main opens no turn; the notice rides the next prompt instead.
      if (deps.awayPostureActive()) {
        pi.sendMessage(message, { deliverAs: "nextTurn" });
        ctx.ui.notify(`${exitedZero(login)}. Firstmate gets the notice with the next prompt.`, "info");
      } else {
        pi.sendMessage(message, { triggerTurn: true, deliverAs: "followUp" });
        ctx.ui.notify(`Firstmate was notified that ${exitedZero(login)}.`, "info");
      }
    } catch (error) {
      const reason = error instanceof Error ? error.message : String(error);
      callHook(() =>
        ctx.ui.notify(
          `${exitedZero(login)}, but Firstmate could not be notified: ${reason}. Tell Firstmate directly.`,
          "warning",
        ),
      );
    }
  }

  function finishLogin(
    ctx: ExtensionContext,
    login: RecognizedCloudCliLogin,
    outcome: CloudCliLoginOutcome,
    live: LiveOutput,
  ): void {
    if (outcome.kind === "failed") {
      showWidget(ctx, login.provider, failedLoginHeader(login.provider, outcome.exitCode), "warning", live);
      return;
    }
    clearWidget();
    // Pi appends the command's own record after exec resolves; deliver after it.
    if (outcome.kind === "succeeded") setTimeout(() => void notifyFirstmate(ctx, login), 0);
  }

  pi.on("user_bash", (event, ctx) => {
    if (event.excludeFromContext) return undefined;
    if (ctx.mode !== "tui") return undefined;
    clearWidget();
    const login = deps.recognize(event.command);
    if (!login) return undefined;
    // From here a throw blocks the command rather than letting its raw output
    // reach model context through Pi's default single-bang path.
    const local = deps.createLocalShell(expandShellPath(pi.getSettings().shellPath));
    return {
      operations: withheldLoginOperations(local, withheldOutputLine(login.provider), {
        onLive: (live) => showWidget(ctx, login.provider, liveHeader(login.provider), "muted", live),
        onOutcome: (outcome, live) => finishLogin(ctx, login, outcome, live),
      }),
    };
  });

  pi.on("input", (event) => {
    if (event.source === "interactive") clearWidget();
  });

  pi.on("session_shutdown", () => clearWidget());
}
