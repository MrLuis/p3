# Publishing the VS Code extension

The extension (`editors/vscode`, id `MrLuis.p3-lang`) has its own version, the
`version` in its `package.json`, independent of the compiler's. It is
published to the Visual Studio Marketplace and to Open VSX (VSCodium, Cursor,
Windsurf and Eclipse Theia read that one) by the `VS Code extension` workflow
(`.github/workflows/vscode-publish.yml`).

## One-time setup

1. **Visual Studio Marketplace.** Create the publisher `MrLuis` at
   <https://marketplace.visualstudio.com/manage> (its ID must be the
   `publisher` of `package.json`, and cannot be changed later). In the
   publisher, open *Trusted Publishing* and create a policy: repository owner
   `MrLuis`, repository `p3`, workflow file `vscode-publish.yml`, no
   environment. No token or secret is needed.
2. **Open VSX.** Sign in at <https://open-vsx.org> with GitHub and link an
   Eclipse account, sign the publisher agreement, create an access token
   (Settings → Access Tokens) and store it as the repository secret
   `OVSX_PAT`. Create the namespace once: `npx ovsx create-namespace MrLuis -p
   <token>` (and ask for it to be verified, so the listing shows as the
   owner's).

Open VSX is skipped with a warning while `OVSX_PAT` is not set. The Marketplace
step fails until its policy exists; run the workflow's failed job again then.

## A release

1. Set `version` in `editors/vscode/package.json` (plain `major.minor.patch`:
   the registries do not take a suffix) and add a `## <version>` section to
   `editors/vscode/CHANGELOG.md`.
2. Merge it to `main`.
3. Tag the commit and push the tag:

   ```
   git tag p3-lang-v0.1.0
   git push origin p3-lang-v0.1.0
   ```

   `p3-lang-v<version>-pre` publishes it as a pre-release (the registries'
   pre-release channel), with the same `version`.

The workflow checks that the tag, `package.json` and `CHANGELOG.md` agree,
runs the extension's tests, packages `p3-vscode-<version>.vsix`, publishes it
to both registries and attaches it to a GitHub release of the tag. Run by hand
from the Actions tab, it only tests and packages (a rehearsal), and uploads the
`.vsix` as an artifact.

The compiler's release (`v<version>` tags) still attaches the current `.vsix`
to the compiler's archives; that is the file `code --install-extension` takes
if the registries are not used.

## Not done

- The icon (`editors/vscode/icon.png`, 256×256) is a placeholder, a "P3" tile
  drawn by a script; replace the file with a real logo whenever there is one.
- Open VSX shows the `MrLuis` namespace as unverified until the ownership
  claim, [EclipseFdn/open-vsx.org#16904](https://github.com/EclipseFdn/open-vsx.org/issues/16904),
  is granted.
- Open VSX still publishes with `OVSX_PAT`. Once the namespace is owned,
  register a trusted publisher there for `p3-lang` (the same repository and
  workflow file), change the workflow's step to
  `ovsx publish --trusted-publishing`, and after a release has gone out that
  way delete the secret and revoke the token.
