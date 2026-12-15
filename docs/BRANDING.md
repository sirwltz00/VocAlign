# VocAlign branding assets

- `assets/brand/vocalign-mark.svg` is the scalable vector app mark.
- `assets/brand/vocalign-wordmark.svg` is the horizontal vector lockup.
- `VocAlign-Mark.svg` and `VocAlign-Logo.svg` are convenient copies at the repository root.
- `assets/brand/vocalign-mark.png` is the 1x raster export used in the Flutter app bar. Android launcher PNGs and adaptive-icon foreground PNGs are rendered from the same SVG master at density-appropriate sizes.

The mark combines a compact waveform with timing markers: audio energy above, aligned events below. The palette uses a deep indigo surface, light lavender waveform, and mint timing line.


## Raster exports

`assets/brand/vocalign-mark.svg` and `assets/brand/vocalign-wordmark.svg` are the vector masters.
The committed PNG renders are generated directly from those SVGs with `scripts/render_brand_assets.py`.

- Flutter app bar: `assets/brand/vocalign-mark.png` (128 px) plus Flutter 2x/3x/4x variants (256/384/512 px).
- Linux GTK window icon: `assets/brand/renders/vocalign-mark-512.png` (512 px).
- Android legacy launcher icons: density-specific PNGs at 36, 48, 72, 96, 144, and 192 px.
- Additional mark exports: `assets/brand/renders/` from 16 px through 2048 px.
- Wordmark exports: `assets/brand/renders/wordmark/` from 520x144 through 2600x720.

The normal Android and Linux build jobs use the committed PNG files and do not install or run CairoSVG. To regenerate after editing the SVGs, run `python -m pip install -r scripts/requirements-brand.txt` and then `python scripts/render_brand_assets.py`.

The Linux GTK window icon is loaded from the bundled 512 px render at `assets/brand/renders/vocalign-mark-512.png`. Android adaptive icons use density-specific transparent PNG foregrounds rendered from the same SVG; legacy icons use density-specific full-mark PNGs.
