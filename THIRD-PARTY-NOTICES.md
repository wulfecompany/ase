# Third-party software in Ase

## Sparkle (auto-updates)
https://sparkle-project.org · MIT License · Copyright (c) 2006-2013 Andy Matuschak and the Sparkle Project contributors.

## xxHash (fingerprints and hashes)
https://github.com/Cyan4973/xxHash · BSD 2-Clause License · Copyright (c) 2012-2023 Yann Collet.
The full licence text is at the top of `Sources/CXXHash/include/xxhash.h`.

## Blackmagic RAW SDK (reading .braw files)
https://www.blackmagicdesign.com/developer/product/camera · Copyright (c) Blackmagic Design.
`Sources/CBRAW/BlackmagicRawAPI.h` and `BlackmagicRawAPIDispatch.cpp` are distributed under the
permissive licence printed at the top of each file. The `BlackmagicRawAPI.framework` library included
in Ase.app is redistributed in object code form under the Blackmagic RAW SDK licence agreement,
as a part of Ase. It is not included in this source repository: install the Blackmagic RAW SDK
to build Ase with BRAW support.
