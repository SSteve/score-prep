# App icon source

The app icon is a Liquid Glass icon made in Icon Composer and saved as
`App/ScorePrep/AppIcon.icon`. This folder holds what it's built from. None of it ships in the app.

- `make_layers.py` generates the layers (run `python3 App/IconSource/make_layers.py`).
  Colours and geometry are at the top of the script.
- `Layers/` holds one folder per Icon Composer group, with layers numbered back to front.
  The SVGs have no background, shadows, highlights or transparency, because Icon Composer adds those.
- `preview.svg` is a flat preview of the whole icon without glass effects. It's for reference only; don't import it.

## Building the icon in Icon Composer

1. Open Icon Composer (Xcode › Open Developer Tool › Icon Composer).
2. Drag the three folders in `Layers/` (`1-Card`, `2-Staff`, `3-Vial`) onto the sidebar. Each folder
   becomes a group, and each SVG a layer. Order the groups with `3-Vial` on top and `1-Card` at the bottom.
3. Select the icon (the top item in the sidebar) and set **Fill** to **Gradient**: from `#5F3C9A` (top)
   to `#2F1A42` (bottom).
4. Set up each group as below.
5. Save it as `AppIcon.icon` in `App/ScorePrep/`. That folder is synced with the app target, so Xcode
   picks the icon up automatically. The target's App Icon name must be `AppIcon`.

### Groups

| Group | Mode | Specular | Blur | Translucency | Shadow | Refraction (macOS 27) |
|---|---|---|---|---|---|---|
| 3-Vial | Combined | Inside | off | on, about 65% (lets the staff line show through) | on | **on**, so the staff line bends through the vial |
| 2-Staff | Individual | Off | off | off | off or light | off |
| 1-Card | Combined | Automatic or Off | off | off | on (lifts the card off the background) | off |

The vial is the only element that should look like glass. Keep the card matte like paper and the staff crisp like ink.

Layer tweaks:
- **3-Bubble:** Opacity about 85%, so it reads as an air pocket rather than a white blob.
- **1-Body (vial):** if refraction hides the middle staff line too much, lower the translucency or the
  refraction strength.

### Appearances

- **Default:** as above.
- **Dark:** under Color, vary the fills for Dark: card `#2A2833`, grid `#3A3F55`, staff and notes
  `#E8E6F0`. Leave the vial green so it glows against the dark card.
- **Mono (clear and tinted):** the green disappears, so check that the vial still reads from its
  outline, ticks and bubble. Raise the bubble's opacity for Mono if needed.

Use the 26 and 27 buttons above the canvas to compare the two renderings. Refraction only shows on macOS 27.
