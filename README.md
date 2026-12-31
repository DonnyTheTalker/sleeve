# sleeve

A personal music library and album rating app for macOS.

An album can be an **S** even when half its songs are **B**. In sleeve, you give the record its own grade and arrange the tracks beside its cover. The app never calculates one rating from the others.

Browse black-and-white artist portraits, flip through a grid of covers, or revisit an album to see how your taste has changed. Ratings, notes, playlists and artwork stay on your Mac. A single archive carries the library to another computer.

## Development preview

This preview opens an empty **Artists** window. Type a name in **Filter artists** to see the no-match state, then clear the field to return to the empty view. Library storage, catalog search and ratings are not available yet.

On an Apple silicon Mac running macOS 15 or later, open `sleeve.xcodeproj` in Xcode 16 or later. Select the shared `sleeve` scheme and **My Mac**, then use **Product > Run**. The app does not require a developer team, an account or a network connection.

For the same checks as CI, select the full Xcode installation under **Xcode > Settings > Locations > Command Line Tools**. Run the following from the repository root in a logged-in macOS session so the UI tests can launch the app:

```sh
brew install swiftformat swiftlint
swiftformat sleeve sleeveTests sleeveUITests --lint --cache ignore
swiftlint lint --strict --no-cache sleeve sleeveTests sleeveUITests
xcodebuild test -project sleeve.xcodeproj -scheme sleeve -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO
```
