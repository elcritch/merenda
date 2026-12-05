# Yoggy

Yoggy is a documentation browser built with Merenda. It searches API
documentation sets and renders their pages natively with NimKit's Markdown view.

## Build and run

```sh
atlas install -tuk --features:yoggy
nim c -o:yoggy src/merenda/yoggy/yoggy.nim
./yoggy               # open the browser
./yoggy tables.hash   # open it with a search
```

With no documentation installed, the first launch downloads Nim's standard
library documentation from [DevDocs](https://devdocs.io) in the background.

## Search

Type in the search field to filter as you type. Matching is fuzzy, so `toupasc`
finds `toUpperAscii`. Exact names rank first, then names that start with the
query.

- Prefix a module to narrow a search: `strutils.toupper`.
- Overloads show their parameter types, such as `hash(string, int, int)`.
- Use Up and Down to move through results; each selection opens its page and
  scrolls to the entry. Return moves focus to the page.
- With an empty search, the results list every module and guide.

Links between pages stay in Yoggy; web links open in your browser.

## Documentation sets

Yoggy reads DevDocs' format: an `index.json` of searchable entries and a
`db.json` of pages. Install any set by its DevDocs name:

```sh
yoggy --install nim
yoggy --install python~3.12
yoggy --list
```

Sets are stored under your data directory, such as
`~/.local/share/yoggy/docsets/<name>/`. Installing a set again replaces it.

## How pages are rendered

Documentation pages use a small subset of HTML: headings, paragraphs, lists,
definition lists, tables, code and links. Yoggy converts that subset to
Markdown and lets NimKit's Markdown view handle layout, links and code
highlighting. Scripts, styles and form controls are dropped. Other elements
show their text, and `htmlToMarkdown` reports them in `unknownTags` so new
documentation sets can be checked for missing support.
