// .pragma library marks this as a shared singleton — all QML files share one instance.
.pragma library

// Self-update support for the Plasma widget. The release workflow appends an <item>
// to appcast-kde.xml for every release, with the .plasmoid's URL and SHA-256.

const FEED_URL = "https://raw.githubusercontent.com/SucculentGoose/dexbar/main/appcast-kde.xml"

// Only download from this repo's GitHub releases. Anything else in the feed is ignored,
// which also keeps feed values safe to put in a shell command (see installCommand).
const ASSET_URL_RE = /^https:\/\/github\.com\/SucculentGoose\/dexbar\/releases\/download\/v[0-9]+(\.[0-9]+){0,3}\/org\.kde\.plasma\.dexbar-v[0-9]+(\.[0-9]+){0,3}\.plasmoid$/
const VERSION_RE = /^[0-9]+(\.[0-9]+){0,3}$/
const SHA256_RE = /^[0-9a-f]{64}$/

// ─── Pure helpers ──────────────────────────────────────────────────────────

// True if `candidate` is a higher dotted version than `current` ("1.10.0" > "1.9.2").
function isNewer(candidate, current) {
    if (!VERSION_RE.test(candidate) || !VERSION_RE.test(current)) return false
    const a = candidate.split(".").map(Number)
    const b = current.split(".").map(Number)
    const n = Math.max(a.length, b.length)
    for (let i = 0; i < n; i++) {
        const x = a[i] || 0, y = b[i] || 0
        if (x !== y) return x > y
    }
    return false
}

// Returns the newest valid release in the feed as { version, url, sha256 }, or null.
// Items with a missing or malformed version, URL or checksum are skipped.
function parseAppcast(xml) {
    const items = String(xml).match(/<item>[\s\S]*?<\/item>/g) || []
    let best = null
    for (let i = 0; i < items.length; i++) {
        const item = items[i]
        const v = /<sparkle:version>\s*([^<\s]+)\s*<\/sparkle:version>/.exec(item)
        const u = /\burl="([^"]+)"/.exec(item)
        const h = /\bsha256="([^"]+)"/.exec(item)
        if (!v || !u || !h) continue
        const version = v[1], url = u[1], sha256 = h[1].toLowerCase()
        if (!VERSION_RE.test(version) || !ASSET_URL_RE.test(url) || !SHA256_RE.test(sha256)) continue
        // A re-run release appends a second item for the same version; the later one
        // has the checksum of the file that was uploaded last.
        if (best === null || !isNewer(best.version, version)) {
            best = { version: version, url: url, sha256: sha256 }
        }
    }
    return best
}

// Shell command that downloads the release, checks its SHA-256 and upgrades the
// installed widget with kpackagetool6. Returns null unless every value is valid,
// so nothing from the network reaches the shell unchecked.
function installCommand(release) {
    if (!release || !ASSET_URL_RE.test(release.url) || !SHA256_RE.test(release.sha256)) return null
    return "sh -c '"
        + "set -e; "
        + "command -v curl >/dev/null || { echo \"curl is not installed\" >&2; exit 1; }; "
        + "d=$(mktemp -d); trap \"rm -rf \\\"$d\\\"\" EXIT; "
        + "f=\"$d/org.kde.plasma.dexbar.plasmoid\"; "
        + "curl -fsSL --max-time 120 -o \"$f\" \"" + release.url + "\"; "
        + "echo \"" + release.sha256 + "  $f\" | sha256sum -c --status "
        + "|| { echo \"Checksum mismatch — download discarded\" >&2; exit 1; }; "
        + "kpackagetool6 -t Plasma/Applet -u \"$f\""
        + "'"
}

// Restarts plasmashell so the upgraded widget is loaded. systemd restarts it cleanly
// on Plasma 6; the fallback detaches so it survives plasmashell exiting.
const RESTART_COMMAND = "sh -c '"
    + "systemctl --user restart plasma-plasmashell.service 2>/dev/null "
    + "|| (setsid sh -c \"kquitapp6 plasmashell; sleep 1; kstart plasmashell\" >/dev/null 2>&1 &)"
    + "'"

// ─── Network ───────────────────────────────────────────────────────────────

// Calls onResult(release or null). Network and parse failures report null.
function fetchLatest(onResult) {
    const xhr = new XMLHttpRequest()
    xhr.onreadystatechange = function() {
        if (xhr.readyState !== XMLHttpRequest.DONE) return
        if (xhr.status < 200 || xhr.status >= 300) { onResult(null); return }
        onResult(parseAppcast(xhr.responseText))
    }
    xhr.open("GET", FEED_URL)
    xhr.send()
}
