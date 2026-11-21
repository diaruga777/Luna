# Third-party notices

The notices below cover third-party code linked into an app or ported into Luna’s own code.

## swift-markdown-engine

<https://github.com/nodes-app/swift-markdown-engine>

Copyright 2026 Luca Chen. Licensed under the Apache License, Version 2.0.
You may obtain a copy of the License at
<http://www.apache.org/licenses/LICENSE-2.0>.

Luna Writer's live-Markdown editor ports two routines and one design from
this AppKit package. The package itself is not vendored or linked.

- `LunaLibraries/Sources/LunaWriterEditor/Text/LayoutAttributeStyler.swift`
  — the hidden-marker recipe: a near-zero point size plus a per-character
  negative kern that cancels the run's own width
  (`MarkdownStyler.hiddenRunKern`).
- `LunaLibraries/Sources/LunaWriterEditor/Rendering/WriterTextLayoutFragment.swift`
  — the decoration set an `NSTextLayoutFragment` subclass paints over
  collapsed markers: a bullet, a checkbox, one bar per blockquote level and
  a rule for a thematic break (`MarkdownTextLayoutFragment`).

## gbash

Luna Vault links gbash v0.0.41 under the Apache License 2.0. It includes the mvdan/sh parser and interpreter under the BSD 3-Clause License. The notices and licenses are bundled with Vault. [Source](https://github.com/ewhauser/gbash)
