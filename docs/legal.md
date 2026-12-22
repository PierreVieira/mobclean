# Privacy policy and terms of use

The texts are written in the site's repository (`mobclean-site`, `static/legal`), one Markdown file
per text and language: `<privacy|terms>.<en|pt-BR|es>.md`. That repository's `docs/legal.md` says how
to change them and the only Markdown they may have. `mobclean privacy`, `mobclean terms` and the Mac
app show those same files.

## One reader

`internal/legal` carries, downloads, saves and parses the texts. `mobclean privacy` and
`mobclean terms` print them, and with `--json` they print the parsed blocks, which the app draws
([cli-json.md](cli-json.md#privacyterms---json)). The app always has the CLI of its own version inside
it, so there is one parser, one cache and one copy of the files to keep right.

## Which copy is shown

1. Someone opens a text: the command runs, or the app's window shows it. Nothing else asks for one:
   not a launch, a scan or a clean. The privacy policy promises this.
2. mobclean asks `https://mobclean.app/legal/<text>.<language>.md`, with the `ETag` of the copy it
   saved in `If-None-Match`, and waits 3 seconds at most. It sends nothing else about you or your Mac.
3. A text it can read is shown and saved, in `~/Library/Application Support/mobclean/legal` (under
   `MOBCLEAN_HOME`, if set). `304` shows the saved one.
4. On anything else (offline, an error, a redirect, a page that isn't one of the texts, Markdown this
   version doesn't know) it shows the copy it has, and says so: the saved one or the release's,
   whichever was updated last.

The app shows the copy at once (`--offline`) and puts the site's text in its place when it arrives.

## Refreshing the copy

`internal/legal/texts` is the only copy in this repository; the build embeds it. Before a release, or
whenever the site's texts change, copy them again from a checkout of the site next to this one:

```bash
cp ../mobclean-site/static/legal/*.md internal/legal/texts/
go test ./internal/legal
```

Or from the live site:

```bash
for f in {privacy,terms}.{en,pt-BR,es}.md; do curl -fsS "https://mobclean.app/legal/$f" -o "internal/legal/texts/$f"; done
```

The test fails when a file has something mobclean can't read, or when the three languages of a text
differ in date or sections. Don't edit the copies here.

A new kind of block needs support here, in a release, before the site uses it: older versions refuse
the whole text and keep showing the copy they have.

## Trying the download

`MOBCLEAN_SITE` names another site. With the site's checkout next to this one:

```bash
python3 -m http.server 8000 --directory ../mobclean-site/static
MOBCLEAN_SITE=http://localhost:8000 MOBCLEAN_HOME=/tmp/mobclean-try go run ./cmd/mobclean terms
```

Python's server sends no `ETag`, so this tries the download, not the `304`; `internal/legal`'s tests
cover that one.
