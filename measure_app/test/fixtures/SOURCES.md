# Test Audio Fixtures — Sources and Licences

- **`jfk.wav`** (11.0 s, 16 kHz mono PCM16, 344 KB)
  - Content: Excerpt of U.S. President John F. Kennedy's 1961 inaugural address ("And so, my fellow Americans: ask not what your country can do for you — ask what you can do for your country.").
  - Source: `ggml-org/whisper.cpp` sample clip (`samples/jfk.wav`).
  - Licence: Public Domain (U.S. federal government work).

- **`en_ml_sample.wav`** (20.0 s, 16 kHz mono PCM16, 626 KB)
  - `0.0 – 11.0 s`: `jfk.wav` (English, Public Domain).
  - `11.0 – 12.0 s`: 1.0 s digital silence.
  - `12.0 – 20.0 s`: 8.0 s excerpt (`40.0 – 48.0 s`) of spoken Malayalam from Wikimedia Commons **`File:Benyamin.ogg`** ("Malayalam writer Benyamins voice").
    - Source: https://commons.wikimedia.org/wiki/File:Benyamin.ogg
    - Author: Fotokannan (`User:Fotokannan` on Wikimedia Commons)
    - Licence: Creative Commons Attribution-ShareAlike 3.0 Unported (`CC BY-SA 3.0`)
    - Derivative modifications: decoded to 16 kHz mono PCM16 WAV, trimmed to `40.0 – 48.0 s`, and concatenated after `jfk.wav` + 1.0 s silence. This fixture is distributed under `CC BY-SA 3.0` (compatible with GPLv3+).
