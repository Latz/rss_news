## The program's language: `lang/feedmatrix-<locale>.mo` next to the program, one file per language; the texts in the
## source are English. "auto" = the language of the system.
##
## Input:  the language's name (applyLanguage); the files in langDir.
## Output: the texts of tr() in that language from now on; the names there are to choose from.
import std/[os, algorithm]
import gettext_i18n

const
  AutoLanguage* = "auto"
  SourceLanguage* = "en"

var langDir* = getAppDir() / "lang"

proc languageChoices*(): seq[string] =
  ## What the setting can be: "auto", English and every language with a file.
  ## Input:  none (the .mo files in langDir)
  ## Output: the names, "auto" and "en" first
  @[AutoLanguage, SourceLanguage] & sorted(availableLanguages(langDir, "feedmatrix"))

proc applyLanguage*(name: string) =
  ## Sets the language of the texts.
  ## Input:  name: "auto" (the system's) or a language
  ## Output: the gettext locale; a language without a file shows the English texts
  setLocale(if name == AutoLanguage: "" else: name)
