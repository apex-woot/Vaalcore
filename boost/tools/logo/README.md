# The logo

`assets/logo.png` (the app icon and the repository's logo) and `assets/social-preview.png` are made here:

1. **The logo** is drawn by hand as a vector: `logo.svg`, a lightning bolt on a dark rounded tile, on Apple's icon
   grid (an 824 px rounded square in 1024 px). It matches PoE2 Mac Controller's tile, in boost's blue.
2. **The PNGs** are rendered by `make_assets.py` (rsvg-convert and Pillow), the social preview's text set in
   [Inter](https://github.com/rsms/inter) (SIL Open Font License 1.1; the font isn't included here, only rendered into
   the image).
   `python3 make_assets.py <Inter ttf folder> ../../assets`

The images carry no third-party marks and are covered by this project's MIT license.

GitHub doesn't read the social preview from the repository: upload `assets/social-preview.png` in the repository's
*Settings > General > Social preview*.
