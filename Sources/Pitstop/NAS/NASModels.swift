import Foundation

struct NASInfo {
    let hostname: String
    let user: String
    /// Versione di DSM; nil se non è un Synology.
    let dsmVersion: String?
}

/// Un volume (/volume1…) come lo vede `df`.
struct NASVolume: Identifiable {
    let path: String
    let totalKB: Int64
    let usedKB: Int64
    let freeKB: Int64

    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
    var usedFraction: Double { totalKB > 0 ? Double(usedKB) / Double(totalKB) : 0 }
}

/// Una cartella condivisa, cioè una cartella in cima a un volume.
struct NASShare: Identifiable {
    let volume: String
    let name: String
    var hasRecycle: Bool
    /// Snapshot visibili in #snapshot; nil se la cartella #snapshot non si vede (nascosta o snapshot non attivi).
    let snapshots: Int?
    /// false se l'utente non può leggerla: niente misure né ricerche.
    let accessible: Bool
    var sizeKB: Int64?
    var recycleKB: Int64?

    var path: String { "\(volume)/\(name)" }
    var id: String { path }
}

struct NASFile: Identifiable, Hashable {
    let path: String
    let bytes: Int64
    let modified: Date

    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
    var folder: String { (path as NSString).deletingLastPathComponent }
}

/// File con lo stesso contenuto (stessa dimensione e stesso MD5). Il primo, il più vecchio, si tiene.
struct NASDuplicateGroup: Identifiable {
    let key: String
    var files: [NASFile]

    var id: String { key }
    var wastedBytes: Int64 { files.dropFirst().reduce(0) { $0 + $1.bytes } }
}

/// Percorsi sul NAS: /volumeN/cartella/… Tutto quello che si sposta resta dentro la sua cartella condivisa.
enum NASPath {
    /// Cartella condivisa e percorso relativo; nil se il percorso non è un file dentro una cartella condivisa
    /// o passa da cestino, snapshot, cartelle di sistema o componenti strani.
    static func split(_ path: String) -> (share: String, relative: String)? {
        guard path.hasPrefix("/"), !path.contains("\n"), !path.contains("\t") else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        guard parts.count >= 3,
              isVolumeName(parts[0]),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              !parts[1].hasPrefix("@"), !parts[1].hasPrefix("#"),
              !parts.dropFirst(2).contains(where: { $0 == "#recycle" || $0 == "#snapshot" || $0 == "@eaDir" })
        else { return nil }
        // In «homes» ogni utente ha il suo cestino: /volumeN/homes/<utente>/#recycle.
        if parts[1] == "homes", parts.count >= 4 {
            return ("/\(parts[0])/homes/\(parts[2])", parts.dropFirst(3).joined(separator: "/"))
        }
        return ("/\(parts[0])/\(parts[1])", parts.dropFirst(2).joined(separator: "/"))
    }

    /// Dove finisce il file nel cestino della sua cartella condivisa, con lo stesso percorso (come fa DSM).
    static func recycleDestination(for path: String) -> String? {
        guard let (share, relative) = split(path) else { return nil }
        return "\(share)/#recycle/\(relative)"
    }

    /// Una cartella condivisa valida: esattamente /volumeN/nome.
    static func isShare(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        guard path.hasPrefix("/"), parts.count == 2, isVolumeName(parts[0]) else { return false }
        let name = parts[1]
        return !name.isEmpty && name != "." && name != ".." && !name.hasPrefix("@") && !name.hasPrefix("#")
            && !name.contains("\n") && !name.contains("\t")
    }

    private static func isVolumeName(_ s: String) -> Bool {
        guard s.hasPrefix("volume") else { return false }
        let digits = s.dropFirst("volume".count)
        return !digits.isEmpty && digits.allSatisfy(\.isASCII) && digits.allSatisfy(\.isNumber)
    }
}

/// Script che girano sul NAS con `sh -c`: solo comandi presenti su DSM (BusyBox o GNU).
/// Ogni riga di output comincia con un'etichetta e i campi sono separati da tab.
enum NASScripts {
    /// Nome, utente, versione di DSM, volumi e cartelle condivise. Veloce: niente misure.
    static let info = #"""
    export LC_ALL=C
    printf 'HOST\t%s\n' "$(hostname 2>/dev/null)"
    printf 'WHOAMI\t%s\n' "$(id -un 2>/dev/null)"
    if [ -r /etc.defaults/VERSION ]; then
      v=$(sed -n 's/^productversion="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' /etc.defaults/VERSION | head -n 1)
      printf 'DSM\t%s\n' "$v"
    fi
    df -kP 2>/dev/null | awk 'NR > 1 && $6 ~ /^\/volume[0-9]+$/ { printf "VOL\t%s\t%s\t%s\t%s\n", $6, $2, $3, $4 }'
    for vol in /volume[0-9]*; do
      [ -d "$vol" ] || continue
      for share in "$vol"/*; do
        [ -d "$share" ] || continue
        [ -L "$share" ] && continue
        name=${share##*/}
        case "$name" in @*|'#'*|lost+found) continue ;; esac
        rec=0; [ -d "$share/#recycle" ] && rec=1
        snaps=-1
        [ -d "$share/#snapshot" ] && snaps=$(ls -1 "$share/#snapshot" 2>/dev/null | wc -l | tr -d ' ')
        acc=0; [ -r "$share" ] && [ -x "$share" ] && acc=1
        printf 'SHARE\t%s\t%s\t%s\t%s\t%s\n' "$vol" "$name" "$rec" "${snaps:--1}" "$acc"
      done
    done
    exit 0
    """#

    /// Spazio di ogni cartella condivisa ($@) e del suo cestino. `-x` resta sul sottovolume della cartella,
    /// così gli snapshot in #snapshot (sottovolumi Btrfs a parte) non vengono contati.
    static let sizes = #"""
    export LC_ALL=C
    for share in "$@"; do
      printf 'PROGRESS\t%s\n' "$share"
      kb=$(du -skx "$share" 2>/dev/null | tail -n 1 | cut -f1)
      rkb=0
      [ -d "$share/#recycle" ] && rkb=$(du -skx "$share/#recycle" 2>/dev/null | tail -n 1 | cut -f1)
      printf 'SIZE\t%s\t%s\t%s\n' "$share" "${kb:-0}" "${rkb:-0}"
    done
    exit 0
    """#

    /// File oltre $1 KB nelle cartelle $2…, i 1000 più grandi per cartella. Salta cestino, snapshot, cartelle
    /// di sistema (@…), pacchetti che vanno tenuti interi (librerie Foto, backup, repository) e nomi con a capo.
    static let largeFiles = #"""
    export LC_ALL=C
    T=$(printf '\t')
    NL='
    '
    min=$1; shift
    for root in "$@"; do
      printf 'PROGRESS\t%s\n' "${root##*/}"
      find "$root" -xdev \( -name '#snapshot' -o -name '#recycle' -o \( -type d -name '@*' \) -o -name '.git' -o -name '*.photoslibrary' -o -name '*.aplibrary' -o -name '*.lrlibrary' -o -name '*.fcpbundle' -o -name '*.imovielibrary' -o -name '*.tvlibrary' -o -name '*.musiclibrary' -o -name '*.sparsebundle' -o -name '*.sparseimage' -o -name '*.hbk' -o -name '*.app' \) -prune -o -type f ! -name "*$NL*" -size +"$min"k -exec stat -c "%s$T%Y$T%n" {} + 2>/dev/null \
        | sort -t "$T" -k1,1nr | head -n 1000 | awk '{ print "FILE\t" $0 }'
    done
    exit 0
    """#

    /// Duplicati oltre $1 KB nelle cartelle $2…: prima per dimensione, poi MD5 solo dei file con la stessa dimensione.
    /// Stesse esclusioni di largeFiles. Dà anche device:inode, per non contare gli hard link come copie.
    static let duplicates = #"""
    export LC_ALL=C
    T=$(printf '\t')
    NL='
    '
    min=$1; shift
    tmp=$(mktemp -d 2>/dev/null) || tmp="${TMPDIR:-/tmp}/pitstop-$$"
    mkdir -p "$tmp" || exit 5
    trap 'rm -rf "$tmp"' EXIT
    trap 'exit 1' HUP INT TERM PIPE
    exec 3>&1
    for root in "$@"; do
      printf 'PROGRESS\tElenco i file in %s\n' "${root##*/}" >&3
      find "$root" -xdev \( -name '#snapshot' -o -name '#recycle' -o \( -type d -name '@*' \) -o -name '.git' -o -name '*.photoslibrary' -o -name '*.aplibrary' -o -name '*.lrlibrary' -o -name '*.fcpbundle' -o -name '*.imovielibrary' -o -name '*.tvlibrary' -o -name '*.musiclibrary' -o -name '*.sparsebundle' -o -name '*.sparseimage' -o -name '*.hbk' -o -name '*.app' \) -prune -o -type f ! -name "*$NL*" -size +"$min"k -exec stat -c "%s$T%Y$T%d:%i$T%n" {} + 2>/dev/null
    done > "$tmp/list"
    if ! sort -t "$T" -k1,1n -T "$tmp" "$tmp/list" > "$tmp/sorted"; then
      echo "Ordinamento non riuscito sul NAS: spazio temporaneo esaurito?" >&2
      exit 6
    fi
    awk -F "$T" '$1 == prev { if (!shown) print last; print; shown = 1; next } { prev = $1; last = $0; shown = 0 }' "$tmp/sorted" > "$tmp/cand"
    rm -f "$tmp/list" "$tmp/sorted"
    total=$(wc -l < "$tmp/cand" | tr -d ' ')
    printf 'TOTAL\t%s\n' "$total"
    i=0
    while IFS="$T" read -r size mtime inode path; do
      i=$((i + 1))
      printf 'STEP\t%s\n' "$i"
      h=$(md5sum < "$path" 2>/dev/null | cut -c1-32)
      [ -n "$h" ] && printf 'DUP\t%s\t%s\t%s\t%s\t%s\n' "$size" "$h" "$mtime" "$inode" "$path"
    done < "$tmp/cand"
    exit 0
    """#

    /// Sposta nel cestino della cartella condivisa: dallo standard input righe "origine<TAB>destinazione".
    /// Ricontrolla qui che la destinazione sia nel #recycle della stessa cartella condivisa dell'origine.
    static let moveToRecycle = #"""
    export LC_ALL=C
    T=$(printf '\t')
    while IFS="$T" read -r src dest; do
      [ -n "$src" ] || continue
      bad=0
      for p in "$src" "$dest"; do case "$p/" in *'/../'*|*'/./'*|*'//'*) bad=1 ;; esac; done
      if [ "$bad" = 1 ]; then printf 'FAIL\t%s\tpercorso non valido\n' "$src"; continue; fi
      rest=${src#/}
      vol=${rest%%/*}
      rest=${rest#*/}
      share=${rest%%/*}
      case "$vol" in volume[0-9]|volume[0-9][0-9]) ;; *) printf 'FAIL\t%s\tpercorso non valido\n' "$src"; continue ;; esac
      case "$share" in ''|@*|'#'*) printf 'FAIL\t%s\tpercorso non valido\n' "$src"; continue ;; esac
      root="/$vol/$share"
      # In homes il cestino è per utente: /volumeN/homes/<utente>/#recycle.
      if [ "$share" = homes ]; then
        rest=${rest#*/}
        case "$rest" in */*) root="$root/${rest%%/*}" ;; esac
      fi
      case "$dest" in "$root/#recycle/"?*) ;; *) printf 'FAIL\t%s\tdestinazione non valida\n' "$src"; continue ;; esac
      if [ -L "$src" ] || [ ! -f "$src" ]; then printf 'FAIL\t%s\tnon trovato\n' "$src"; continue; fi
      dir=${dest%/*}
      if ! err=$(mkdir -p -- "$dir" 2>&1); then printf 'FAIL\t%s\t%s\n' "$src" "$err"; continue; fi
      if [ -e "$dest" ] || [ -L "$dest" ]; then
        n=1
        while [ -e "$dest.$n" ] || [ -L "$dest.$n" ]; do n=$((n + 1)); done
        dest="$dest.$n"
      fi
      if err=$(mv -- "$src" "$dest" 2>&1); then printf 'OK\t%s\n' "$src"; else printf 'FAIL\t%s\t%s\n' "$src" "$err"; fi
    done
    exit 0
    """#

    /// Svuota il cestino della cartella condivisa $1 e dice quanto è rimasto (file di altri utenti, permessi).
    static let emptyRecycle = #"""
    export LC_ALL=C
    share=$1
    case "$share" in /volume[0-9]*/*/*|*/.|*/..) echo "percorso non valido" >&2; exit 3 ;; /volume[0-9]*/?*) ;; *) echo "percorso non valido" >&2; exit 3 ;; esac
    r="$share/#recycle"
    if [ ! -d "$r" ] || [ -L "$r" ]; then printf 'LEFT\t0\t0\n'; exit 0; fi
    cd "$r" || exit 4
    fail=0
    for f in * .[!.]* ..?*; do
      [ -e "$f" ] || [ -L "$f" ] || continue
      rm -rf -- "$f" 2>/dev/null || fail=$((fail + 1))
    done
    kb=$(du -skx . 2>/dev/null | cut -f1)
    printf 'LEFT\t%s\t%s\n' "${kb:-0}" "$fail"
    exit 0
    """#
}
