## test_refs -- reference files travel inside the docx: every #+bibliography:
## (a paper may list several) and the CSL, in a customXml part and in the
## docProps fallback that survives Word stripping customXml; localized into
## another folder, the org's headers point at the copies.
##   nim c -r --hints:off --path:core tests/test_refs.nim
import std/[os, osproc, strutils, tables]
import zippy/ziparchives
import otdcore, plainzip

var fails = 0
template check(name: string; cond: bool) =
  if cond: echo "ok   ", name
  else: echo "FAIL ", name; inc fails

let dir = getTempDir() / "otd-refs-" & $getCurrentProcessId()
createDir(dir / "bib")
writeFile(dir / "bib" / "main.bib", "@article{lecun2015, title={Deep learning}, note={]]> edge}}\n")
writeFile(dir / "extra.bib", "@book{carberry2019, title={On the lemma}}\n")
writeFile(dir / "style.csl", "<style>apa-ish</style>\n")
let org = "#+TITLE: T\n#+bibliography: bib/main.bib\n#+bibliography: extra.bib\n" &
          "#+PANDOC_OPTIONS: csl:style.csl\n\nText [cite:@lecun2015] and [cite:@carberry2019].\n"
writeFile(dir / "paper.org", org)
doAssert execCmdEx("pandoc " & quoteShell(dir / "paper.org") & " -o " &
                   quoteShell(dir / "paper.docx")).exitCode == 0
doAssert embedOrgSource(dir / "paper.docx", org)

let refs = refPathsOf(org, dir)
check "every #+bibliography: and the csl are found", refs.len == 3 and
  refs[0].kind == "bib" and refs[1].kind == "bib" and refs[2].kind == "csl"
check "embedded", embedReferenceFiles(dir / "paper.docx", refs)
var got = extractReferenceFiles(dir / "paper.docx")
check "both bibliographies and the style come back", got.len == 3 and
  got[0].content == readFile(dir / "bib" / "main.bib") and
  got[1].content == readFile(dir / "extra.bib") and got[2].kind == "csl"
check "the org source is still there", extractOrgSource(dir / "paper.docx") == org
check "pandoc still reads the file",
  execCmdEx("pandoc -f docx -t plain " & quoteShell(dir / "paper.docx")).exitCode == 0

# Word strips customXml on save: the docProps copy must carry them
var parts: OrderedTable[string, string]
block:
  let r = openZipArchive(dir / "paper.docx")
  defer: r.close()
  for p in r.walkFiles:
    if not p.startsWith("customXml/"): parts[p] = r.extractFile(p)
writeFile(dir / "saved-by-word.docx", createPlainZip(parts))
got = extractReferenceFiles(dir / "saved-by-word.docx")
check "after Word drops customXml, the docProps copy has all three", got.len == 3 and
  got[0].content == readFile(dir / "bib" / "main.bib")

# another machine: localize into a round folder
let local = localizeReferences(org, got, dir / "round")
check "the headers now point at the local copies",
  ("#+bibliography: " & dir / "round" / "main.bib") in local and
  ("#+bibliography: " & dir / "round" / "extra.bib") in local and
  ("csl:" & dir / "round" / "style.csl") in local and
  fileExists(dir / "round" / "extra.bib")
check "the body is untouched", "Text [cite:@lecun2015] and [cite:@carberry2019]." in local
check "bibPathsOf sees both", bibPathsOf(local, "/nowhere").len == 2

# a sibling .bib the org never named still travels, and gets a header
let bare = "#+TITLE: U\n\nText [cite:@carberry2019].\n"
writeFile(dir / "bare.org", bare)
doAssert execCmdEx("pandoc " & quoteShell(dir / "bare.org") & " -o " &
                   quoteShell(dir / "bare.docx")).exitCode == 0
discard embedOrgSource(dir / "bare.docx", bare)
discard embedReferenceFiles(dir / "bare.docx", @[("bib", "", dir / "extra.bib")])
let lb = localizeReferences(bare, extractReferenceFiles(dir / "bare.docx"), dir / "r2")
check "an unnamed sibling .bib gets its own header",
  ("#+bibliography: " & dir / "r2" / "extra.bib") in lb and lb.startsWith("#+TITLE: U\n#+bibliography:")

removeDir(dir)
if fails > 0:
  echo $fails, " FAILURES"
  quit 1
echo "all ok"
