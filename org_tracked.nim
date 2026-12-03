## org-tracked -- Word .docx <-> org round-trip with tracked changes as
## CriticMarkup, via pandoc. A wkbenchless port of org-tracked-docx.
##
## Needs `pandoc` on PATH. Link a buffer to its Word doc with a header line:
##   #+OTD_DOCX: /path/to/manuscript.docx
## Then:
##   M-x otd-import  -- docx -> this buffer, tracked changes/comments as CriticMarkup
##   M-x otd-export  -- this buffer's CriticMarkup -> tracked changes in the docx
##
## CriticMarkup handled: {++ins++} {--del--} {~~old~>new~~} {>>[Author] note<<}
## {==highlight==}. Insertions/deletions/substitutions round-trip as real Word
## revisions; comments are emitted best-effort as Word comments.
##
## The conversion and merge code lives in core/otdcore.nim (no editor
## dependency, shared with Cartouche); this module is the editor commands.

import wkbcore
import wkblayout            # shared backend-neutral layout directive expander
import std/[osproc, os, strutils, times, tables, sequtils, sets, base64, algorithm]
import zippy/ziparchives   # vendored pure-Nim zip: embed the .org into the docx
import ./core/otdcore
export otdcore

# ---- commands --------------------------------------------------------------

proc docxOf(app: App): string =
  ## The docx path from a #+OTD_DOCX: header, or a sibling <file>.docx of the
  ## open .org, or "" if neither is available.
  for i in 0 ..< app.ed.getLineCount():
    let ln = strutils.strip(app.ed.getLineText(i))
    if ln.toLowerAscii.startsWith("#+otd_docx:"):
      return expandTilde(strutils.strip(ln[ln.find(':') + 1 .. ^1]))
  if app.filePath.len > 0: return app.filePath.changeFileExt("docx")
  ""

proc orgHeaders(app: App; key: string): seq[string] =
  ## Values of every `#+<key>: value` line (case-insensitive).
  let k = "#+" & key.toLowerAscii & ":"
  for i in 0 ..< app.ed.getLineCount():
    let ln = strutils.strip(app.ed.getLineText(i))
    if ln.toLowerAscii.startsWith(k):
      result.add strutils.strip(ln[ln.find(':') + 1 .. ^1])

proc resolveRel(app: App; p: string): string =
  let e = expandTilde(p)
  if isAbsolute(e) or app.filePath.len == 0: e else: parentDir(app.filePath) / e

proc findBibs(app: App): seq[string] =
  ## Every bibliography to pass to pandoc: gBib override, else *all*
  ## #+bibliography: headers (ox-pandoc permits several -- e.g. a project-local
  ## .bib plus a Zotero-managed master), else the first sibling *.bib. Each path
  ## is resolved relative to the org file and de-duplicated. Returning the full
  ## set (not just the first) is what lets citeproc see keys that live only in a
  ## secondary bib.
  if gBib.len > 0: return @[resolveRel(app, gBib)]
  for h in orgHeaders(app, "bibliography"):
    let r = resolveRel(app, h)
    if r notin result: result.add r
  if result.len == 0 and app.filePath.len > 0:
    for f in walkFiles(parentDir(app.filePath) / "*.bib"):
      result.add f; break

proc pandocOpts(app: App): seq[(string, string)] =
  ## Parse `#+PANDOC_OPTIONS: key:value` headers (ox-pandoc style). The value
  ## may itself contain ':' (e.g. an absolute path or a metadata pair), so split
  ## on the first ':' only. Keys used below: reference-doc, csl, filter, metadata
  ## (citeproc is always on; #+bibliography: is handled via findBibs).
  for v in orgHeaders(app, "PANDOC_OPTIONS"):
    let c = v.find(':')
    if c < 0: continue
    result.add (strutils.strip(v[0 ..< c]).toLowerAscii, strutils.strip(v[c+1 .. ^1]))

proc unescapeRefs(md: string): string =
  ## pandoc's org reader escapes cross-ref keys `@fig:x` as `\@fig:x`; unescape
  ## so pandoc-crossref (and citeproc for `[@cite]`) can see them.
  md.replace("\\@", "@")

proc authorBlock(app: App): string =
  ## Port of org-tracked-docx's otd--generate-author-block: turn
  ##   #+AFFIL: key :: institution
  ##   #+AUTHOR_LIST: Name :: key1, key2 :: corresponding
  ##   #+AUTHOR_GROUP: for the ... Group
  ## into a #+begin_export markdown block with pandoc superscript affiliation
  ## numbers (1, 2, ... in #+AFFIL declaration order) matching the numbered
  ## affiliation list below the byline (Nature-style numeric affiliations).
  var affils: seq[(string, string)]                 # (key, description), in order
  var authors: seq[tuple[name: string; keys: seq[string]; corr: bool]]
  var group = ""
  for i in 0 ..< app.ed.getLineCount():
    let ln = strutils.strip(app.ed.getLineText(i))
    let low = ln.toLowerAscii
    if low.startsWith("#+affil:"):
      let rest = strutils.strip(ln[ln.find(':') + 1 .. ^1])
      let sep = rest.find("::")
      if sep >= 0:
        affils.add (strutils.strip(rest[0 ..< sep]), strutils.strip(rest[sep + 2 .. ^1]))
    elif low.startsWith("#+author_list:"):
      let parts = strutils.strip(ln[ln.find(':') + 1 .. ^1]).split("::")
      if parts.len >= 2:
        var keys: seq[string]
        for k in parts[1].split(','):
          let kk = strutils.strip(k)
          if kk.len > 0: keys.add kk
        authors.add (strutils.strip(parts[0]), keys,
                     parts.len >= 3 and "corresponding" in parts[2].toLowerAscii)
    elif low.startsWith("#+author_group:"):
      group = strutils.strip(ln[ln.find(':') + 1 .. ^1])
  if authors.len == 0: return ""
  var label: Table[string, string]
  for idx, a in affils: label[a[0]] = $(idx + 1)   # numeric superscripts, matching the list
  var authorStrs: seq[string]
  for au in authors:
    var sups: seq[string]
    for k in au.keys:
      if label.hasKey(k): sups.add label[k]
    if au.corr: sups.add "*"
    authorStrs.add (if sups.len > 0: au.name & "^" & sups.join(",") & "^" else: au.name)
  var authorLine = authorStrs.join(", ")
  if group.len > 0: authorLine.add ", " & group
  var affilLines: seq[string]
  for idx, a in affils: affilLines.add $(idx + 1) & ". " & a[1]
  result = "#+begin_export markdown\n" & authorLine & "\n\n" &
           affilLines.join("\n\n") & "\n\n" &
           (if authors.anyIt(it.corr): "*Corresponding author.\n" else: "") &
           "#+end_export"

proc otdImport(app: var App) =
  ## Import the Word file named by #+OTD_DOCX: into this org buffer, its
  ## tracked changes and comments as CriticMarkup; images go to graphs/.
  let docx = docxOf(app)
  if docx.len == 0: (app.msg = "add a  #+OTD_DOCX: /path.docx  line first"; return)
  if not fileExists(docx): (app.msg = "not found: " & docx; return)
  let md = getTempDir() / "otd-import.md"
  # Extract embedded docx images into the org's graphs/ dir (one figure home),
  # not pandoc's default <docname>-media/ beside the file.
  let mediaBase = (if app.filePath.len > 0: parentDir(absolutePath(app.filePath))
                   else: parentDir(absolutePath(docx))) / gMediaDir
  var (code, outp) = pandoc(@["-f", "docx", "-t", "markdown", "--wrap=none",
                              "--track-changes=all",
                              "--extract-media=" & mediaBase, docx, "-o", md])
  if code != 0: (app.msg = "pandoc docx->md failed: " & outp.strip(); return)
  var toks: seq[string]
  let stashed = stash(spansToCritic(readFile(md)), toks)
  writeFile(md, stashed)
  let orgOut = getTempDir() / "otd-import.org"
  (code, outp) = pandoc(@["-f", "markdown", "-t", "org", "--wrap=none", md, "-o", orgOut])
  if code != 0: (app.msg = "pandoc md->org failed: " & outp.strip(); return)
  criticTokensToOrg(toks)          # their text skipped md->org: convert it too
  let tracked = restoreSuppRefs(unstash(readFile(orgOut), toks))
  # Merge base: the org embedded in the docx when it survived the round-trip
  # (customXml, or the docProps fallback Word/OneDrive leave intact), else the
  # open buffer -- the canonical the user is working from.
  var canonical = extractOrgSource(docx)
  var base = "embedded org source"
  # A buffer holding only #+headers (e.g. just the #+OTD_DOCX: line) is a first
  # import, not a merge base: merging onto it would drop every tracked paragraph.
  let buf = app.ed.fullText()
  let bufHasBody = bodyParas(parseUnits(buf)).len > 0
  if canonical.len == 0 and bufHasBody and app.filePath.len > 0 and
     app.filePath.endsWith(".org"):
    canonical = buf
    base = "the open buffer" &
           (if gEmbeddedTruncated: " (the docx's embedded source was truncated by Word)" else: "")
  if canonical.len > 0:
    var report: string
    app.ed.setText(mergeContent(canonical, tracked,
                                app.filePath.parentDir, report).strip())
    app.ed.markChanged()
    app.msg = "otd: imported " & extractFilename(docx) & " onto " & base &
              " -- " & report
  else:
    # Keep the buffer's own headers (#+TITLE, #+OTD_DOCX, ...) above the import.
    var head = if bufHasBody: "" else: buf.strip()
    if bufHasBody or orgHeaders(app, "OTD_DOCX").len == 0:
      head = ("#+OTD_DOCX: " & docx & "\n" & head).strip()
    app.ed.setText(head & "\n\n" & tracked.strip())
    app.ed.markChanged()
    app.msg = "otd: imported " & extractFilename(docx) & " (tracked changes as CriticMarkup)"

proc otdExport(app: var App) =
  ## Export this org file to Word (#+OTD_DOCX:, or <name>.docx), its
  ## CriticMarkup as tracked changes and comments, and the author and
  ## affiliation headers as an author block. Needs pandoc.
  let docx = docxOf(app)
  if docx.len == 0:
    app.msg = "otd: save the .org first, or add a  #+OTD_DOCX: /path.docx  line"; return
  if findExe(gPandoc).len == 0: (app.msg = "otd: pandoc not on PATH"; return)
  # Feed pandoc the org with the OTD header dropped and the #+AFFIL/#+AUTHOR_LIST/
  # #+AUTHOR_GROUP headers replaced (once, in place) by a generated author block.
  let authors = authorBlock(app)
  var raw: seq[string]
  for i in 0 ..< app.ed.getLineCount(): raw.add app.ed.getLineText(i)
  # Layout directives first (#+LANDSCAPE:/#+PAGEBREAK:/#+TITLEBLOCK:/#+SUPPLEMENT:):
  # #+TITLEBLOCK reads the #+AUTHOR_LIST names, which the substitution below removes.
  var usedLandscape = false
  var lines: seq[string]
  var authorsDone = false
  for ln in expandLayout(raw, ltDocx, usedLandscape):
    let low = strutils.strip(ln).toLowerAscii
    if low.startsWith("#+otd_docx:"): continue
    if low.startsWith("#+affil:") or low.startsWith("#+author_list:") or
       low.startsWith("#+author_group:"):
      if not authorsDone and authors.len > 0: lines.add authors
      authorsDone = true
      continue
    lines.add ln
  let laid = lines
  var toks: seq[string]
  let orgStashed = stash(hoistCriticEmphasis(prepTables(laid).join("\n")), toks)
  let orgTmp = getTempDir() / "otd-export.org"
  writeFile(orgTmp, orgStashed)
  let md = getTempDir() / "otd-export.md"
  # -s carries #+TITLE etc. as YAML metadata into the markdown.
  var (code, outp) = pandoc(@["-f", "org", "-t", orgToMdFormat, "--wrap=none", "-s", orgTmp, "-o", md])
  if code != 0: (app.msg = "pandoc org->md failed: " & outp.strip(); return)
  var doneIds: seq[int]
  var options: seq[string]                          # sub/superscript etc. settings apply
  for ln in lines:                                  # to the fragments as to the body
    if strutils.strip(ln).toLowerAscii.startsWith("#+options:"): options.add ln
  convertCriticTokens(toks, options)                # org -> md inside CriticMarkup too
  writeFile(md, unescapeRefs(criticToSpans(unstash(readFile(md), toks), doneIds)))
  # md -> docx: standalone (title), citeproc + bibliography (references),
  # pandoc-crossref (fig:/tbl: cross-refs), optional CSL + reference-doc.
  var dargs = @["-f", "markdown", "-t", "docx", "-s"]
  # Resolve relative image paths (e.g. [[file:media/fig.png]]) against the org's
  # directory -- pandoc runs on a copy in /tmp, so without this it can't fetch
  # them and drops the figures ("replacing image with description").
  let srcDir = if app.filePath.len > 0: parentDir(absolutePath(app.filePath))
               else: getCurrentDir()
  var rpaths = @[srcDir]
  if gMediaDir.len > 0:                        # e.g. gMediaDir = "graphs"
    rpaths.add (if isAbsolute(gMediaDir): gMediaDir else: srcDir / gMediaDir)
  dargs.add "--resource-path=" & rpaths.join($PathSep)   # PathSep: ':' / ';'
  # Buffer #+PANDOC_OPTIONS: (ox-pandoc style) supplement the config globals;
  # a set global (gCsl / gRefDoc) still wins, mirroring findBibs' gBib-first rule.
  let popts = pandocOpts(app)
  proc optVal(k: string): string =
    for (kk, vv) in popts:
      if kk == k: return vv
    ""
  let haveCrossref = findExe("pandoc-crossref").len > 0
  if haveCrossref: (dargs.add "--filter"; dargs.add "pandoc-crossref")
  dargs.add "--citeproc"
  # Extra filters and metadata declared in #+PANDOC_OPTIONS (pandoc-crossref is
  # already handled above, so skip it to avoid running the filter twice).
  for (kk, vv) in popts:
    if kk == "filter" and vv.len > 0 and not (vv == "pandoc-crossref" and haveCrossref):
      if findExe(vv).len > 0: (dargs.add "--filter"; dargs.add vv)
    elif kk == "metadata" and vv.len > 0:
      (dargs.add "--metadata"; dargs.add vv)
  let bibs = findBibs(app)
  for bib in bibs:
    if bib.len > 0 and fileExists(bib): dargs.add "--bibliography=" & bib
  let csl = if gCsl.len > 0: gCsl else: optVal("csl")
  if csl.len > 0: dargs.add "--csl=" & resolveRel(app, csl)
  let refdoc = if gRefDoc.len > 0: gRefDoc else: optVal("reference-doc")
  if refdoc.len > 0: dargs.add "--reference-doc=" & resolveRel(app, refdoc)
  dargs.add md; dargs.add "-o"; dargs.add docx
  (code, outp) = pandoc(dargs)
  if code != 0: (app.msg = "pandoc md->docx failed: " & outp.strip(); return)
  # Give inline section breaks (raw-OOXML <w:sectPr> for a landscape figure etc.)
  # the reference doc's running head / page numbers, which pandoc otherwise leaves
  # only on the final section.
  if refdoc.len > 0: discard propagateSectionChrome(docx)
  discard drawRuleRows(docx)                 # interior org table rules -> row borders
  # Embed the canonical org so re-import can recover cite keys / cross-refs / headers.
  let embedded = gEmbedSource and embedOrgSource(docx, app.ed.fullText())
  # ... and every bibliography (and the CSL) it cites from, so the citations
  # render and merge on a machine that does not have those files
  if embedded:
    var refs = refPathsOf(app.ed.fullText(), srcDir)
    for b in bibs:
      if not refs.anyIt(it.resolved == b): refs.add ("bib", "", b)
    if csl.len > 0:
      let c = resolveRel(app, csl)
      if not refs.anyIt(it.resolved == c): refs.add ("csl", "", c)
    discard embedReferenceFiles(docx, refs)
  if doneIds.len > 0: discard resolveDoneComments(docx, doneIds)
  app.msg = "otd: exported -> " & extractFilename(docx) &
            (if embedded: "  [+org]" else: "") &
            (if bibs.len > 0: "  [refs: " & extractFilename(bibs[0]) &
               (if bibs.len > 1: " +" & $(bibs.len - 1) else: "") & "]" else: "")

proc extend*(app: var App) =
  defcommand("otd-import", "Tracked: import .docx -> org (CriticMarkup)", otdImport)
  defcommand("otd-export", "Tracked: export org (CriticMarkup) -> .docx", otdExport)
  registerExport("docx", "Word document (.docx, tracked changes)", "otd-export")
