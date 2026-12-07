# Qwerky brand

Qwerky is "Quicksilver, but qwerky": a launcher with a little personality. The mark is a row of keycaps with one key, the **k**, knocked out of line.

## Files

| File | Use |
| --- | --- |
| `icon.svg` | The app icon: a cream **Q** keycap in front of a red keycap on a charcoal squircle. |
| `wordmark-light.svg`, `wordmark-dark.svg` | The six-keycap **q w e r k y** wordmark for light and dark backgrounds. |
| `logo-light.svg`, `logo-dark.svg` | Icon and wordmark side by side, with 18 px between them. |
| `demo.gif` | The 20-second demo shown in the README. |

All text in these files is converted to outlines, so no font is needed to render them. `app/Resources/AppIcon.icon` is the Icon Composer version of the app icon, compiled by `scripts/build.sh`.

## Colours

| Name | Hex |
| --- | --- |
| Charcoal | `#1A1B1E` |
| Keycap | `#ECE5D5` |
| Doubleshot | `#8E8B84` |
| Esc red | `#F05A4B` |
| Mod blue | `#3D6FD9` |

## Type

Space Grotesk Bold for the logo and headings (outlines only; the app itself uses the system font). JetBrains Mono for shortcuts and details.

## Rules

- The **k** is always Esc red `#F05A4B` with a `#B32E25` base, a white letter and a −8° turn.
- Light wordmark: keys `#ECE5D5`, base `#C8BEA8`, letter `#1A1A1A`. Dark wordmark: keys `#3A3C42`, base `#202226`, letter `#F2EEE6`.
- Slogan: "Never leave the keyboard." Description: "A launcher with a little personality." Heritage line: "Quicksilver, but qwerky." Keep the heritage line next to the logo, never attached to it.
- Do not recolour, stretch or re-letter the keys, and do not set the wordmark in a font.
