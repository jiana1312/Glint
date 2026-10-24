# ScreenSage components

The implementation gallery lives at `/design`. All controls use semantic HTML and the role tokens in `tokens.css`.

## Button

- variants: primary, secondary, quiet, danger, icon
- sizes: small 36, medium 44, large 52
- states: default, hover, active, focus-visible (3px focus token), disabled, busy
- tokens: accent/on-accent, surface/text, danger/on-accent, radius md, text sm/600
- accessibility: real `<button>`; icon-only controls require an accessible name; busy preserves the label and sets `aria-busy`
- used on: S01, S02, S03

## ScreenCanvas

- variants: placeholder, live frame
- states: idle, requesting, sharing, capture-ended, annotated
- tokens: text on surface-raised, border, radius lg, shadow card
- accessibility: live video is decorative because captured visual content is represented by the answer; status text names capture state; no autoplay audio
- used on: S02

## ConversationItem

- variants: person, assistant, status, error
- states: pending, complete, failed, long content
- tokens: person accent/on-accent, assistant surface/text, error danger, radius lg
- accessibility: conversation uses an `aria-live="polite"` log; pending status has readable text rather than animation alone
- used on: S02

## Composer

- variants: typed, voice-enabled, voice-unavailable
- states: idle, listening, sending, empty, disabled, error
- tokens: surface, border-input, focus, radius lg
- accessibility: labeled textarea; submit on Ctrl/Cmd+Enter; microphone button reports pressed/listening state; typed input always remains available
- used on: S02

## StatusPill

- variants: capture, microphone, AI
- states: inactive, active, warning, error
- tokens: surface-raised/text-muted, success, warning, danger, radius pill
- accessibility: text plus icon/shape; color is never the only signal
- used on: S02

## Toggle

- variants: preference
- states: on, off, hover, focus-visible, disabled
- tokens: border-input, accent, surface, radius pill
- accessibility: native checkbox with visible label and description; full row activates it
- used on: S03

## Toast

- variants: neutral, success, error
- states: entering, visible, dismissed
- tokens: surface/text, success, danger, shadow pop, radius md
- accessibility: errors use `role="alert"`; neutral confirmations use `role="status"`; no critical action exists only in a toast
- used on: S02, S03

## BrandMark

- variants: compact, full
- states: static
- tokens: accent, accent-soft, text
- accessibility: decorative mark is hidden; adjacent text carries the product name
- used on: all

## Design route checks

- Every button variant and disabled state.
- Inputs with default, focus, error, and disabled states.
- Status pills with text labels.
- Conversation bubbles with long content.
- Toggle on/off.
- Focus order follows visual order at 390px and 1440px.
