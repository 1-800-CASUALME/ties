# Manual test checklist

The things that can only be checked by a person, grouped by the screen they belong to. Walk the
whole list before tagging a release; walk the affected sections before opening a pull request.

**Before you start**

- [ ] `make test` passes and `make build` finishes with zero warnings.
- [ ] To test the wizard from scratch, reset state first:
      `defaults delete com.asim.ties` and
      `rm -rf ~/Library/Application\ Support/Ties` (this deletes the database — back it up first).
- [ ] `make run` launches the app.
- [ ] Never walk this list on a copy that still holds somebody's real address book unless that
      somebody is you and you meant to.

## Install

- [ ] On a Mac with Xcode and Homebrew, the `curl … | bash` line in the README builds, installs
      to `/Applications`, and its last lines say how the app was signed (your Apple Development
      certificate, or ad-hoc) and that it is not notarized.
- [ ] Run it again: it updates the cached source instead of cloning, and replaces the app.
- [ ] With Ties running, it stops before replacing anything and says to quit Ties first.
- [ ] `TIES_INSTALL_DIR="$HOME/Applications" make install` installs there instead.
- [ ] The installed app opens with a double-click: no Gatekeeper dialog, because a build made on
      this Mac carries no quarantine flag (`xattr -l /Applications/Ties.app` shows none).
- [ ] Signed with an Apple Development certificate, a second `make install` keeps the Contacts
      and Full Disk Access grants; ad-hoc, it asks again.

## Welcome

- [ ] The window opens on Welcome with the app icon, title and the three Scan / Research / Find
      labels.
- [ ] The icon animates in at launch.
- [ ] Return advances to the next step.

## Access

- [ ] **Grant Access** shows the system contacts prompt.
- [ ] After granting, the contact count appears with a green checkmark.
- [ ] Back returns to Welcome with a reverse push animation.
- [ ] If access is denied: **Open System Settings** opens the Contacts privacy pane, and
      **Import .vcf…** imports a vCard file instead.

## Sources

- [ ] Four rows — Contacts, Messages, WhatsApp, Mail — each with the real app icon, a status glyph
      and a toggle. **Continue** is enabled even with every toggle off.
- [ ] Contacts is ready without any extra permission.
- [ ] Without Full Disk Access, Messages, WhatsApp and Mail show an orange lock and "Needs Full
      Disk Access", and **Open Privacy Settings** opens Privacy & Security › Full Disk Access.
- [ ] Granting it there and coming back turns those rows green (macOS may ask to quit and reopen
      Ties first); revoking it turns them back to the lock.
- [ ] With WhatsApp not installed, its row is a gray `minus.circle` and "Not installed", and its
      toggle changes nothing. Same for Mail on a Mac that has never opened Mail.
- [ ] A mailbox too big to scan without Spotlight shows the Mail row's error state rather than
      sitting on "ready" and finding nothing.
- [ ] The research screen names the source stages first ("Reading your chats with Sara…"), then
      the web ones. A source left off produces no stage of its own.
- [ ] Turning every source off still researches people, from the web alone.
- [ ] Settings › Sources shows the same four rows, and **Collect again** re-runs collection for
      everyone with a progress pill.
- [ ] Review rows show "Known as" chips: the nickname, the WhatsApp display name, or the name
      other people use for them in your chats, plus the honorific where one was used ("Dr", "د.").
      A `link` chip appears where a link the person shared themselves verified the candidate.
- [ ] The chips match what was collected:
      `sqlite3 ~/Library/Application\ Support/Ties/ties.sqlite 'select aliases,honorifics,titles,companies,sources from signal limit 5'`
- [ ] Nothing was written to a source: the modification dates of `~/Library/Messages/chat.db` and
      WhatsApp's `ChatStorage.sqlite` are unchanged after a full run.

## Select

- [ ] People are in four tiers — Close, Known, Silent, Thin — strongest tie first within each;
      Close and Known are selected, Silent and Thin are off and collapsed.
- [ ] Changing "talked in the last 90 days", or switching on "include people I've never talked
      to", redraws the tiers live.
- [ ] Two cards for the same person (same phone, same email, or same name and employer) show as
      one row with a group chip; splitting the group shows them apart, and stays split.
- [ ] The Research button counts what it will do, and with Lookup set up shows roughly how long
      and how many lookups.
- [ ] Contacts with a photo show it; the rest show a monogram.
- [ ] Typing a name filters the list.
- [ ] Typing digits (for example `0501`) filters by phone number.
- [ ] **Select All** toggles every visible row and the footer count updates.
- [ ] Return advances only when at least one person is selected.

## Scan

Use 5–10 real contacts for this section.

- [ ] The progress caption names the person currently being researched and the completed/total
      count.
- [ ] Pause and resume work; cancel stops the run.
- [ ] Rows show a shimmering placeholder until that person is done, then a confidence pill.
- [ ] **Continue with partial results** appears once at least one person has finished.

**A refused key** — Settings › Research › Tavily (or Exa), with a key that is deliberately wrong:

- [ ] **Test** beside the key says "That key was refused." and the engine's dot turns red. A key
      pasted with a trailing space is refused the same way. A good key says "Working — N results".
- [ ] Researching with the bad key anyway: within the first three people the banner reads
      "Tavily refused your key. Searching DuckDuckGo instead.", with a **Settings…** button.
- [ ] When the run ends the wizard does not move on. It shows the refusal, a sentence saying
      everyone was still searched on DuckDuckGo, **Fix the Key…** and **Continue**.
- [ ] The people researched before the banner appeared have web results too (their Review
      popover lists pages a web search found), not only GitHub and Gravatar.
- [ ] Picking Exa in the engine menu after that runs only for whoever was left failed, if anyone.
- [ ] **Continue with partial results** during such a run moves on without stopping again.
- [ ] Refreshing one person in the main window with the bad key finishes and then says the key
      was refused; the dot in Settings is red.

## Review

- [ ] Each row shows a confidence pill, and a "2" badge where there is more than one candidate.
- [ ] The `info.circle` popover lists the pages found, with title, snippet and a working link.
- [ ] The refresh button re-runs the scan for that person only.
- [ ] People with at least one candidate are pre-selected for extraction.
- [ ] The deck deals the unsure people one card at a time: → accepts, ← rejects, ↓ or space
      skips to the end, ⌘Z undoes the last answer (up to ten), Escape closes the deck.

## Candidate picker

- [ ] The sheet shows each candidate with an avatar, headline, company, location, confidence pill
      and evidence chips.
- [ ] Choosing one candidate marks the others rejected. Verify with:
      `sqlite3 ~/Library/Application\ Support/Ties/ties.sqlite 'select displayName,status,score from candidate'`
- [ ] **None of these** rejects all of them.

## Provider

- [ ] Every tile renders its logo, grouped by tier with dividers.
- [ ] Providers detected on this Mac show a green dot.
- [ ] Apple Intelligence is pre-selected when it is available on this Mac, otherwise Gemini.
- [ ] Entering a wrong Groq key and pressing Continue shows an inline error under the tile.
- [ ] A valid key (or an available on-device/CLI provider) validates and advances.
- [ ] Anthropic shows Fast `claude-haiku-5-5` and Smart `claude-sonnet-5-5`; the menu beside
      Smart offers `claude-opus-5-5`, and choosing it fills the field.
- [ ] Turning "Use a smaller model where it's easy" off leaves one field, **Model**, showing the
      smart model.
- [ ] OpenRouter shows a single **Model** field with its free model, and the menu offers
      `openrouter/free`.

## Extract

- [ ] The progress caption advances through the selected people.
- [ ] Occupations fill into the rows as each profile arrives (checked with Apple Intelligence
      on-device).

## Done

- [ ] The three counts — profiles, unsure, nothing found — match what the run produced.
- [ ] **Review unsure** goes back to Review filtered to the unsure people.
- [ ] **Start searching** closes the wizard and opens the main window.

## Main window

- [ ] Three columns: sidebar, people list, detail.
- [ ] Typing in the search field filters the list as you type.
- [ ] `?growth`, or typing a question and pressing Return, ranks people by relevance with the
      matching phrases highlighted in the "why" line.
- [ ] Selecting a person shows the detail pane; the avatar animates between the row and the header.
- [ ] The sidebar filters (All, Researched, Unsure, Manual) each show the right people.

## Dashboard

The toolbar's density control and the three things it switches between. None of this can be
checked by a test, so walk the whole section on a real database with at least twenty researched
people, one person with no profile yet, one with no phone and no email, and one with two numbers.

**The density control**

- [ ] Three segments in the toolbar — list, grid, portrait — switch the middle of the window
      between Compact, Gallery and Discover.
- [ ] Hovering each segment shows its name; VoiceOver reads the same three names, and the control
      itself reads as "How people are shown" with the chosen one as its value.
- [ ] The chosen density survives quitting and relaunching.
- [ ] The search field stays in the toolbar in all three, and typing narrows all three to the same
      people. Digits (for example `0501`) narrow by phone number in all three.
- [ ] A smart list or a sidebar filter chosen in one density shows the same people in the other
      two.

**Gallery**

- [ ] Each card shows the avatar, the name, occupation · company, two lines of summary, company
      and can-help-with chips, and the sites the research read — and nothing that isn't already on
      the detail view.
- [ ] The summary ends in a fade, not an ellipsis. At a large accessibility text size (System
      Settings › Accessibility › Display › Text size) the fade still falls after a line rather
      than through one, and the card still holds its chips.
- [ ] A person with no profile yet draws a card with their name and whatever Contacts knows,
      rather than an empty box.
- [ ] A fact the sources do not support keeps the dotted underline on its chip, with the reason in
      the tooltip.
- [ ] The confidence pill appears only on people whose match is unsure, not on every card.
- [ ] A person researched in the last day shows a `sparkle` beside their name, faded in once.
- [ ] Hovering a card lifts it two points, deepens its shadow and fades in the four action
      buttons. Clicking one of those buttons acts on that person; clicking the name or the
      whitespace selects them and shows them in the detail pane.
- [ ] The window drags wider than 1000 × 640 — it is no longer pinned to its content — and the
      grid gains columns as it goes: about three at 1000pt of grid width, about five at 1800pt.
      Full screen shows more people, not wider whitespace.

**Discover**

- [ ] With nothing typed, the feed leads with the people you haven't talked to in months, then
      whoever was researched today, then whoever's match is still unsure.
- [ ] Typing a plain name shows that person, rather than "Research someone and they show up here".
      Try three different names, including someone researched, recently messaged and settled.
- [ ] Asking a question and pressing Return reorders the feed so the answers come first.
- [ ] Scrolling snaps card to card rather than drifting between them.
- [ ] Each card carries the whole summary, every chip, the sources as rows with their site names,
      and the four actions at pointer size.
- [ ] With everyone filtered out, the empty state reads "Research someone and they show up here."

**Actions on a card and on a row**

- [ ] Compact rows show a right-aligned "3 weeks ago" stamp, worded exactly as the detail view's
      Relationship line words it.
- [ ] Hovering a compact row swaps the stamp for the four buttons; clicking one acts on that
      person, and clicking the name still selects the row.
- [ ] **WhatsApp** opens `wa.me` for that person's number — in the WhatsApp app if it is
      installed, in the browser if it isn't.
- [ ] A person with no phone and no email has all four buttons greyed out, never missing, and each
      tooltip names what is absent ("No phone number saved for …", "No email address saved for …",
      "No international number saved for …").
- [ ] A person whose number has no country code has Call and Message enabled and WhatsApp greyed
      out.
- [ ] Control-clicking an action on a person with two numbers lists both, labelled the way the
      detail view labels them, and picking the second one uses the second one.

**Presentation mode**

- [ ] ⌃⌘F hides the sidebar, the people list, the search field and the toolbar, leaving the feed
      alone on the window.
- [ ] ⌃⌘F again, and Escape, both leave it — and the toolbar, the density control and the search
      field are all back afterwards.
- [ ] It sits in the View menu next to Enter Full Screen, and is greyed out before setup has been
      finished.

**Reduce Motion** (System Settings › Accessibility › Display › Reduce motion, on)

- [ ] Hovering a gallery card no longer lifts it; the action buttons still appear, without
      animating.
- [ ] Hovering a compact row swaps the stamp for the buttons outright rather than cross-fading.
- [ ] Filtering, asking and switching density redraw without cards sliding, and the sparkle
      appears without fading in.
- [ ] The feed still scrolls and still snaps — that is the system's own scrolling, and it stays.

## Person detail

- [ ] **Call** opens FaceTime and **Message** opens Messages with the right number.
- [ ] **Mail** opens a new message to the right address.
- [ ] **Share** shows the system share picker with a vCard containing the researched note.
- [ ] Control-clicking an action with several phones or emails lists all of them.
- [ ] The Researched section shows can-help-with capsules, and the link icon on a fact opens its
      source page.
- [ ] A note typed in **Yours** is still there after quitting and relaunching.
- [ ] **Refresh** re-runs the scan and extraction for that person with a progress pill.

## AI

Needs a provider configured. Walk it once with Apple Intelligence on-device, then repeat the last
two checks with a cloud provider.

- [ ] Review: a `sparkle` chip with a one-line reason appears only on people with more than one
      candidate, or one weak one — never on a person whose candidate was accepted automatically.
- [ ] The chip picks; it does not accept. The row stays unsure until you choose in the candidate
      picker, where the same reason shows on the row the AI picked.
- [ ] The Review footer shows the judge's progress while it runs, and the screen stays usable.
- [ ] Sidebar: smart lists appear under a `sparkle` header after extraction, each with its own
      icon, and selecting one shows the people in it.
- [ ] The refresh button rebuilds the lists; a list of one person never appears.
- [ ] Ask: typing a question and pressing Return shows the expansion as chips under the field
      within about two seconds. With no provider, or a slow one, the search still runs on what you
      typed.
- [ ] Removing a chip re-runs the search without that term, and the results change.
- [ ] Person detail: **Draft** opens the popover, asks what you need, and comes back with a short
      message.
- [ ] **Messages** opens Messages with the right person and the text prefilled, **WhatsApp** opens
      WhatsApp with the text prefilled, **Mail** opens a new mail with the text in the body.
      Nothing is sent by Ties in any of the three.
- [ ] A fact the sources do not support has a dotted underline and a `questionmark.circle` help
      reading "Not found in the sources"; the supported facts are plain.
- [ ] Person detail: the Relationship row reads "Talked 3 weeks ago" with the right channel icon,
      and the strength bar matches how much you actually talk to that person.
- [ ] Sidebar: **Reconnect** lists people with a useful profile and no contact for three months,
      strongest tie first.
- [ ] Settings › Providers: "Let cloud AI see local signals" is off on a fresh install and the
      provider tile shows a closed lock; turning it on shows an open lock.
- [ ] With the switch off and a cloud provider selected, what the judge sends carries no collected
      signal — no alias, no honorific, no signature title or company — only the page snippets and
      what Apple Contacts holds. With it on, those four appear and nothing else does: no message
      text, no subject line, no phone number, no email address. (Check against a local
      OpenAI-compatible endpoint, or Ollama's request log, selected as a custom provider.)
- [ ] With Apple Intelligence selected, the signals are used whatever the switch says, and no
      request leaves the Mac.

**Fast and smart models** — with a cloud provider that has two, e.g. Anthropic:

- [ ] A routed extraction of 10 people sends the easy ones to the fast model and the unsure ones
      to the smart one: each person's detail view names the model that wrote their profile.
- [ ] **Redo with the smart model** on a fast-model profile rewrites it, and the badge changes.
- [ ] With an OpenAI key, extraction works on both `gpt-6-luna` and `gpt-6.2-sol` (they refuse
      `temperature: 0`; Ties retries without it).
- [ ] With an Anthropic key, extraction and the judge work on `claude-sonnet-5-5`,
      `claude-haiku-5-5` and `claude-opus-5-5`.

## Agents

- [ ] Settings › Agents is off on a fresh install, and `ties-mcp` answers nothing while it is.
- [ ] Switched on, **Copy config** gives a block that Claude Code accepts, and a question like
      "who do I know in payments" comes back with people.
- [ ] Each scope narrows what comes back: profiles only has no last-contact; everything adds
      phone numbers and emails.
- [ ] Revoking the token makes the next call fail; the log lists each question with a count of
      people, never the people.
- [ ] The app can keep researching while an agent reads.

## Add and edit

- [ ] **+** (or ⌘N) creates a manual person, who then appears under **Manual**.
- [ ] Editing a person saves the changed fields and they survive a relaunch.

## Settings

- [ ] General shows the database path and size; **Show in Finder** reveals it.
- [ ] **Export JSON…** writes a file that contains the people and their profiles.
- [ ] **Check for Updates…** reports up to date, or offers the newer release.
- [ ] Providers: changing the provider and key takes effect on the next research run.
- [ ] Research: switching the search backend (DuckDuckGo / Tavily / Exa) and saving keys works.
- [ ] **Add more contacts…** re-enters the wizard at the Select step.
- [ ] **Delete Everything** empties the list and brings back the wizard.

## Release build

- [ ] `scripts/build-dmg.sh` produces `build/Ties.dmg`, and its last lines say honestly how it was
      signed and whether it was notarized.
- [ ] The DMG mounts and shows Ties next to an Applications shortcut.
- [ ] Ad-hoc build, downloaded (or quarantined by hand with
      `xattr -w com.apple.quarantine "0081;$(printf %x $(date +%s));Safari;" Ties.app`): the first
      launch is blocked; `xattr -dr com.apple.quarantine /Applications/Ties.app` lets it open.
- [ ] Developer ID build: `SIGNING_IDENTITY=… NOTARY_PROFILE=… REQUIRE_NOTARIZATION=1
      scripts/build-dmg.sh` ends with `spctl` printing "accepted" and "source=Notarized
      Developer ID" for the app and the DMG, and a downloaded copy opens with a double-click.
- [ ] An Apple Development identity is refused by the script, with a pointer to `install.sh`.
