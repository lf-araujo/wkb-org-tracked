## test_align -- paragraph alignment: heavily edited short paragraphs stay
## paired with their original instead of coming back as new text.
##   nim c -r --hints:off --path:core tests/test_align.nim
import otdcore

var fails = 0
template check(name: string; cond: bool) =
  if cond: echo "ok   ", name
  else: echo "FAIL ", name; inc fails

let canon = @["A demo paper: four authors, a preprint, then peer review.",
              "We extend Carberry's lemma and Ben's earlier result."]
let mangled = @["A demo paper: four authors, a preprint, then peer review.",
                "We extend Carberry's dafasdafd lem mmmmddddda and Ben's earddddlier result."]
let al = alignParagraphsEx(canon, mangled)
check "a heavily edited last paragraph pairs with its original",
  al.aligned[1] == mangled[1] and al.used[1]
let middle = alignParagraphsEx(@["First paragraph of the text here.", "Short one.",
                                 "Third paragraph, untouched, long enough to match."],
                               @["First paragraph of the text here.", "Xyz qq one!",
                                 "Third paragraph, untouched, long enough to match."])
check "an edited paragraph between matching neighbours pairs with its original",
  middle.aligned[1] == "Xyz qq one!" and middle.used[1]
let unrelated = alignParagraphsEx(@["Methods are described in full here."],
                                  @["Completely different text of another kind entirely, long."])
check "unrelated text of a different size is not paired", unrelated.aligned[0] == ""

if fails > 0:
  echo fails, " FAILURES"
  quit 1
echo "all ok"
