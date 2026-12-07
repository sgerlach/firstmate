// Which single-bang commands are cloud CLI logins, and what Firstmate is told
// after each one exits 0. ./fm-cloud-cli-login.ts owns the withholding, the
// live widget and the delivery; docs/configuration.md "Pi single-bang cloud CLI
// login notices" owns the operator contract.
//
// Each recognizer matches the whole command exactly as Pi passes it after the
// single "!" prefix. Any other argument or flag, an environment prefix, a
// path-qualified CLI, quoting, expansion, redirection, a pipeline, a command
// list or a newline leaves the command unrecognized, and an unrecognized
// command runs exactly as it does without this extension.
import type { CloudCliLoginProvider, RecognizedCloudCliLogin } from "./fm-cloud-cli-login.ts";

const GAP = "[ \\t]+";

export const AWS_SSO_LOGIN: CloudCliLoginProvider = {
  kind: "aws-sso-login",
  label: "AWS SSO login",
  noticeType: "fm-aws-sso-login",
};

export const GCLOUD_AUTH_LOGIN: CloudCliLoginProvider = {
  kind: "gcloud-auth-login",
  label: "Google Cloud CLI login",
  noticeType: "fm-gcloud-auth-login",
};

export const AZ_LOGIN: CloudCliLoginProvider = {
  kind: "az-login",
  label: "Azure CLI login",
  noticeType: "fm-az-login",
};

export type AwsSsoSelector =
  | { kind: "profile"; name: string }
  | { kind: "sso-session"; name: string }
  | { kind: "none" };

// Only the bare AWS login and one named selector match.
const AWS_SELECTOR_NAME = "[A-Za-z0-9_][A-Za-z0-9._@+-]{0,63}";
const AWS_SSO_LOGIN_COMMAND = new RegExp(
  `^aws${GAP}sso${GAP}login(?:${GAP}(--profile|--sso-session)(?:=|${GAP})(${AWS_SELECTOR_NAME}))?$`,
);

export function recognizeAwsSsoLogin(command: unknown): AwsSsoSelector | undefined {
  if (typeof command !== "string") return undefined;
  const match = AWS_SSO_LOGIN_COMMAND.exec(command);
  if (!match) return undefined;
  const [, flag, name] = match;
  if (flag === undefined || name === undefined) return { kind: "none" };
  return flag === "--profile" ? { kind: "profile", name } : { kind: "sso-session", name };
}

// The selector as the user typed it. "none" never names a profile: the AWS
// CLI resolves its own default, and this module does not guess which one.
export function describeAwsSsoSelector(selector: AwsSsoSelector): string {
  switch (selector.kind) {
    case "profile":
      return `profile "${selector.name}"`;
    case "sso-session":
      return `SSO session "${selector.name}"`;
    case "none":
      return "no --profile or --sso-session selector";
  }
}

export function awsSsoLoginNoticeBody(selector: AwsSsoSelector): string {
  return [
    `AWS SSO login notice: a user-entered single-bang \`aws sso login\` in this Pi session exited 0 (${describeAwsSsoSelector(selector)}).`,
    "Pi kept its raw output, browser URL and login code out of model context.",
    "Exit 0 is not proof that any dependency works, and this notice grants no new authority.",
    "If work was blocked on AWS SSO, re-verify that specific dependency with its own check before you treat it as fixed.",
  ].join("\n");
}

// Only the bare commands match for Google Cloud and Azure. An account, tenant,
// subscription or credential file would name an identifier or a secret; Pi
// gives a single-bang command no keyboard input, so the code-paste flows
// cannot finish; and application-default credentials are out of scope. Their
// notices are therefore fixed text.
const GCLOUD_AUTH_LOGIN_COMMAND = new RegExp(`^gcloud${GAP}auth${GAP}login$`);
const AZ_LOGIN_COMMAND = new RegExp(`^az${GAP}login$`);

export const GCLOUD_AUTH_LOGIN_NOTICE_BODY = [
  "Google Cloud CLI login notice: a user-entered single-bang `gcloud auth login` in this Pi session exited 0.",
  "Pi kept its raw output, browser URL and account details out of model context.",
  "Exit 0 is not proof that any dependency works, and this notice grants no new authority.",
  "A bare `gcloud auth login` does not update application-default credentials, which client libraries and many tools use instead.",
  "If work was blocked on Google Cloud credentials, re-verify that specific dependency with its own check before you treat it as fixed.",
].join("\n");

export const AZ_LOGIN_NOTICE_BODY = [
  "Azure CLI login notice: a user-entered single-bang `az login` in this Pi session exited 0.",
  "Pi kept its raw output, browser URL, device code and account details out of model context.",
  "Exit 0 is not proof that any dependency works, and this notice grants no new authority.",
  "If work was blocked on Azure CLI credentials, re-verify that specific dependency with its own check before you treat it as fixed.",
].join("\n");

export function recognizeCloudCliLogin(command: unknown): RecognizedCloudCliLogin | undefined {
  if (typeof command !== "string") return undefined;
  const selector = recognizeAwsSsoLogin(command);
  if (selector) {
    return {
      provider: AWS_SSO_LOGIN,
      summary: describeAwsSsoSelector(selector),
      noticeBody: awsSsoLoginNoticeBody(selector),
      details: { selector },
    };
  }
  if (GCLOUD_AUTH_LOGIN_COMMAND.test(command)) {
    return { provider: GCLOUD_AUTH_LOGIN, summary: undefined, noticeBody: GCLOUD_AUTH_LOGIN_NOTICE_BODY, details: {} };
  }
  if (AZ_LOGIN_COMMAND.test(command)) {
    return { provider: AZ_LOGIN, summary: undefined, noticeBody: AZ_LOGIN_NOTICE_BODY, details: {} };
  }
  return undefined;
}
