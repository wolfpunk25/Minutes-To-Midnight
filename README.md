# Minutes to Midnight

A timed castle escape for Playdate. `main.lua`, `pdxinfo`, `card.png`, and `assets/` are the Playdate source. The GitHub Pages playtest uses the same Lua game with a browser compatibility layer under `web/`.

## Browser playtest

Open the GitHub Pages project site. Use the touch direction pad, A and B, and hold the crank buttons for continuous movement. Desktop players can also use arrow keys, A/B, and the bracket keys. Saves are local to the browser. Catalog scoreboards are available on Playdate builds; the browser does not submit scores.

The Feedback tab shows public GitHub playtest issues. Testers may enter a nickname and feedback and then review and post the issue on GitHub. Posting requires a GitHub account.

## Sync from the Mac

Work in the local checkout and use Git to commit and push changes to `main`. Pull before starting work on another computer. Before committing changes to the asset filenames, run `node web/update-assets.cjs` and include the updated manifest in the commit. GitHub Pages publishes from `main` at the repository root.

Build the Playdate version with the SDK from the source project. Use the compiler's `-k` flag to skip unrecognized files when building from a checkout that includes the browser files.
