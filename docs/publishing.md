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

## Refresh the screenshots

The README and handbook share the inventory image. The [Flutter tests](testing.md#review-screenshots-and-coverage) for the console use a separate set of reference images.

Use the [pinned Flutter SDK](build.md). From the repository root, run the following commands to generate all seven images from the offline demo.

```sh
flutter pub get --enforce-lockfile
flutter test --no-pub --update-goldens tool/visual/handbook_test.dart
git status --short docs/images
```

The generator opens sample devices, creates two saved views and runs a simulated group check. It writes the PNGs directly to `docs/images/`. It uses the SDK fonts and fixed screen sizes. It does not need a simulator, a relay or credentials.

Review the desktop and phone images at full size. Make sure each action and label matches the instructions. To compare a new render with the files on disk, run the test again without the update flag on the same host.

```sh
flutter test --no-pub tool/visual/handbook_test.dart
```

If an intentional change affects a screenshot, commit the PNG with the corresponding instructions. Fonts and rendering can differ across platforms.

## Enable GitHub Pages

1. In the upstream repository, open **Settings → Pages → Build and deployment**. Choose **GitHub Actions** as the source.
2. Once the workflow is on `main`, open **Actions → Handbook → Run workflow**. Choose `main` and run it. Approve the `github-pages` environment if required.
3. Open the deployment URL from the run. Verify the landing page, images, search and a nested chapter link. The expected upstream address is `https://nlistgarten.github.io/amt_manager/`.

Pull requests build and check the book without publishing. Changes to the handbook on `main` publish automatically. A failed build leaves the last deployment intact. To roll back, revert the source change on `main` and let the workflow rebuild.
