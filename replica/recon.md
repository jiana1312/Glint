# Recon map: HeyClicky (macOS / Windows desktop)

Scope: Core assistant loop only — explicit screen share, voice or text question, screen-aware answer, spoken response, and visual point guidance. Built as an installable web MVP under an independent working brand.
For: A commercial product prototype; clean-room behavior and original copy/visual identity.
Date: 2026-10-24

## Sources

| # | source | URL | notes |
| --- | --- | --- | --- |
| 1 | marketing site | https://www.heyclicky.com | Product pitch, public demos, FAQ, pricing, platform support |
| 2 | changelog | https://www.heyclicky.com/changelog | Screen inventory, feature history, controls, settings, edge cases |
| 3 | trust center | https://www.heyclicky.com/trust | Capture lifecycle, storage, subprocessors, user controls |
| 4 | privacy policy | https://www.heyclicky.com/privacy-policy | Data model, retention, audio/screen processing, deletion |
| 5 | public video channel | https://www.youtube.com/@HeyClicky | Public walkthrough source; not required for the MVP |

No separate public terms of service were found. Recon uses public sources only; no application binary, source, bundles, private API, network calls, or account-only screens were inspected.

## Core loop

A person explicitly shares a screen, asks about what is visible by voice or text, and receives a concise answer with optional on-screen guidance and speech.

## Screens

| ID | screen | route / how to reach | purpose | key components | states seen |
| --- | --- | --- | --- | --- | --- |
| S01 | Welcome and privacy gate | `/` | Explain the trust boundary and start the app | brand mark, benefit list, privacy note, start button | default, unsupported browser, mobile |
| S02 | Assistant workspace | `/app` | Capture a screen, ask questions, and inspect answers | top bar, share control, live preview, annotation layer, conversation, composer, mic, speech toggle | not sharing, sharing, listening, thinking, answered, error, capture ended, long answer, mobile |
| S03 | Preferences | `/settings` | Set spoken-answer behavior and clear local conversation | back link, speech toggle, auto-capture toggle, clear action, privacy summary | default, saved, cleared, storage unavailable, mobile |

## Flows

```
F01 Ask about the visible screen
    S01 -> S02 -> browser share picker -> S02 answer
    happy path clicks: 3 plus one browser permission choice
    edge: capture denied, capture ended, empty question, API unavailable, unsupported browser

F02 Ask by voice
    S02 -> browser microphone permission -> S02 transcript -> S02 answer
    happy path clicks: 2 plus first-use permission
    edge: recognition unsupported, denied microphone, no speech detected, user cancels

F03 Adjust privacy and playback
    S02 -> S03 -> S02
    happy path clicks: 2
    edge: browser storage blocked, clear while response is pending
```

## Components

| component | variants | states | used on |
| --- | --- | --- | --- |
| Button | primary, secondary, quiet, danger, icon | default, hover, focus, disabled, busy | all |
| ScreenCanvas | placeholder, live frame | idle, sharing, capture-ended, annotated | S02 |
| ConversationItem | person, assistant, status | pending, complete, error, long content | S02 |
| Composer | text, voice | idle, listening, sending, disabled | S02 |
| StatusPill | capture, microphone, AI | inactive, active, warning, error | S02 |
| Toggle | settings | on, off, focus, disabled | S03 |
| Toast | neutral, success, error | entering, visible, dismissed | S02, S03 |

## Inferred data model

```
Conversation  id, created_at, messages[]
              evidence: S02 public chat behavior and changelog conversation history
              confidence: high

Message       id, role (person | assistant), text, created_at, point?
              evidence: S02 answer flow and public visual-guidance demos
              confidence: high

Point         x, y, label
              evidence: public pointing, circling, and drawing behavior
              confidence: high

Preferences   speak_answers, auto_capture, has_seen_welcome
              evidence: public settings and caption/speech controls
              confidence: medium

Capture       active, display_surface, frame_data
              evidence: explicit hotkey/share behavior and privacy materials
              confidence: high
```

Relationships: Conversation 1-n Message; assistant Message 0-1 Point; browser profile 1-1 Preferences. The MVP stores preferences and conversation locally only; frames are sent for one request and are not persisted by this app.

## Feature matrix

See `features.csv`. Must: 9, should: 7, could: 6, skip: 4.

## Out of scope (cannot or should not be cloned)

- HeyClicky branding, character art, testimonials, exact copy, proprietary training material, and existing user network.
- Native background computer control, system-wide text insertion, hidden cursor control, and macOS notch behavior; these need signed native clients and explicit accessibility permissions.
- Third-party account integrations, recurring agents, payments, teams, referrals, and hosted account deletion; these require production identity, storage, OAuth, billing, and operations.
- Original app binaries, media, HTML/CSS/JavaScript, private APIs, or captured network behavior.

## Size

Screens 3, flows 3, entities 5. Hard parts: browser capture permissions, low-latency multimodal inference, browser speech support, and native-control parity. Size: S for this functional web MVP; L for signed desktop clients and production automation.
