## Plain (non-ZIP64) zip archives, for .docx files.
##
## zippy's createZipArchive always writes ZIP64 records, even for a few
## kilobytes, and pandoc (Haskell's zip-archive) cannot read ZIP64: "Can't
## read ZIP64 archive". Word writes the classic format, so do we: deflate
## via zippy, entries in the order given ([Content_Types].xml first, as
## Word expects), no extra fields. Archives that would need ZIP64 (an entry
## or the whole over 4 GiB, more than 65535 entries) are refused.

import std/[tables, times]
import zippy, zippy/crc

type PlainZipError* = object of CatchableError

proc add16(s: var string; v: uint16) =
  s.add char(v and 0xff)
  s.add char(v shr 8)

proc add32(s: var string; v: uint32) =
  for i in 0 .. 3: s.add char((v shr (8 * i)) and 0xff)

proc msdos(t: Time): (uint16, uint16) =
  let dt = t.local()
  let time = (dt.hour.uint16 shl 11) or (dt.minute.uint16 shl 5) or (dt.second div 2).uint16
  let date = (max(0, dt.year - 1980).uint16 shl 9) or (dt.month.uint16 shl 5) or
             dt.monthday.uint16
  (time, date)

proc createPlainZip*(entries: OrderedTable[string, string]): string =
  ## A classic zip of `entries` (name -> contents), in order.
  if entries.len > 0xffff: raise newException(PlainZipError, "too many entries for a plain zip")
  let (mtime, mdate) = msdos(getTime())
  type Rec = tuple[name: string; offset, size, csize: int; crc: uint32; meth: uint16]
  var recs: seq[Rec]
  for name, contents in entries:
    if name.len == 0 or name[0] == '/':
      raise newException(PlainZipError, "bad entry name: " & name)
    let crc = crc32(contents)
    var data = contents
    var meth = 0'u16
    if contents.len > 0:
      let packed = compress(contents, BestSpeed, dfDeflate)
      if packed.len < contents.len:
        data = packed
        meth = 8
    if contents.len >= 0xffffffff or data.len >= 0xffffffff or result.len >= 0xffffffff:
      raise newException(PlainZipError, "entry too large for a plain zip: " & name)
    recs.add (name, result.len, contents.len, data.len, crc, meth)
    result.add32 0x04034b50'u32           # local file header
    result.add16 20                        # version needed
    result.add16 (1'u16 shl 11)            # UTF-8 names
    result.add16 meth
    result.add16 mtime
    result.add16 mdate
    result.add32 crc
    result.add32 uint32(data.len)
    result.add32 uint32(contents.len)
    result.add16 uint16(name.len)
    result.add16 0                         # no extra field
    result.add name
    result.add data
  let cdStart = result.len
  for r in recs:
    result.add32 0x02014b50'u32           # central directory header
    result.add16 20                        # made by
    result.add16 20                        # needed
    result.add16 (1'u16 shl 11)
    result.add16 r.meth
    result.add16 mtime
    result.add16 mdate
    result.add32 r.crc
    result.add32 uint32(r.csize)
    result.add32 uint32(r.size)
    result.add16 uint16(r.name.len)
    result.add16 0                         # extra
    result.add16 0                         # comment
    result.add16 0                         # disk
    result.add16 0                         # internal attributes
    result.add32 0                         # external attributes
    result.add32 uint32(r.offset)
    result.add r.name
  let cdSize = result.len - cdStart
  if result.len >= 0xffffffff: raise newException(PlainZipError, "archive too large for a plain zip")
  result.add32 0x06054b50'u32             # end of central directory
  result.add16 0
  result.add16 0
  result.add16 uint16(recs.len)
  result.add16 uint16(recs.len)
  result.add32 uint32(cdSize)
  result.add32 uint32(cdStart)
  result.add16 0

proc createPlainZip*(entries: Table[string, string]): string =
  ## Unordered input: [Content_Types].xml first, the rest as they come.
  var ordered: OrderedTable[string, string]
  if entries.hasKey("[Content_Types].xml"):
    ordered["[Content_Types].xml"] = entries["[Content_Types].xml"]
  for k, v in entries:
    if k != "[Content_Types].xml": ordered[k] = v
  createPlainZip(ordered)
