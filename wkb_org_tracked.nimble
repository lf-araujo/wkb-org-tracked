# The editor-free core of org-tracked (core/otdcore.nim): docx <-> org with
# tracked changes as CriticMarkup, and the import merge. The wkbenchless
# package itself is described by package.json (org_tracked.nim, with a
# vendored zippy in src/); this file lets other programs (Cartouche) use
# the core, with zippy as an ordinary dependency.

version       = "0.1.0"
author        = "Luis F. Araujo"
description   = "org-tracked core: docx <-> org round trip with tracked changes as CriticMarkup"
license       = "MIT"
srcDir        = "core"

requires "nim >= 2.0.0"
requires "zippy"
