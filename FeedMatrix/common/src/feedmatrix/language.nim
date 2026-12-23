## The program's language: `lang/feedmatrix-<locale>.mo` next to the program, one file per language; the texts in the
## source are English. "auto" = the language of the system.
import std/[os, algorithm]
import gettext_i18n

const
  AutoLanguage* = "auto"
  SourceLanguage* = "en"

var langDir* = getAppDir() / "lang"

proc languageChoices*(): seq[string] =
  ## What the setting can be: "auto", English and every language with a file.
  @[AutoLanguage, SourceLanguage] & sorted(availableLanguages(langDir, "feedmatrix"))

proc applyLanguage*(name: string) =
  setLocale(if name == AutoLanguage: "" else: name)
