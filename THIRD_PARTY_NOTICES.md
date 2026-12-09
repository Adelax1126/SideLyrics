# Third-party notices

## QQMusicDecoder

`Sources/SideLyrics/QRCDecrypt.swift` is a Swift port of `DESHelper.cs` and `Decrypter.cs`
from [WXRIW/QQMusicDecoder](https://github.com/WXRIW/QQMusicDecoder) (commit `0837a3a`),
and `windows/SideLyrics/QrcDecrypt.cs` is a C# port of the same files (by way of the Swift
port), both used under the MIT License:

```
MIT License

Copyright (c) 2023 WXRIW

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## dsh-cloudmusic-player

`windows/SideLyrics/NeteaseElog.cs` reads NetEase Cloud Music's event log as documented by
[jx70/dsh-cloudmusic-player](https://github.com/jx70/dsh-cloudmusic-player): the byte
substitution table of `cloudmusic.elog` (reproduced from its `lib/elog.mjs`), the line
header, and the event names that carry playback state. The rest of the implementation is
independent. Used under the MIT License:

```
MIT License

Copyright (c) 2026 dsh-cloudmusic-player contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Acknowledgements

No code from the projects below is included; they are credited for what was learned from them.

- [Lyrimuse](https://github.com/Yudaotor/lyrimuse): its published measurements of how
  QQ Music for Mac reports playback progress (whole-second truncation, the timing of the
  track-start and whole-second reports, the audio lag after resuming), and that a NetEase
  Cloud Music track starts at its play signal rather than at its late "0" report, inform
  `PlaybackClock`; it also documents which columns of QQ Music's local library hold the
  song id and duration, and that QQ Music's endpoints go down per host.
- [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter): the idea of hosting
  MediaRemote queries in `/usr/bin/perl`, which `Helper/npbridge.m` implements independently.
