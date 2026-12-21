# Releasing Kosmo binaries

The `release-kosmo` GitHub Actions workflow builds these artifacts:

- `kosmo-linux-amd64.tar.gz`
- `kosmo-linux-arm64.tar.gz`
- `kosmo-freebsd-amd64.tar.gz`
- `kosmo-macos-amd64.zip` and `kosmo-macos-arm64.zip`
- `kosmo-windows-amd64.zip`
- Matching `-symbols` archives for each Linux, macOS and Windows build
- `SHA256SUMS.txt`

Each app archive contains Kosmo, Fixpoint, Yoggy and their matching NimKit shared
library. Keep `libmerenda_nimkit.so` beside all three executables on Linux and
FreeBSD, or `libmerenda_nimkit.dll` beside them on Windows. The installer copies
Kosmo and its library. Extract the archive to use Fixpoint and Yoggy.
The macOS, Linux and FreeBSD archives also include the standalone
[`kosmo-remote`](agent-sessions.md#chats-over-ssh) for SSH hosts.
It runs without NimKit or a display.

On macOS, `Kosmo.app`, `Fixpoint.app` and `Yoggy.app` each embed a signed
copy of `libmerenda_nimkit.dylib` in `Contents/Frameworks`. You can move each
app independently. The ZIP also contains a standalone copy of the library.

Each executable archive includes the notices for HarfNim and Kosmo's bundled
IBM Plex Sans and JetBrains Mono Nerd Font Mono fonts. On macOS the notices
live in the app's `Contents/Resources` directory.

HarfNim is the default for shaping, bidirectional text, and automatic font
fallback in Kosmo. It is compiled into every release. Source builds can
select another backend with a Nim compiler flag.

- `-d:figdrawTextBackend=runtime` uses HarfBuzz 7 or newer and FriBidi when
  available, with Pixie as a fallback.
- `-d:figdrawTextBackend=harfbuzzy` selects HarfBuzz and FriBidi at build time.
- `-d:harfbuzzyStatic` builds and links HarfBuzz and FriBidi into a source build.
- `-d:figdrawTextBackend=pixie` selects Pixie at build time.

For Linux builds using the runtime backend, install the libraries with
`sudo apt install libharfbuzz0b libfribidi0` on Debian/Ubuntu,
`sudo pacman -S harfbuzz fribidi` on Arch, or
`sudo dnf install harfbuzz fribidi` on Fedora.

Use `-d:harfbuzzDynlib` and `-d:harfbuzzyFribidiDynlib` in a source build to
set the library paths for the runtime backend.

The five bundled Moe themes are embedded in the executable and installed into
Kosmo's platform asset cache for Moe's file-based theme loader. Release archives
do not need a separate `data/contentthemes` directory, and theme discovery does not
depend on the working directory used to launch Kosmo.

Kosmo release executables link the `libbacktrace` stack-trace override.
All release jobs use Nim 2.4.4. Each job builds NimKit
first, then compiles Kosmo, Fixpoint and Yoggy in separate steps using the
bindings generated from that library.

The Windows build runs Windows Nim and [WinLibs MinGW-w64 GCC](https://github.com/brechtsanders/winlibs_mingw/releases/tag/15.2.0posix-14.0.0-ucrt-r7)
under Wine on Ubuntu. Binny loads the resulting DLL to read the Windows type
layouts. CI verifies the executable's DWARF data and `libbacktrace` symbols
and checks all four binaries for static MinGW runtime linkage. A Windows
runner tests HarfNim shaping, stack traces and worker shutdown, then starts
Kosmo and Yoggy from the extracted ZIP with only system directories on `PATH`.

Nim's instrumented stack tracing remains disabled for these builds because
`libbacktrace` uses the compiler's native debug information without its runtime
overhead. `libbacktrace` is an unconditional package dependency. The project
configuration imports it except for manually selected Windows/MSVC builds.

One `build-macos` job creates both archives on the same runner. It uses
`macos-15` (Apple silicon) on the first attempt and `macos-15-intel` on
reruns. Manual runs follow the same policy unless you select a specific
runner in `macos_runner`. The job builds the native archive first, then
cross-compiles the other architecture. Both builds check the executable
architecture, debug symbols and signature. The native build also runs startup
checks after signing. When cross-compiling, Binny reads layout
information from a native build of NimKit and generates the bindings from
the target build's compiler metadata.

For release builds, use **Re-run failed jobs** after a failure to retry on
Intel. A queued job does not switch runners automatically.

The regular and Kosmo test suites are temporarily disabled on macOS.
Both still run on Linux in a shared matrix. If one fails, GitHub cancels
the other if it is still queued or running. The Linux and Windows examples
use a separate fail-fast matrix.

## Debug symbols

Download the `-symbols` archive for the same release, platform and architecture
as the app archive. It contains the debug information for Kosmo,
Fixpoint and Yoggy. Both downloads are listed in `SHA256SUMS.txt`.

- On macOS, use `target symbols add /path/to/kosmo.dSYM` in LLDB after loading
  the app or attaching to it. Each dSYM matches its binary by UUID.
- On Linux and Windows, extract the `.debug` files next to their executables.
  GDB finds them via the executable's GNU debug link. The Windows builds use
  MinGW DWARF symbols.

Release stack traces may omit file and line information when the debug
symbols are separate. FreeBSD keeps its existing embedded Kosmo debug
information.

## Installing and updating

For an SSH host, run `sh install_remote.sh` to install just the helper in
`~/.local/bin`. The script accepts `KOSMO_VERSION` and `KOSMO_INSTALL_DIR`.
Run it again to upgrade the helper. See [SSH setup](agent-sessions.md#prepare-the-host).

Kosmo checks GitHub for newer stable releases in the background when started
from an installer-managed release. When an update is available, it asks whether
to install it after Kosmo exits. The update uses the installer embedded in the
running release, downloads the chosen release archive and checksums, and verifies
the SHA-256 checksum before installation. It preserves the installer-selected
location. Source builds are not updated.
The installer records ownership in a `.kosmo-update` marker beside the installed
binary (or beside `Kosmo.app` on macOS); older installations acquire the marker
when installed with the current installer. Bash and curl must be available.

The root `install.sh` downloads the archive for the current operating system and
architecture, verifies it against `SHA256SUMS.txt`, and installs it without root
access. Its defaults are `~/.local/bin` on Linux, FreeBSD and Windows, and
`~/Applications/Kosmo.app` plus a `~/.local/bin/kosmo` command link on macOS.
`KOSMO_INSTALL_DIR`, `KOSMO_BIN_DIR` (macOS), and `KOSMO_DOC_DIR` (Linux, FreeBSD,
and Windows) override those destinations. `KOSMO_VERSION` selects a release tag;
when unset, the installer downloads the latest release.
When upgrading an older standalone Linux or FreeBSD release, run the current
installer once to install the matching shared library. Older releases embed
an installer that copies only the executable.

Run `nim install_apps kosmo` from a checkout. See the [source
install guide](install-apps.md) for supported desktops and toolchains.

## Publishing

Publishing a GitHub release runs all platform builds and uploads the resulting archives
to that release. Linux, FreeBSD, and macOS publish as soon as those builds finish,
without waiting for Windows. A separate job adds the Windows apps and symbols after
the native checks pass and updates `SHA256SUMS.txt` while preserving the other
checksums. Use a `vX.Y.Z` release tag. The executable and macOS bundle embed
the version without the `v` prefix.

The workflow can also be run manually. Manual runs upload Actions artifacts without
modifying a GitHub release. As a temporary release-repair exception, every push to
`ci/update-release-binaries` embeds version `0.17.0` and replaces the assets on the
existing `v0.17.0` release. Remove that branch/tag exception after release testing.
Published and ordinary manual macOS builds are currently ad-hoc signed for CI
validation only. They include the `com.apple.security.get-task-allow` entitlement so
LLDB can attach after Developer Tools access is enabled on the Mac. Select
`notarize_macos` on a manual run to test the disabled Developer ID signing and
notarization path while it is being repaired. The notarized artifact omits
`get-task-allow` because Apple's notary service rejects that entitlement.
Because an ad-hoc-signed app can be rejected when a browser marks it as
quarantined, direct browser downloads are not a substitute for notarized
distribution. Use the checksum-verifying `install.sh` path for these temporary
releases.

## macOS signing requirements

Gatekeeper-compatible distribution outside the Mac App Store requires a Developer ID
Application signature and Apple notarization. Apple issues Developer ID certificates
only to members of the Apple Developer Program or Apple Developer Enterprise Program.
The standard program currently costs 99 USD per membership year. Open-source projects
do not receive an automatic waiver; Apple limits fee waivers to qualifying nonprofit
organizations, accredited educational institutions, and government entities.

Kosmo does not need an App Store listing, installer certificate, provisioning profile,
or paid-app agreement. The workflow has an opt-in path that signs with the hardened
runtime and a secure timestamp, submits the app with `notarytool`, and staples it before
creating the final ZIP. Published releases temporarily skip that path and use an ad-hoc
signature with `get-task-allow` instead.

Apple references:

- [Developer ID certificates](https://developer.apple.com/help/account/certificates/create-developer-id-certificates)
- [Notarizing macOS software before distribution](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
- [Customizing the notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)
- [Apple Developer Program membership](https://developer.apple.com/programs/whats-included/)
- [Membership fee waivers](https://developer.apple.com/help/account/membership/fee-waivers)

## Repository secrets

Create a **Developer ID Application** certificate in Certificates, Identifiers &
Profiles. Install the certificate locally together with its private key, export both as
a password-protected PKCS#12 (`.p12`) file, and base64-encode that file as one line.

Configure these GitHub Actions repository secrets:

- `APPLE_DEVELOPER_ID_P12_BASE64`: base64-encoded `.p12` contents
- `APPLE_DEVELOPER_ID_P12_PASSWORD`: password used when exporting the `.p12`
- `APPLE_ID`: Apple Account email used for notarization
- `APPLE_TEAM_ID`: ten-character Developer Program team ID
- `APPLE_APP_SPECIFIC_PASSWORD`: app-specific password for `notarytool`

When `notarize_macos` is selected on a manual run, the workflow imports the certificate
into an ephemeral keychain, derives the signing identity from the imported Developer ID
certificate, and deletes the keychain at the end of the job. That opt-in run fails before
building the app if any required credential is absent. Normal published releases do not
read these secrets while Developer ID signing is disabled.
