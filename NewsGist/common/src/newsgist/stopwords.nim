## Stop words (German + English) for the term-frequency scorer. Lower case.
import std/[sets, strutils]

const StopList = """
der die das den dem des ein eine einen einem einer eines und oder aber doch denn
sondern nicht kein keine keinen keinem keiner ist sind war waren wird werden wurde
wurden worden wurde hat haben hatte hatten sein seine seinen seinem seiner ihr ihre
ihren ihrem ihrer er sie es wir ihr man sich mich dich uns euch ihm ihn ihnen
mit von zu zum zur bei nach aus auf an in im am um für über unter vor durch gegen
ohne bis seit als wie wenn dass daß ob weil da so auch noch schon nur sehr mehr
weniger viel viele vielen kann können konnte könnte soll sollen sollte muss müssen
musste will wollen wollte darf dürfen diese dieser dieses diesen diesem jede jeder
jedes jeden jedem alle allen aller alles andere anderen anderer hier dort dann
dabei dazu damit davon dafür dagegen daher deshalb deswegen jedoch zudem außerdem
nun bereits etwa rund laut seit während nachdem obwohl bzw ca usw etc
the a an and or but nor not no is are was were be been being am do does did
has have had having of in on at to for from by with about against between into
through during before after above below up down out off over under again then
once here there when where why how all any both each few more most other some
such only own same so than too very can will just should now it its it's he she
they them their his her him we you your i my me our us this that these those
who whom whose which what said says say also would could may might must shall
"""

let stopWords = block:
  var s = initHashSet[string]()
  for w in StopList.splitWhitespace: s.incl w
  s

proc isStopWord*(w: string): bool = w in stopWords
