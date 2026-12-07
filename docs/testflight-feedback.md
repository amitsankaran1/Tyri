# TestFlight tester tickets and local pickup

Testers file bugs from inside TestFlight builds straight into the [Tyri Backlog](https://app.notion.com/p/42716e0e0e3a81c98529faa798a65b23) (`collection://42716e0e-0e3a-8169-81fd-000ba3534206`). A local Claude Code routine picks up the tickets marked for immediate work and delivers each fix as a PR under [iOS delivery](ios-delivery.md).

## In the app

- **Entry point:** a ladybug **Report a problem** button at the leading edge of the Focus and Lists toolbars. It appears in DEBUG builds and in TestFlight builds (`AppTransaction.environment` is `sandbox` or `xcode`), never in App Store builds.
- **Capture:** tapping the button snapshots the key window *before* presenting `FeedbackTicketSheet` (`Tyri/Views/FeedbackTicketSheet.swift`). The tester can replace the screenshot through `PhotosPicker`, remove it, or attach one if none was captured.
- **Fields:** Title (required), Details (optional) and **Start work immediately** (on by default). There is no Owner picker.
- **Routing (`Tyri/Services/BacklogTicket.swift`):**
  - Toggle on files `Status = Next`; toggle off files `Status = Inbox`.
  - `Owner = Grok Bot` is set behind the scenes. Grok Bot is the agent owner already used for Tyri bug tickets, and Owner's options are `Amit`, `Grok Bot`, `Dot`, `Muse` and `Other`.
  - `PR` is left empty.
- **Page body:**
  1. The details paragraph.
  2. `Submitted from Tyri TestFlight · vX.Y (N) · iOS …`
  3. The screenshot, as an `image` block of type `file_upload`.
- **Upload (`Tyri/Services/NotionBacklogClient.swift`):** Notion API `2025-09-03`. The client calls `POST /v1/file_uploads` (single part, `image/jpeg`), then `POST /v1/file_uploads/{id}/send` (multipart), then `POST /v1/pages` with a `data_source_id` parent.
- **Credentials:** Settings → **Tester feedback** saves, replaces or removes the Notion integration token. The token lives in the iOS Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, service `name.amitsankaran.Block.feedback`) and is never written to UserDefaults, Git or logs. The data source ID comes pre-filled. The integration must be connected to the Tyri Backlog in Notion.

`Tests/FeedbackTicketQA` checks the exact request payloads, and `TyriUITests/FeedbackTicketTests` covers the sheet and settings in the simulator. A live upload needs a real token on a device.

## Pickup routine

Run it from a Claude Code session in the main checkout three times a day (about 9:00, 14:00 and 19:00 local; cron `7 9,14,19 * * *`) with the prompt below. With fewer runs, each run works through every qualifying ticket, oldest first. A session cron lives only as long as its Claude Code session and expires after 30 days, so re-arm it after restarting.

> **Tyri TestFlight ticket pickup.**
>
> 1. **Query.** Query `collection://42716e0e-0e3a-8169-81fd-000ba3534206` for rows with `Status = 'Next'`, `Owner = 'Grok Bot'`, an empty `PR`, and `createdTime` at or after `2026-12-06`. Fetch each candidate page. Only take pages whose body contains `Submitted from Tyri TestFlight`. Never take Amit-owned or older backlog rows. If nothing qualifies, stop and report "no new tickets".
> 2. **Claim.** Work through qualifying tickets oldest first, one at a time. If a branch `testflight/tsk-<ID>-*` or an open PR for that ticket already exists on `amitsankaran1/Tyri`, skip it.
> 3. **Read.** Read the title, the details and the build line. Download the attached screenshot (fetch with `include_file_urls`, or use `get_file_download_urls`) into the session scratchpad and look at it. Follow `AGENTS.md`, `docs/agent-workflow.md` and `docs/ios-delivery.md`.
> 4. **Fix.** Create an isolated worktree from current `origin/main` on branch `testflight/tsk-<ID>-<slug>`. Reproduce the problem where the simulator allows it. Make the smallest fix within the ticket's scope. Add or extend a deterministic harness or UI test.
> 5. **Verify.** Run `bash scripts/check.sh`, the simulator build, and the relevant `TyriUITests` with an explicit simulator UDID and a separate DerivedData path. Inspect screenshots of any changed UI. Never weaken tests or change signing/release settings to get a green result.
> 6. **Deliver.**
>    - Update `release/WhatToTest.txt` when app behavior changes.
>    - Commit with a present-tense message that names the ticket, push, and open one PR to `main` using the repository PR template.
>    - Set the ticket's `PR` property to the PR URL, which removes it from pickup. Add a Notion comment with the checks run and what still needs device acceptance.
>    - Leave `Status = Next`. Never merge: Amit approves the named revision, and required PR checks must pass for the latest commit.
> 7. **Follow up.** If PR checks fail, read the actual logs and fix within scope on the same PR. If they fail repeatedly or the scope changes, add a comment asking for human review and stop.
> 8. **Blocked.** If a ticket is not actionable (unclear, needs a physical device, or needs a product decision), comment on it with the specific question and set `Status = Inbox` so it is not retried.

## Device acceptance

- With a token saved on the device, file one ticket with Start work immediately on and one with it off.
- Confirm `Next`/`Inbox`, `Owner = Grok Bot`, the build line and the embedded screenshot in Notion.
- Confirm the button does not appear in an App Store build.
