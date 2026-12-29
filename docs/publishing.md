# Publish the handbook

The Markdown under `docs/` works in GitHub and builds into a static mdBook site. Edit the relevant chapter and add new chapters to `docs/SUMMARY.md`. Use relative `.md` links and keep screenshots under `docs/images/`. Use fictional devices.

## Preview and check

From the repository root, with Rust and Python 3 installed, run

```sh
cargo install mdbook --version 0.5.4 --locked
mdbook build
python3 scripts/check-handbook.py
mdbook serve --hostname 127.0.0.1 --open
```

Check navigation and search at phone and desktop widths. Do not commit the generated `book/` directory.

## Enable GitHub Pages

1. In the upstream repository, open **Settings → Pages → Build and deployment**. Choose **GitHub Actions** as the source.
2. Once the workflow is on `main`, open **Actions → Handbook → Run workflow**. Choose `main` and run it. Approve the `github-pages` environment if required.
3. Open the deployment URL from the run. Verify the landing page, images, search and a nested chapter link. The expected upstream address is `https://nlistgarten.github.io/amt_manager/`.

Pull requests build and check the book without publishing. Changes to the handbook on `main` publish automatically. A failed build leaves the last deployment intact. To roll back, revert the source change on `main` and let the workflow rebuild.
