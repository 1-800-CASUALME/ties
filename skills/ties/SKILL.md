---
name: ties
description: Ask the user's own network — who do they know that can help — through the Ties MCP server
---

# Ties

Ties is the user's own address book, with a researched profile on each person: what they do,
what they can help with, the companies they have been at, and when the user last spoke to them.
This skill is for the moment when the answer to a question is a person the user already knows.

Seven tools: `find_people`, `get_person`, `list_groups`, `people_in_group`, `recently_active`,
`suggest_for`, and `add_note` (which is off unless the user allowed it).

## When to ask

- The user is planning work and names a **role, an expertise, a company, a city, or an
  introduction**: *"I need someone who knows Stripe onboarding"*, *"who could review this
  contract"*, *"anyone in Dubai"*.
- A plan you are writing reaches a **step nobody in the room can do** — the design needs a
  designer, the launch needs a lawyer, the market is one you have never shipped into. Ask once,
  then carry on with the plan.
- The user asks about a person by name and you need what they do rather than what they said —
  `find_people` on the name, then `get_person`.

`suggest_for` takes the problem in prose and is the right call when you have a paragraph rather
than a job title. It runs no query expansion — this server has no model behind it — so name the
roles and skills you are hoping for in the description itself.

## When not to

- **Not on every message.** This is a question with an answer, not a reflex.
- **Not to pad an answer.** A list of people at the end of a technical reply the user did not
  ask for is noise, and a network suggestion that arrives unasked twice stops being useful.
- **Not for work you can simply do.** If the task is to write the migration, write the
  migration. Ties is for the steps that need a human who is not you.
- **Not to build a list.** Do not sweep the groups to assemble a roster of the user's contacts;
  ask the question that is in front of you.

## How to answer

- **At most three people**, each with **one line of why** — the skill or the company that
  matched. The `why` field is the line from their profile that matched; quote it rather than
  inventing a reason.
- **Offer the intro, do not perform it.** "Sara at Acme ran growth there — want me to draft a
  message?" The user decides who gets contacted.
- **Never print a phone number or an email** unless the user asks for it in that turn.
  `get_person` returns them at the widest scope, and an agent pasting a friend's mobile into a
  shared terminal is the failure mode this rule exists to prevent.
- If the tools answer with a refusal — agents are off, the scope is too narrow, notes are not
  allowed — **say so plainly and name the switch** (Ties › Settings › Agents). Do not retry.

## What it is not

- **Not a CRM.** There is no pipeline, no status, nothing to update. `add_note` appends a line
  to the user's own note for them to read later; it is not a place to keep state.
- **Not a source of truth about people.** Profiles are extracted from public pages and can be
  wrong or out of date. Every fact carries its sources, and `supported: false` is on a fact for
  a reason — say *"according to their GitHub"*, not *"she works at Acme"*.
- **Not a directory of strangers.** Everyone in this database is someone who did not agree to
  be in it. Answer the question that was asked about them and nothing more.

## Setup

Ties is off until the user turns it on: **Ties › Settings › Agents** — the switch, the scope,
and a token to copy. Then point the agent at the binary that ships with the app:

```json
{"mcpServers":{"ties":{"command":"<path>/ties-mcp","env":{"TIES_AGENT_TOKEN":"<token>"}}}}
```

The server is spawned by the client and talks over that pipe, so nothing off this Mac can reach
it. It reads the database read-only; `add_note` is the one call that writes, and only when the
user allowed it. The scope is applied by the server, never requested by the client. Every call is
logged where the user can read it in that same pane: the tool, the query and how many people came
back — never who.
