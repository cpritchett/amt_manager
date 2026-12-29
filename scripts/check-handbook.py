"""Check local links and fragments in the generated GitHub Pages project."""
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import unquote, urlsplit


class Page(HTMLParser):
    def __init__(self, path):
        super().__init__()
        self.ids = set()
        self.links = []
        self.feed(path.read_text(encoding="utf-8"))

    def handle_starttag(self, tag, attrs):
        for name, value in attrs:
            if name == "id":
                self.ids.add(value)
            elif name in ("href", "src") and value and tag != "base":
                self.links.append(value)


root = Path("book").resolve()
pages = {path: Page(path) for path in root.rglob("*.html")}
errors = []
for source in Path("docs").rglob("*.md"):
    if source.name != "SUMMARY.md":
        page = root / source.relative_to("docs").with_suffix(".html")
        if page not in pages:
            errors.append(f"{source} missing from the book")
for path, page in pages.items():
    for link in page.links:
        url = urlsplit(link)
        if url.scheme or url.netloc:
            continue
        target = (path.parent / unquote(url.path)).resolve() if url.path else path
        if root not in target.parents or not target.is_file():
            errors.append(f"{path.name} links outside the book or to a missing file: {link}")
        elif url.fragment and target in pages and unquote(url.fragment) not in pages[target].ids:
            errors.append(f"{path.name} links to a missing heading: {link}")

if errors:
    raise SystemExit("\n".join(errors))
print(f"Checked {len(pages)} pages and their local links.")
