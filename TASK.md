# Tasks

## Local review batches

- Work through two original requirements at a time, update the local application and show its actual appearance/behavior for review.
- First batch: tasks 1 and 2. Fixes are installed, but Claude native login is absent and the historical switch incident remains unproven; keep both tasks open.
- Preserve account selections and user agent processes during local updates.

## Combined user acceptance after design

- Exercise the local app transitions and Codex/Claude switching, quota identity and saved conversation resume jointly with the user.
- Continue technical stages without blocking on user acceptance. After design, jointly exercise Stage 1 switching/recovery and Stage 2 account import, second login, removal and reimport.
- After design, also verify agent state, process/log binding, message timestamps and work-duration provenance through the final interface.
- After design, verify enabled-provider setup rows, ten account badges, quota reasons/counts and reset transitions; permission persistence remains dependent on a stable signing identity and authorized installation.
- Track automated implementation separately from user-confirmed behavior.


## Follow-ups from the 2.3.0 update work

- Stop the session engine from being listed as a second "AI Fleet" application. `fleet-session-engine` sits in `Contents/MacOS` and uses AppKit and Scripting Bridge, so macOS registers it with the app's bundle identifier (`lsappinfo list` shows two entries). An Apple event addressed to that identifier can land at the engine, which never answers (-1712). Updates no longer depend on it since 2.3.0, but anything else that asks AI Fleet by identifier still can miss. Check the iTerm2 bridge live after any change to where or how the engine runs.
- Offer "Update to X.Y.Z" in the menu footer when a newer release exists. One click downloads that release's installer, verifies it and runs it detached; the installer already asks the app to quit, replaces it, starts it, checks the start and goes back if it fails. Not built; the earlier in-app updater was removed.
