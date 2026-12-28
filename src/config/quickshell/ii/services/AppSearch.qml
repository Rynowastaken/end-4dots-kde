pragma Singleton

import qs.modules.common
import qs.modules.common.functions
import Quickshell

/**
 * - Eases fuzzy searching for applications by name
 * - Resolves canonical DesktopEntry / appId across KDE/Wayland/Flatpak/Electron variants
 * - Guesses icon name for window class name
 */
Singleton {
    id: root
    property bool sloppySearch: Config.options?.search.sloppy ?? false
    property real scoreThreshold: 0.2

    // Icon name substitutions
    property var substitutions: ({
        "code-url-handler": "visual-studio-code",
        "Code": "visual-studio-code",
        "code-oss": "visual-studio-code",
        "gnome-tweaks": "org.gnome.tweaks",
        "org.kde.dolphin": "system-file-manager",
        "dolphin": "system-file-manager",
        "pavucontrol-qt": "pavucontrol",
        "wps": "wps-office2019-kprometheus",
        "wpsoffice": "wps-office2019-kprometheus",
        "footclient": "foot",
    })

    // Lowercase canonical app-id aliases for KWin/Wayland/Electron/Chromium quirks
    property var appIdAliases: ({
        "code-url-handler": "code",
        "google-chrome-stable": "google-chrome",
        "chromium-browser": "chromium",
        "firefox-esr": "firefox",
        "firefoxdeveloperedition": "firefox-developer-edition",
        "steamwebhelper": "steam",
        "pavucontrol-qt": "pavucontrol",
        "wps": "wps-office2019-kprometheus",
        "wpsoffice": "wps-office2019-kprometheus",
        "footclient": "foot",
    })

    property var regexSubstitutions: [
        {
            "regex": /^steam_app_(\d+)$/,
            "replace": "steam_icon_$1"
        },
        {
            "regex": /Minecraft.*/,
            "replace": "minecraft"
        },
        {
            "regex": /.*polkit.*/,
            "replace": "system-lock-screen"
        },
        {
            "regex": /gcr.prompter/,
            "replace": "system-lock-screen"
        }
    ]

    // Deduped list to fix double icons
    readonly property list<DesktopEntry> list: Array.from(DesktopEntries.applications.values)
        .filter((app, index, self) =>
            index === self.findIndex((t) => (
                t.id === app.id
            ))
        )

    readonly property var preppedNames: list.map(a => ({
        name: Fuzzy.prepare(`${a.name} `),
        entry: a
    }))

    readonly property var preppedIcons: list.map(a => ({
        name: Fuzzy.prepare(`${a.icon} `),
        entry: a
    }))

    // Indexed lookup tables over installed DesktopEntries for O(1) matching
    readonly property var desktopIndex: {
        const byExactId = {};
        const byStartupClass = {};
        const byReverseDnsTail = {};
        const byExecBasename = {};
        const genericWrappers = {
            "env": true, "flatpak": true, "sh": true, "bash": true, "zsh": true,
            "python": true, "python3": true, "node": true, "electron": true, "java": true
        };

        const isSecondaryHandler = (idLower) =>
            idLower.endsWith("-url-handler") || idLower.endsWith("-handler");

        for (const entry of root.list) {
            if (!entry || !entry.id) continue;
            const normId = root.normalizeAppId(entry.id);
            const idLower = normId.toLowerCase();
            if (!idLower) continue;

            byExactId[idLower] = entry;

            // StartupWMClass (if exposed by Quickshell DesktopEntry)
            const wmClass = entry.startupClass ? root.normalizeAppId(entry.startupClass).toLowerCase() : "";
            if (wmClass) {
                const existing = byStartupClass[wmClass];
                if (!existing || (isSecondaryHandler(root.normalizeAppId(existing.id).toLowerCase()) && !isSecondaryHandler(idLower))) {
                    byStartupClass[wmClass] = entry;
                }
            }

            // Reverse-DNS tail (e.g. org.kde.dolphin -> dolphin, com.mitchellh.ghostty -> ghostty)
            if (idLower.includes(".")) {
                const tail = root.getReverseDomainNameAppName(idLower);
                if (tail && tail !== "desktop" && tail !== "client" && tail !== "app") {
                    const existing = byReverseDnsTail[tail];
                    if (!existing || (isSecondaryHandler(root.normalizeAppId(existing.id).toLowerCase()) && !isSecondaryHandler(idLower))) {
                        byReverseDnsTail[tail] = entry;
                    }
                }
            }

            // Executable basename fallback
            let execBin = "";
            if (entry.command && entry.command.length > 0) {
                execBin = String(entry.command[0] ?? "");
            } else if (entry.execString) {
                const match = String(entry.execString).trim().match(/^"([^"]+)"|^(\S+)/);
                execBin = match ? (match[1] || match[2] || "") : "";
            }
            if (execBin) {
                const base = execBin.split("/").slice(-1)[0].toLowerCase();
                if (base && !genericWrappers[base]) {
                    const existing = byExecBasename[base];
                    if (!existing || (isSecondaryHandler(root.normalizeAppId(existing.id).toLowerCase()) && !isSecondaryHandler(idLower))) {
                        byExecBasename[base] = entry;
                    }
                }
            }
        }

        return {
            byExactId: byExactId,
            byStartupClass: byStartupClass,
            byReverseDnsTail: byReverseDnsTail,
            byExecBasename: byExecBasename
        };
    }

    function normalizeAppId(str) {
        if (str === undefined || str === null) return "";
        return String(str).trim().replace(/\.desktop$/i, "");
    }

    function resolveDesktopEntry(candidates) {
        const rawList = Array.isArray(candidates) ? candidates : [candidates];
        const cleaned = [];
        const seen = {};
        for (const c of rawList) {
            const norm = root.normalizeAppId(c);
            if (!norm) continue;
            const key = norm.toLowerCase();
            if (!seen[key]) {
                seen[key] = true;
                cleaned.push(norm);
            }
        }
        if (cleaned.length === 0) return null;

        const idx = root.desktopIndex;

        // Pass 1: exact desktop entry ID (preserving case, then case-insensitive)
        for (const norm of cleaned) {
            const direct = DesktopEntries.byId(norm);
            if (direct) return direct;
            const lower = norm.toLowerCase();
            if (idx.byExactId[lower]) return idx.byExactId[lower];
        }

        // Pass 2: explicit alias table -> installed desktop entry
        for (const norm of cleaned) {
            const lower = norm.toLowerCase();
            const aliased = root.appIdAliases[lower];
            if (aliased) {
                const direct = DesktopEntries.byId(aliased);
                if (direct) return direct;
                if (idx.byExactId[aliased]) return idx.byExactId[aliased];
                if (idx.byStartupClass[aliased]) return idx.byStartupClass[aliased];
            }
        }

        // Pass 3: StartupWMClass match (handles Code, Spotify, Google-chrome, TelegramDesktop, etc.)
        for (const norm of cleaned) {
            const lower = norm.toLowerCase();
            if (idx.byStartupClass[lower]) return idx.byStartupClass[lower];
        }

        // Pass 4: reverse-DNS tail <-> bare name match
        for (const norm of cleaned) {
            const lower = norm.toLowerCase();
            if (idx.byReverseDnsTail[lower]) return idx.byReverseDnsTail[lower];
            if (lower.includes(".")) {
                const tail = root.getReverseDomainNameAppName(lower);
                if (tail && tail !== "desktop" && tail !== "client" && tail !== "app") {
                    if (idx.byExactId[tail]) return idx.byExactId[tail];
                    if (idx.byStartupClass[tail]) return idx.byStartupClass[tail];
                    if (idx.byReverseDnsTail[tail]) return idx.byReverseDnsTail[tail];
                }
            }
        }

        // Pass 5: Quickshell built-in heuristic lookup
        for (const norm of cleaned) {
            const heuristic = DesktopEntries.heuristicLookup(norm);
            if (heuristic) return heuristic;
        }

        // Pass 6: executable basename match
        for (const norm of cleaned) {
            const lower = norm.toLowerCase();
            if (idx.byExecBasename[lower]) return idx.byExecBasename[lower];
        }

        return null;
    }

    function canonicalAppId(candidates) {
        const entry = root.resolveDesktopEntry(candidates);
        if (entry && entry.id) {
            return root.normalizeAppId(entry.id);
        }
        const rawList = Array.isArray(candidates) ? candidates : [candidates];
        for (const c of rawList) {
            const norm = root.normalizeAppId(c);
            if (!norm) continue;
            const lower = norm.toLowerCase();
            if (root.appIdAliases[lower]) return root.appIdAliases[lower];
            return norm;
        }
        return "";
    }

    function fuzzyQuery(search: string): var { // Idk why list<DesktopEntry> doesn't work
        if (root.sloppySearch) {
            const results = list.map(obj => ({
                entry: obj,
                score: Levendist.computeScore(obj.name.toLowerCase(), search.toLowerCase())
            })).filter(item => item.score > root.scoreThreshold)
                .sort((a, b) => b.score - a.score)
            return results
                .map(item => item.entry)
        }

        return Fuzzy.go(search, preppedNames, {
            all: true,
            key: "name"
        }).map(r => {
            return r.obj.entry
        });
    }

    function iconExists(iconName) {
        if (!iconName || iconName.length == 0) return false;
        return (Quickshell.iconPath(iconName, true).length > 0)
            && !iconName.includes("image-missing");
    }

    function getReverseDomainNameAppName(str) {
        return str.split('.').slice(-1)[0]
    }

    function getKebabNormalizedAppName(str) {
        return str.toLowerCase().replace(/\s+/g, "-");
    }

    function getUndescoreToKebabAppName(str) {
        return str.toLowerCase().replace(/_/g, "-");
    }

    function guessIcon(str) {
        if (!str || str.length == 0) return "image-missing";

        const normalized = root.normalizeAppId(str);
        const directEntry = DesktopEntries.byId(str) ?? DesktopEntries.byId(normalized) ?? DesktopEntries.heuristicLookup(str);
        if (directEntry && directEntry.icon && iconExists(directEntry.icon)) return directEntry.icon;

        // Resolved desktop entry (handles .desktop, StartupWMClass, reverse-DNS, aliases)
        const resolvedEntry = root.resolveDesktopEntry(normalized);
        if (resolvedEntry && resolvedEntry.icon && iconExists(resolvedEntry.icon)) {
            return resolvedEntry.icon;
        }

        // Normal substitutions
        if (substitutions[normalized]) return substitutions[normalized];
        if (substitutions[normalized.toLowerCase()]) return substitutions[normalized.toLowerCase()];

        // Regex substitutions
        for (let i = 0; i < regexSubstitutions.length; i++) {
            const substitution = regexSubstitutions[i];
            const replacedName = normalized.replace(
                substitution.regex,
                substitution.replace,
            );
            if (replacedName != normalized) return replacedName;
        }

        // Icon exists -> return as is
        if (iconExists(normalized)) return normalized;

        // Simple guesses
        const lowercased = normalized.toLowerCase();
        if (iconExists(lowercased)) return lowercased;

        const reverseDomainNameAppName = getReverseDomainNameAppName(normalized);
        if (iconExists(reverseDomainNameAppName)) return reverseDomainNameAppName;

        const lowercasedDomainNameAppName = reverseDomainNameAppName.toLowerCase();
        if (iconExists(lowercasedDomainNameAppName)) return lowercasedDomainNameAppName;

        const kebabNormalizedGuess = getKebabNormalizedAppName(normalized);
        if (iconExists(kebabNormalizedGuess)) return kebabNormalizedGuess;

        const undescoreToKebabGuess = getUndescoreToKebabAppName(normalized);
        if (iconExists(undescoreToKebabGuess)) return undescoreToKebabGuess;

        // Search in desktop entries
        const iconSearchResults = Fuzzy.go(normalized, preppedIcons, {
            all: true,
            key: "name"
        }).map(r => {
            return r.obj.entry
        });
        if (iconSearchResults.length > 0) {
            const guess = iconSearchResults[0].icon
            if (iconExists(guess)) return guess;
        }

        const nameSearchResults = root.fuzzyQuery(normalized);
        if (nameSearchResults.length > 0) {
            const guess = nameSearchResults[0].icon
            if (iconExists(guess)) return guess;
        }

        // Fallback to desktop entry icon even if Quickshell.iconPath/iconExists failed
        if (directEntry && directEntry.icon) return directEntry.icon;
        if (resolvedEntry && resolvedEntry.icon) return resolvedEntry.icon;

        // Give up
        return "application-x-executable";
    }
}
