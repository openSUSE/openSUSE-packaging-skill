# OBS API token authentication

Client-side contract for authenticating to the Open Build Service with a
general API token instead of a username and password. The server side is
implemented alongside this contract as a draft in open-build-service
(`Token::APIToken`: `Authorization: Bearer` authentication, SHA256-hashed
secret storage, optional expiry, web UI plus API issuance/revocation —
a draft branch in a fork of open-build-service); this document
fixes what the client — `geectl`, scripts, and agents — must do so both sides
stay aligned.

## Token model

- A general API token is a bearer credential: whoever holds it can act as
  the account that created it, across the whole API.
- It is distinct from the operation-scoped trigger tokens `geectl remote create-token` manages
  (`rebuild`, `release`, `service`, `workflow`): single-operation triggers, not a login
  replacement, and this document does not change them.
- Tokens are created and revoked in the OBS web UI; the client never mints
  them.

## Credential precedence

Precedence, the env-var names and the `--instance` flag are `references/geectl-usage.md` (intro):
the first configured source wins, the config file holds endpoints only and refuses
credential-shaped keys, and `geectl config show` reports credential status, never a secret value.

One rule binds an agent: the interactive prompt is humans-only — never block on it; fail with
"no OBS credential configured" instead.

## Auth transport

The token travels as an HTTP `Authorization: Bearer` header. A `401` means invalid or expired:
report it and stop — **never** silently fall back to the password, which hides a revoked token.

## Refresh

Tokens may carry an expiry. Where the server issues expiring tokens with a
refresh mechanism, the client refreshes proactively ahead of expiry and
stores the new token back into the source it came from — with one exception:
a token injected via `GEECTL_OBS_APIKEY_<ALIAS>` is never written to disk; the caller
re-injects the fresh value. The refresh endpoint itself is server-side; the
client contract is only: refresh early, update the same store, never persist
an environment-provided token.

## Agent rules

- Never print, log, or echo a token — not in `--debug` output, not in
  transcripts, not in error messages.
- Never pass a token as a command-line argument: it is visible in the
  process list. Environment variable only — never a config file: geectl's config refuses credential-shaped keys.
- A file holding a credential must be mode `0600` and must never be committed
  to any repository.
- Tokens never appear in SR messages, comments, `.changes` entries, commit
  messages, or URLs.
- On suspected exposure: revoke the token in the web UI and generate a new
  one; do not keep using it "just this once".

## Migration

Once the server supports tokens, prefer them over passwords everywhere a
choice exists. Keep the username/password path for API instances that do not
offer tokens yet — do not remove it pre-emptively.
