# Importing iTerm2 and Ghostty colour schemes

Thousands of terminal colour schemes are published as iTerm2 `.itermcolors` files or Ghostty theme files. Trellis can import either one: it converts the colours to a Trellis [theme](themes.md), derives the app chrome from them, and shows you the result before anything is saved.

**Status: proposed (draft), not implemented.** All requirements here are P1 unless marked P2.

Only colours are imported. Profiles, fonts, key mappings and any other setting in those files are ignored and listed in the review, as [Integrations](../integrations.md#configuration-import-and-export) already says for iTerm2 data.

## Requirements

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-TI01 | Recognise the format from the file's content, not only its name. A file that parses as an XML property list whose top-level dictionary holds at least one `Ansi N Color`, `Background Color` or `Foreground Color` key is iTerm2. A UTF-8 text file whose non-comment lines are all `key = value` and that sets at least one of `palette`, `background` or `foreground` is Ghostty. Anything else goes to the existing Trellis JSON validator (FR-TH04), and if that fails too the error says which three formats were tried. | An `.itermcolors` file renamed `scheme.txt` imports as iTerm2. A Ghostty theme with no extension imports as Ghostty. A `.theme.json` behaves exactly as today. A PNG gives "Not a Trellis theme, iTerm2 colour scheme or Ghostty theme", and nothing changes. |
| FR-TI02 | Parse iTerm2 files as data only. Only XML property lists are read; a binary property list is refused with "Save it as an XML property list". Entity declarations and external references are refused. Every colour dictionary needs `Red Component`, `Green Component` and `Blue Component` as finite numbers in 0–1; `Alpha Component` is ignored. | A binary plist, a plist with a `<!DOCTYPE` that declares an entity, a component of `1.5` or `NaN`, and a colour given as a string are all refused with the key path (`Ansi 3 Color.Red Component`), and the previous theme keeps working. |
| FR-TI03 | Convert iTerm2 colours to sRGB from their `Color Space`. `sRGB` is used as is; `P3` is converted from Display P3; `Calibrated` and a missing key are read as generic (calibrated) RGB, as iTerm2 does for older files. Converted values are clamped to 0–1 and rounded to the nearest 8-bit value. | A P3 pure red `(1, 0, 0)` is outside sRGB and becomes `#FF0000` after clamping; an sRGB `(0.5, 0.5, 0.5)` becomes `#808080`. A file without `Color Space` matches what iTerm2 shows for it within 1 step per channel (fixture values checked into the tests). |
| FR-TI04 | Parse Ghostty theme files strictly. Lines are `key = value`; blank lines and lines starting with `#` are skipped; whitespace around `=` is ignored. `palette = N=#RRGGBB` sets index N (0–255); the colour keys are those in the [mapping table](#mapping). Colours are `#RRGGBB` or `RRGGBB`, case-insensitive. Named colours (`red`) are refused with the line number. Any other key (a font, `window-padding-x`) is ignored and listed. A key given twice keeps the last value, as Ghostty does, and the review says so. | `palette = 3=#e0af68` sets ANSI yellow. `palette = 200=#123456` is ignored with the notice "colours 16–255 are derived by Trellis" (FR-TH09). `background = navy` is refused with "line 4: named colours aren't supported". `font-family = X` is listed as ignored. |
| FR-TI05 | Map terminal colours as in [Mapping](#mapping). The theme's `ansi` array needs all 16 colours: any the file leaves out are taken from the built-in theme for the detected appearance and listed as filled in. | An iTerm2 file without `Ansi 8 Color` imports with Trellis's bright black and the review lists "Ansi 8 (bright black): from Trellis Dark". |
| FR-TI06 | Choose the appearance from the background. A background whose relative luminance is under 0.2 is `dark`, otherwise `light`. A file without a background takes the built-in background for `dark`. The review shows the choice and lets the user switch it before saving. | Solarized Light's `#FDF6E3` imports as light and Solarized Dark's `#002B36` as dark; switching to light in the review changes which slot the theme can be selected for (FR-TH05) and which built-in fills the gaps. |
| FR-TI07 | Derive the chrome. With **Match the app to these colours** (the default), the `ui` fields are computed from the terminal colours as in [Deriving the chrome](#deriving-the-chrome). With **Keep Trellis's app colours**, the theme has no `ui` block and the chrome comes from the built-in theme (FR-TH02). | With the default, the sidebar of an imported Dracula is a slightly lighter purple-grey than its terminal; with the second choice it is Trellis Dark's. |
| FR-TI08 | Check contrast before saving. The theme is run through the same checks as an authored one (FR-TH07, [Contrast](themes.md#contrast)). A derived chrome field that would fail its target is replaced by the built-in value and listed; a terminal colour that fails is kept (the scheme's author chose it) and listed as a warning by field name. Saving is never blocked by a warning. | A scheme with grey-on-grey selection shows "selectionForeground on selectionBackground: 1.9:1 (4.5:1 recommended)" and can still be saved. A derived `ui.mutedForeground` under 4.5:1 becomes the built-in one and says so. |
| FR-TI09 | Name the theme safely. The name is the file's name without its extension, trimmed to 100 characters. The ID is `imported-` followed by the name lower-cased, with every run of characters outside `a-z0-9` turned into one `-`, trimmed to 64 characters in all. If that ID exists, `-2`, `-3`… is added. The `trellis-` prefix can never result. Both can be edited in the review before saving. | `Tokyo Night Storm.itermcolors` becomes **Tokyo Night Storm**, `imported-tokyo-night-storm`. Importing it again offers `imported-tokyo-night-storm-2` and a **Replace theme** choice (FR-TH03). A file named `trellis-dark.itermcolors` becomes `imported-trellis-dark`. |
| FR-TI10 | Review before installing. Importing opens the review: a live sample (normal and muted text, ANSI 0–15, selection, cursor, a status example), the detected format and appearance, the chrome choice, the name and ID, and three lists: mapped, filled in from the built-in, and ignored. **Preview in Workspace** applies it temporarily; **Save** installs it; **Save & Use** also selects it for its appearance slot; **Cancel**, Esc, leaving Themes or closing Settings restores the exact previous appearance, as theme previews do today. | Cancel after **Preview in Workspace**: every pane and the chrome return to the previous colours and nothing is written to `Themes/`. Save writes one `<id>.theme.json` that passes FR-TH04 and reloads (**Reload Themes**) unchanged. |
| FR-TI11 | Write a normal Trellis theme. The installed file is version 1 JSON exactly like an authored one: no reference to the source format, file name or path. It is exported, replaced and deleted like any custom theme. | Export the imported theme and import the exported file on another Mac: it is identical. `grep -i iterm` on the file finds nothing. |
| FR-TI12 | Accept files by every theme route. **Settings → Themes → Import…** offers `.theme.json`, `.itermcolors` and any file (for Ghostty); dropping one or more files on the Themes list imports them; the file picker allows several files. | Dragging an `.itermcolors` file from Finder onto the Themes list opens its review. |
| FR-TI13 (P2) | Import a folder of schemes in one go. Choosing a folder, or dropping several files, imports up to 500 files with the default choices, without a review per file, and then shows one summary: installed, skipped (an ID that exists; nothing is replaced), and refused (with the reason). Nothing is selected or previewed. | Importing a folder with 3 good files, 1 already installed and 1 PNG installs 3, skips 1 and refuses 1, all listed. The previously selected themes stay selected. |
| FR-TI14 | Keep failures harmless. A file over 256 KiB, a conversion error, or a write failure leaves the theme library and appearance as they were and names the file and the reason. A batch (FR-TI13) installs each good file on its own; one failure never removes an installed one. | Fill the disk during **Save**: the error shows, `Themes/` holds no partial file, and the previous theme is still in use. |
| FR-TI15 | Make the review accessible and localised. Every control has a label; the sample swatches are named ("ANSI 1, red, #FF5555"); warnings are text with a symbol; the lists are read in order. All UI text goes through `L(…)` (FR-LN); the API and CLI report in English. | VoiceOver reads each swatch with its name and value and each warning with the fields it names. |

## Mapping

| Trellis field | iTerm2 key | Ghostty key |
| --- | --- | --- |
| `terminal.background` | `Background Color` | `background` |
| `terminal.foreground` | `Foreground Color` | `foreground` |
| `terminal.cursor` | `Cursor Color` | `cursor-color` |
| `terminal.cursorText` | `Cursor Text Color` | `cursor-text` |
| `terminal.selectionBackground` | `Selection Color` | `selection-background` |
| `terminal.selectionForeground` | `Selected Text Color` | `selection-foreground` |
| `terminal.ansi[0…15]` | `Ansi 0 Color` … `Ansi 15 Color` | `palette = 0=…` … `palette = 15=…` |

Ignored, and listed: iTerm2's `Bold Color`, `Link Color`, `Badge Color`, `Tab Color`, `Underline Color`, `Cursor Guide Color` and every `(Light)`/`(Dark)` variant key; Ghostty's `palette` 16–255 and every non-colour key. Trellis has no field for them, and colours 16–255 follow FR-TH09.

A file with `(Light)` and `(Dark)` variants of the same key (iTerm2's dual-appearance export) imports the variant matching the detected appearance, and the review offers **Import the other variant too**, which installs a second theme for the other slot.

## Deriving the chrome

`mix(a, b, t)` is linear interpolation in sRGB from `a` to `b` by `t`. `bg` and `fg` are the terminal background and foreground.

| `ui` field | Value |
| --- | --- |
| `background` | `bg` |
| `surface` | `mix(bg, fg, 0.05)` |
| `sidebarBackground` | `mix(bg, fg, 0.03)` on dark, `mix(bg, fg, 0.04)` on light |
| `foreground`, `activeTabForeground` | `fg` |
| `mutedForeground` | `mix(fg, bg, 0.35)` |
| `border` | `mix(bg, fg, 0.14)` |
| `activeTabBackground` | `mix(bg, fg, 0.09)` |
| `accent`, `focusRing` | ANSI 4 (blue), or ANSI 12 if 4 is under 3:1 on `bg` |
| `success` / `warning` / `error` | ANSI 2 / 3 / 1, each replaced by its bright variant if that reaches 3:1 and the normal one doesn't |

Each derived pair is then checked against its [contrast target](themes.md#contrast). A field that misses it takes the built-in value for the appearance (FR-TI08). The coefficients are part of the contract: changing them changes every newly imported theme, so it needs a docs change, while themes already installed keep their written values.

## API and CLI

`theme.import` and `theme.validate` gain an optional `format`: `trellis` (the default, today's behaviour), `itermcolors`, `ghostty` or `auto`. With any format other than `trellis`, `documentText` is required (`document` is `-32602`), and two more optional parameters apply:

| Parameter | Values | Default |
| --- | --- | --- |
| `chrome` | `derive`, `keep` (FR-TI07) | `derive` |
| `appearance` | `dark`, `light` (overrides FR-TI06) | detected |
| `name`, `id` | as FR-TI09; `id` must not start with `trellis-` | derived from `name`, which is required (the API has no file name) |

The result adds a `conversion` object: `format`, `appearance`, `mapped`, `filled`, `ignored` (field or key names) and `warnings` (`{fields, ratio, target}`). `theme.validate` with a format returns the theme document it would install plus `conversion`, and installs nothing. Errors keep today's codes: a file that can't be parsed or converted is `-32602` naming the key path or `line N` in `data.fields`, as an invalid Trellis theme is today; an existing ID without `replace: true` is `CONFLICT`. Capabilities are unchanged (theme.write to import, theme.read to validate). Variant pairs (the `(Light)`/`(Dark)` keys) import one variant per call, chosen by `appearance`.

The CLI passes the format through:

```text
trellis theme import FILE [--format auto|trellis|itermcolors|ghostty] [--chrome derive|keep]
                          [--appearance dark|light] [--name NAME] [--replace]
trellis theme validate FILE [--format …]
```

`--format` defaults to `auto` in the CLI (the API's default stays `trellis`, so existing clients are unchanged), and `--name` defaults to the file name without its extension. Folder import (FR-TI13) is UI only; a script loops over files.

## Security

- Parsing is pure data: `PropertyListSerialization` with the XML format only, after a size check and a scan that refuses `<!DOCTYPE` with `<!ENTITY`, and a line-based parser for Ghostty. Nothing in a file is executed, followed (URLs, includes, `config-file`) or fetched.
- Imported files go through the same validator as authored ones before anything is written (FR-TH04), and the written file is version 1 JSON only.
- Importing never sends bytes to terminal sessions (as today).

## Persistence and privacy

The source file isn't kept, copied or remembered; only the converted theme is written to `<state-dir>/Themes/<id>.theme.json` (owner-only, atomic, as today). The review's state and any workspace preview are never persisted (development rules).

## Contract changes

- [Themes → Installation and persistence](themes.md#installation-and-persistence): "Importing copies the file" becomes "importing a Trellis theme copies the file; importing another format writes the converted theme (FR-TI11)".
- FR-TH03 gains the import formats by reference to this page.
- [Methods → Themes](../api/methods.md#themes-and-appearance): `theme.import` and `theme.validate` gain `format`, `chrome`, `appearance`, `name`, `id` and the `conversion` result; [CLI](../api/cli.md#commands) gains the flags above.
- [Integrations](../integrations.md#configuration-import-and-export): name colour schemes as the supported part of iTerm2 and Ghostty data.

## Unit tests

All parsers take `Data` and the file name, and the conversion takes the built-in themes as an argument, so no test touches the real state directory or the system colour panel.

| Test class | Tests | Covers |
| --- | --- | --- |
| `ThemeImportTests` (new, TrellisCoreTests) | `testDetectsITermColorsByContentNotExtension`, `testDetectsGhosttyWithoutExtension`, `testUnknownFileNamesAllThreeFormats` | FR-TI01 |
| | `testRefusesBinaryPropertyList`, `testRefusesEntityDeclaration`, `testRefusesOutOfRangeAndNonFiniteComponents`, `testIgnoresAlphaComponent` | FR-TI02 |
| | `testSRGBColorSpaceIsExact`, `testP3IsConvertedAndClamped`, `testCalibratedAndMissingColorSpaceMatchFixtures`, `testRoundsToNearestByte` | FR-TI03 |
| | `testGhosttyPaletteAndColorKeys`, `testGhosttyAcceptsHexWithoutHash`, `testGhosttyRefusesNamedColorsWithLineNumber`, `testGhosttyIgnoresNonColorKeysAndPalette16Plus`, `testGhosttyDuplicateKeyLastWinsAndIsReported` | FR-TI04 |
| | `testMissingAnsiColorsFilledFromBuiltInAndListed`, `testIgnoredITermKeysAreListed`, `testDualAppearanceFilePicksMatchingVariant` | FR-TI05, Mapping |
| | `testDarkAndLightDetectionAtLuminanceThreshold`, `testMissingBackgroundDefaultsToDark`, `testAppearanceOverrideChangesFallbacks` | FR-TI06 |
| | `testDerivedChromeMatchesFormulaTable`, `testKeepChromeOmitsUIBlock`, `testAccentFallsBackToBrightBlueBelowThreeToOne` | FR-TI07 |
| | `testFailingDerivedFieldUsesBuiltInAndIsListed`, `testFailingTerminalPairIsKeptAsWarning` | FR-TI08 |
| | `testNameFromFileNameTrimmedTo100`, `testIDSlugAndCollisionSuffix`, `testNeverProducesReservedPrefix`, `testIDTrimmedTo64IncludingSuffix` | FR-TI09 |
| | `testConvertedThemePassesValidatorAndRoundTrips`, `testConvertedThemeHasNoSourceReference` | FR-TI11 |
| | `testOversizedFileIsRefusedBeforeParsing` | FR-TI14 |
| `ThemeImportReviewTests` (new) | fuzzed plists and Ghostty lines (truncated, deeply nested, 10,000 keys, invalid UTF-8) never crash and never produce an invalid theme | FR-TI02, FR-TI04, FR-TI14 |
| `ThemeLibraryTests` | `testImportedThemeInstallIsAtomicAndKeepsPreviousOnWriteFailure`, `testBatchImportSkipsExistingAndKeepsInstalledOnLaterFailure` | FR-TI13, FR-TI14 |
| `ThemePreviewTests` (TrellisUITests) | `testImportPreviewCancelRestoresExactAppearance`, `testSaveAndUseSelectsMatchingSlot`, `testDroppedFilesOpenReview` | FR-TI10, FR-TI12 |
| `CatalogV2Tests` | `testThemeImportFormatParamsDeclared`, `testDocumentWithNonTrellisFormatIsInvalidParams` | API |
| `ThemeAutomationTests` (TrellisUITests) | `testThemeImportITermReturnsConversionReport`, `testThemeValidateWithFormatInstallsNothing`, `testReservedIDIsRefused` | API |
| `CLITests` | `testThemeImportAutoDetectsFormatAndDefaultsNameToFileName` | CLI |
| `LocalizationTests` | the new keys are in every table (`scripts/localization-keys.py --check`) | FR-TI15 |

Fixtures: a handful of permissively licensed schemes in both formats, plus hand-made edge files, under `Tests/TrellisCoreTests/Fixtures/ThemeImport/`, each with its expected Trellis JSON.

## Manual checks

- Import ten popular schemes of each format and compare them side by side with the source app: **pending**.
- VoiceOver walk of the review sheet: **pending**.
- Drag and drop from Finder, including several files at once: **pending**.

## Not included

- Importing anything other than colours: fonts, cursor style, padding, key maps, profiles.
- Colours 16–255, bold, link and underline colours (Trellis has no theme fields for them).
- Watching a scheme file for changes; re-import instead.
- Shipping more built-in families. Import makes the long tail available without growing the bundle, so built-ins stay curated (P2 only if users ask for a specific family).
