# Search checks on macOS

These checks use synthetic material, installed fonts and the Command Line Tools SDK. The
launcher uses Spotlight. The comparison program below runs independently and does not
register a provider, download models or touch MacHUD settings.

## Launcher, Spotlight and Sift

Run from the MacHUD checkout with HUDKit and Sift beside it.

```sh
MACHUD_TEST_INDEXED_FONTS=1 MACHUD_TEST_SDK_SEARCH=1 swift test --filter 'FileNamePredicateTests|ContentSearchTests'
python3 scripts/search-eval/probe.py
HUD_NO_ANNOUNCE=1 ./build.sh debug
(cd ../sift && HUD_NO_ANNOUNCE=1 ./build.sh debug)
python3 scripts/search-smoke.py
```

The optional XCTest probes require indexed SF fonts in `/Library/Fonts` and text in
`/Library/Developer/CommandLineTools`. The importer probe creates a temporary folder under
`dev/tasks`. It tests Markdown, text, RTF, DOCX, a PDF with an identifier on page three,
a near miss and an image-only PDF. It asks Spotlight to index this folder and checks for a
known filename before reporting indexed matches. An inconclusive filename control means the
importer observations stand on their own. A working importer alone does not prove a path
can be found through Spotlight.

The smoke test opens temporary instances of both built apps and uses private config,
discovery and sockets. It signs a disposable copy of Sift with a unique socket and checks
preview, offscreen rendering, both handoffs and loss of access on removal or a malformed
settings file. It needs a GUI session. It leaves the system clipboard and global shortcuts alone.

## Local semantic search integration

On Apple silicon with MacHUD built, `python3 scripts/search-eval/semantic-smoke.py --download`
explicitly downloads the 874 MB helper and model. The test exports synthetic fixtures,
uses a private config and socket, pauses and resumes indexing, checks a screenshot and
a literal ID, then tests revocation and removal against the original bytes. It deletes
the temporary directory on exit. No existing DigUp installation is needed.

## Offline comparison

```sh
mkdir -p dev/tasks
run=$(mktemp -d "$PWD/dev/tasks/evaluation.XXXXXX")
swiftc "$PWD/scripts/search-eval/evaluate.swift" -o "$run/evaluate"
/usr/bin/time -l "$run/evaluate" --export "$run/sample"
```

Omit `--export` to run in memory. With export, the destination must be new. Only
`sample/corpus` contains searchable input. Its siblings are answer keys in the
[DigUp evaluation format](https://github.com/ARahim3/DigUp/blob/dc2651ad8299160bbe91e972f857e1a1599a8419/Sources/digup/main.swift).
Keep these keys and any derived index outside the corpus. Each export uses its own absolute
base path and is disposable. No third-party executable is invoked.

[Fixtures](fixtures.tsv) are tab-separated split, source and descriptive query. Row order
sets the file ID and modality. Odd zero-based rows are text rendered into PNG images,
recognized with Vision's fast English text recognizer. The exported PNGs carry the macOS
`com.apple.metadata:kMDItemIsScreenCapture` extended attribute. Preserve it when copying the
corpus so [DigUp classifies the images as screenshots](https://github.com/ARahim3/DigUp/blob/aeb904772ef73462a8db35e099356b6f8327b244/Sources/DigUpKit/Rules.swift#L125-L133)
and runs OCR. Check that the index contains 30 screenshots and 30 documents before scoring.
Both rankers see the same text and generated invoice IDs. The keyword score uses query-word
coverage, with a bonus for a literal match. The hybrid adds positive cosine similarity from
the installed English sentence embedding. A candidate needs a literal match, at least half
the query words, or a cosine of at least 0.55 in the hybrid run.

Use the 20 tuning queries separately. Report top-one, top-five and mean reciprocal rank
for the 40 held-out descriptions and their 40 ID controls. The screenshot count is a subset
of top-five. For the ten absent queries, count queries returning any result. A missing
expected path does not measure abstention, so inspect returned hits separately when using
another engine. Latencies are in-memory rankings, excluding the bar, disk and worker startup.
The small English sample measures text retrieval and OCR, with no visual understanding,
page localization or real-world distribution claims.
