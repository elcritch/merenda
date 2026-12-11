# Yoggy

Yoggy is a documentation browser built with Merenda. It searches API
documentation sets and renders their pages natively with NimKit's Markdown view.

## Build and run

Run `nim install_yoggy` from the repository root to build and install Yoggy with
its icon. See the [source install guide](install-apps.md) for platform
requirements and install locations.

You can also build and run it from the checkout.

```sh
atlas install -tuk --features:yoggy
nim c -o:yoggy apps/yoggy/yoggy.nim
./yoggy               # open the browser
./yoggy tables.hash   # open it with a search
```

With no documentation installed, the first launch downloads Nim's
documentation from [DevDocs](https://devdocs.io) in the background; the page
shows a spinner until it opens at the documentation's overview.

## Languages

The menu above the search field picks the documentation to search. It offers
Nim and Nimony, plus any other installed sets. Choosing one that is not
installed downloads it. Each language opens at its overview page.

## Search

Type in the search field to filter as you type. Matching is fuzzy, so `toupasc`
finds `toUpperAscii`. Exact names rank first, then names that start with the
query.

- Prefix a module to narrow a search: `strutils.toupper`.
- Overloads show their parameter types, such as `hash(string, int, int)`.
- Use Up and Down to move through results; each selection opens its page and
  scrolls to the entry. Return moves focus to the page.
- With an empty search, the results list every module and guide.
- The second column names each result's module, or for guides, the guide.

Links between pages stay in Yoggy; web links open in your browser.

## Reading

The toolbar above the page holds:

- **Go to section…** lists the page's headings. Pick one, or type to narrow
  the list, then press Return.
- A theme menu. *Automatic* follows the window's light or dark appearance;
  the other choices are NimKit's bundled reader themes.
- **A−** and **A+**, which change the text size and keep the open section in view.

## Documentation sets

Yoggy reads DevDocs' format: an `index.json` of searchable entries and a
`db.json` of pages. Install any set by its DevDocs name:

```sh
yoggy --install nim
yoggy --install python~3.12
yoggy --list
```

Nimony has no DevDocs set. `yoggy --install nimony` downloads the Markdown
guides in the `doc/` folder of [nim-lang/nimony](https://github.com/nim-lang/nimony)
and stores them in the same layout. Each heading becomes a search entry, and a
generated contents page lists the guides.

Sets are stored under your data directory, such as
`~/.local/share/yoggy/docsets/<name>/`. Installing a set again replaces it.

## How pages are rendered

Documentation pages use a small subset of HTML: headings, paragraphs, lists,
definition lists, tables, code and links. Yoggy converts that subset to
Markdown and lets NimKit's Markdown view handle layout, links and code
highlighting. Scripts, styles and form controls are dropped. Other elements
show their text, and `htmlToMarkdown` reports them in `unknownTags` so new
documentation sets can be checked for missing support.
