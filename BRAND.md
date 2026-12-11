# Glint Brand Kit

Glint is the learning companion beside your cursor: intelligent, encouraging, and never overbearing. The brand should feel like a bright idea appearing inside a calm, focused workspace.

## Core idea

**Positioning:** A private, screen-aware tutor that guides you to the answer instead of giving it away.

**Primary line:** Learn it. Don’t just get it.

**Supporting line:** A tutor beside your cursor.

## Color

| Token | Hex | Role |
| --- | --- | --- |
| Ink Black | `#050505` | Primary background, wordmark, high-contrast text |
| Electric Blue | `#176BFF` | Primary actions, active states, focus, intelligent guidance |
| White | `#FFFFFF` | Clear space, text on dark surfaces, cards |
| Cantaloupe Orange | `#FF9F68` | Warm prompts, progress, human moments, highlights |

Supporting tones may be made only by mixing a core color with black or white. Do not introduce additional decorative hues.

### Accessible pairings

- White on Electric Blue: `4.58:1` — AA for normal text.
- Cantaloupe Orange on Ink Black: `10.10:1` — AAA.
- White on Ink Black: `20.38:1` — AAA.
- Use Electric Blue on Ink Black for large text, icons, focus rings, and UI components; it is not suitable for small body text.

### CSS tokens

```css
:root {
  --glint-black: #050505;
  --glint-blue: #176bff;
  --glint-white: #ffffff;
  --glint-orange: #ff9f68;
  --glint-blue-soft: #e8f1ff;
  --glint-orange-soft: #fff0e7;
  --glint-ink-muted: #686868;
}
```

## Typography

- **Product and marketing:** SF Pro Display / SF Pro Text, with Inter as the web fallback.
- **Technical details:** SF Mono / ui-monospace.
- Headlines are compact, confident, and sentence case.
- Body copy is plain-spoken with generous line height.
- Avoid all caps except for short interface labels.

Recommended scale: 64 / 48 / 32 / 24 / 18 / 16 / 14 / 12.

## Logo

The Glint mark combines a circular field with a cursor-like triangular spark. It represents the world on screen, the learner’s point of focus, and the moment an idea becomes clear.

- Primary: white mark on Ink Black.
- Product: Ink Black mark on white.
- Active: Electric Blue field with white glyph.
- Warm moments may use Cantaloupe Orange behind the black glyph.
- Keep clear space equal to half the mark’s diameter.
- Never add gradients, drop shadows, outlines, or extra colors inside the mark.

## Graphic language

- Use circles for focus, continuity, and the companion’s presence.
- Use thin electric-blue paths for guidance and relationships.
- Use cantaloupe highlights sparingly to mark progress or a human teaching moment.
- Prefer large areas of black or white with one strong accent.
- Diagrams should look hand-guided but geometrically clean.

## Voice

Glint is warm, concise, curious, and specific.

**Say:** “What changes if you move this value first?”  
**Not:** “The answer is 47.”

**Say:** “Nice — that part worked. Let’s take the next step.”  
**Not:** “Correct response received. Proceeding.”

Use lowercase in the cursor companion when it feels conversational. Use standard sentence case in documents, settings, and marketing pages.

## UI rules

- Primary buttons: Electric Blue with white text.
- Secondary buttons: white or black with a one-pixel contrasting border.
- Focus rings: Electric Blue, three pixels, with visible spacing from the control.
- Progress and coaching moments: Cantaloupe Orange, always paired with a label or icon.
- Corner radii: 12px for controls, 20px for cards, fully round for companion states.
- Motion should feel responsive and purposeful: 120–360ms, never decorative looping.

## Brand balance

Use the palette approximately as follows: 55% white, 30% black, 10% electric blue, and 5% cantaloupe orange. Orange is the warmth; blue is the intelligence. Neither should compete with the content.
