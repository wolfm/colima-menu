# Colima Menu

## Releases

Users install with Homebrew from this repo, so every change they should get needs a release. Use semver tags (`v1.2.3`).

1. Set the same version in `Info.plist` (`CFBundleShortVersionString`) and the `tag:` in `Formula/colima-menu.rb`.
2. Commit, tag that commit, and push both: `git push origin main vX.Y.Z`.
3. Check it with `brew upgrade colima-menu`.
