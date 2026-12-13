# Specly logo

**Idea (B2 Flush):** the spec and the response are two halves of one tile, and the response's tab sits in the spec's slot with no play. Specly checks that they fit. Chosen by the owner on 2026-11-28, on bottle green.

## Files (`final/`)

| File | Use |
| --- | --- |
| `AppIcon.icon` | macOS app icon (Icon Composer format). Source of truth for the Dock, Finder and About. Copied to `App/Specly/Resources/AppIcon.icon`. |
| `tile.svg` | Flat tile (bottle field, white and mint pieces) for in-app use, web and favicons. In the app as the `AppMarkTile` image asset. |
| `mark-light.svg` | Bare mark on light backgrounds (bottle and green pieces). |
| `mark-dark.svg` | Bare mark on dark backgrounds (white and mint pieces). |
| `mark-mono-black.svg`, `mark-mono-white.svg` | One colour; the gap between the pieces carries the shape. |
| `wordmark-light.svg`, `wordmark-dark.svg`, `wordmark-mono-*.svg` | Mark plus "Specly". Letters are outlines, no live text. |
| `build_final.py` | Rebuilds every file above from the geometry (run from `logo/`, see the header). |
| `final-sheet.png`, `screens/` | Previews: the set on light and dark, and the built app (welcome, sidebar header, About, Finder, Dock). |

## Geometry

256 unit grid, mark footprint 40 to 216 (176 units). Spec half 40 to 120 with a tab 44 wide and 72 tall (x 120 to 164, y 92 to 164). Response half 136 to 216 with the matching slot. The gap is 16 units everywhere. Outer corners radius 36, inner corners 4. The tab was enlarged from the concept (40 by 56) so it still shows at 32 px and at 16 px on Retina.

## Colours

| Name | Hex | Where |
| --- | --- | --- |
| Bottle | `#14532D` | Tile and icon field (bottom), spec piece of the bare mark on light |
| Bottle top | `#1E6B45` | Top of the flat tile gradient |
| Mint | `#B4E9C9` | Response piece on dark and on the tile |
| Leaf | `#2E8B57` | Response piece of the bare mark on light |
| Ink | `#16181D` | Wordmark letters on light |
| White | `#FFFFFF` | Spec piece on dark and on the tile |

The app's accent colour stays indigo for now; the owner has not decided whether it moves to green.

## Wordmark

Inter Display SemiBold (SIL Open Font License), outlined, tracking -1.2 %, cap height 112 units against the 256 unit mark, gap 64 units. SF Pro is not used: Apple's licence does not allow it in a logo. Kerning pairs are not applied yet.

## Clear space and minimum size

- Clear space: a quarter of the mark's width (44 units on the 176 unit mark, the tab's width) on every side, for the mark and the wordmark.
- Minimum size: tile 16 px; bare mark 12 px; wordmark 80 px wide. Below 16 px use the tile, not the bare mark.

## App icon

- `AppIcon.icon` has two layer groups, response (mint) and spec (white), both with Liquid Glass, on an automatic gradient. The field is set to `#054720` so the macOS 26 render lands on bottle (`#11512A` measured in sRGB).
- Wired by `ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon` in `App/project.yml`. `actool` compiles it into `Assets.car` for macOS 26 and also writes `AppIcon.icns` for macOS 14 and 15 (the deployment target is 14.0), so there is no separate `AppIcon.appiconset`.
- macOS draws the Dark, Tinted and Clear versions from the same layers.

## Rules

- Never recolour the pieces outside the table above, never add a stroke or effect to the flat files, never rotate the mark.
- `ictool` writes Display P3 PNGs; convert to sRGB before measuring or composing previews.
- Concept work, scans and mocks live in `concepts/` and `concepts-r2/` (private reference, other apps' icons are not ours to ship).
