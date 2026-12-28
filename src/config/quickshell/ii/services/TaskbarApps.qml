pragma Singleton

import qs.modules.common
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland

Singleton {
    id: root

    property list<var> kdeWindows: []
    property list<var> apps: []
    property bool kwinBridgeActive: false
    property bool hasActiveWindow: false

    // Internal cache & persistent object pools to avoid QObject churn / ScriptModel destruction
    property string _lastRawJson: ""
    property string _lastDesktopIconsJson: ""
    property string _lastSyncedGeometriesJson: ""
    property var desktopIconPaths: ({})
    property var _nativeWrappers: []
    property var _windowPool: ({})
    property var _appPool: ({})
    property int _toplevelAttachRetries: 0

    function _sameArrayValues(a, b) {
        if (!Array.isArray(a) || !Array.isArray(b) || a.length !== b.length)
            return false;
        for (let i = 0; i < a.length; i++) {
            if (a[i] !== b[i])
                return false;
        }
        return true;
    }

    function _sameObjectList(a, b) {
        const lenA = a ? a.length : 0;
        const lenB = b ? b.length : 0;
        if (lenA !== lenB)
            return false;
        for (let i = 0; i < lenA; i++) {
            if (a[i] !== b[i])
                return false;
        }
        return true;
    }

    function parseDesktopIcons(rawText) {
        const text = (rawText ?? "").trim();
        if (!text || text === root._lastDesktopIconsJson)
            return;
        try {
            const parsed = JSON.parse(text);
            if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
                root._lastDesktopIconsJson = text;
                root.desktopIconPaths = parsed;
                root.rebuildApps();
            }
        } catch (e) {
            // Ignore transient partial read
        }
    }

    function resolveBridgeIconPath(appId, desktopEntry) {
        const map = root.desktopIconPaths;
        if (!map)
            return "";
        const candidates = [];
        const add = (v) => {
            const norm = root.normalizeId(v);
            if (!norm) return;
            const low = norm.toLowerCase();
            candidates.push(low);
            if (low.includes("."))
                candidates.push(low.split(".").pop());
        };
        add(desktopEntry?.id ?? "");
        add(appId ?? "");
        const iconName = String(desktopEntry?.icon ?? "").trim();
        if (iconName.length > 0) {
            if (iconName.startsWith("file://")) return iconName;
            if (iconName.startsWith("/")) return "file://" + iconName;
            candidates.push(iconName.toLowerCase());
        }
        for (const c of candidates) {
            if (map[c])
                return map[c];
        }
        return "";
    }

    // -------------------------------------------------------------------------
    // App ID Normalization & Matching Helpers
    // -------------------------------------------------------------------------

    function normalizeId(raw) {
        return AppSearch.normalizeAppId(raw);
    }

    function canonicalAppId(candidates) {
        return AppSearch.canonicalAppId(candidates);
    }

    function canonicalKey(candidates) {
        return root.canonicalAppId(candidates).toLowerCase();
    }

    function candidateListForWindow(w) {
        if (!w) return [];
        const raw = [
            w.desktopFileName,
            w.appId,
            w.rawAppId,
            w.resourceClass,
            w.resourceName
        ];
        const out = [];
        const seen = {};
        for (const item of raw) {
            const norm = root.normalizeId(item);
            if (!norm) continue;
            const lower = norm.toLowerCase();
            if (!seen[lower]) {
                seen[lower] = true;
                out.push(norm);
            }
        }
        return out;
    }

    function matchesAppId(a, b) {
        const normA = root.normalizeId(a).toLowerCase();
        const normB = root.normalizeId(b).toLowerCase();
        if (!normA || !normB) return false;
        if (normA === normB) return true;

        const keyA = root.canonicalKey(a);
        const keyB = root.canonicalKey(b);
        if (keyA && keyB && keyA === keyB) return true;

        // Reverse-DNS tail fallback when DesktopEntry wasn't resolved for one side
        const tailA = normA.includes(".") ? AppSearch.getReverseDomainNameAppName(normA) : normA;
        const tailB = normB.includes(".") ? AppSearch.getReverseDomainNameAppName(normB) : normB;
        if (tailA && tailA === tailB && (normA.includes(".") !== normB.includes("."))) {
            const entryA = AppSearch.resolveDesktopEntry(a);
            const entryB = AppSearch.resolveDesktopEntry(b);
            if (!entryA || !entryB || entryA.id === entryB.id) {
                return true;
            }
        }
        return false;
    }

    function isPinned(appId) {
        const pinnedApps = Config.options?.dock?.pinnedApps ?? [];
        return pinnedApps.some(id => root.matchesAppId(id, appId));
    }

    function togglePin(appId) {
        const pinnedApps = Config.options?.dock?.pinnedApps ?? [];
        if (root.isPinned(appId)) {
            Config.options.dock.pinnedApps = pinnedApps.filter(id => !root.matchesAppId(id, appId));
        } else {
            const canonical = root.canonicalAppId(appId) || root.normalizeId(appId);
            if (!canonical) return;
            Config.options.dock.pinnedApps = pinnedApps.concat([canonical]);
        }
    }

    function launchApp(appId) {
        const entry = AppSearch.resolveDesktopEntry(appId) ?? DesktopEntries.heuristicLookup(root.normalizeId(appId));
        if (entry && typeof entry.execute === "function") {
            entry.execute();
            return true;
        }
        return false;
    }

    function syncIconGeometries(byId, byApp, dockFallback) {
        if (!root.kwinBridgeActive)
            return;
        const payload = JSON.stringify({
            byId: byId || {},
            byApp: byApp || {},
            dockFallback: dockFallback || {}
        });
        if (payload === root._lastSyncedGeometriesJson)
            return;
        root._lastSyncedGeometriesJson = payload;
        Quickshell.execDetached([
            "qdbus6", "org.kde.qs", "/bridge",
            "org.kde.qs.bridge.setIconGeometries", payload
        ]);
    }

    // -------------------------------------------------------------------------
    // Native Wayland Toplevel Matching (for ScreencopyView live capture)
    // -------------------------------------------------------------------------

    function _titleSimilarityScore(titleA, titleB) {
        const a = String(titleA ?? "").trim();
        const b = String(titleB ?? "").trim();
        if (!a || !b) return 0;
        if (a === b) return 100;

        const al = a.toLowerCase();
        const bl = b.toLowerCase();
        if (al === bl) return 90;

        if (al.includes(bl) || bl.includes(al)) {
            const shorter = Math.min(al.length, bl.length);
            const longer = Math.max(al.length, bl.length);
            return 45 + Math.round(35 * (shorter / longer));
        }

        const tokensA = al.split(/[\s\-—–|:/\\]+/).filter(t => t.length > 1);
        const tokensB = bl.split(/[\s\-—–|:/\\]+/).filter(t => t.length > 1);
        if (tokensA.length === 0 || tokensB.length === 0) return 0;

        const setB = {};
        for (const t of tokensB) setB[t] = true;
        let overlap = 0;
        for (const t of tokensA) {
            if (setB[t]) overlap++;
        }
        if (overlap === 0) return 0;
        const union = tokensA.length + tokensB.length - overlap;
        return Math.round(35 * (overlap / union));
    }

    function _appMatchScore(kwinWrapper, nativeToplevel) {
        if (!kwinWrapper || !nativeToplevel || !nativeToplevel.appId) return 0;
        const nativeNorm = root.normalizeId(nativeToplevel.appId).toLowerCase();
        const nativeKey = root.canonicalKey(nativeToplevel.appId);
        const candidates = root.candidateListForWindow(kwinWrapper);
        const kwinKey = root.canonicalKey(candidates);

        if (kwinKey && nativeKey && kwinKey === nativeKey) return 65;

        for (const c of candidates) {
            const cl = c.toLowerCase();
            if (cl === nativeNorm) return 65;
            if (root.matchesAppId(cl, nativeNorm)) return 55;
            const tailC = cl.includes(".") ? cl.split(".").pop() : cl;
            const tailN = nativeNorm.includes(".") ? nativeNorm.split(".").pop() : nativeNorm;
            if (tailC.length > 2 && tailC === tailN) return 50;
        }
        return 0;
    }

    function _attachWaylandToplevels(kwinWrappers) {
        const wrappers = kwinWrappers ?? [];
        const natives = Array.from(ToplevelManager.toplevels?.values ?? []).filter(t => Boolean(t));
        const pairs = [];

        for (let wi = 0; wi < wrappers.length; wi++) {
            const wrapper = wrappers[wi];
            if (!wrapper) continue;
            for (let ni = 0; ni < natives.length; ni++) {
                const nt = natives[ni];
                const appScore = root._appMatchScore(wrapper, nt);
                const titleScore = root._titleSimilarityScore(wrapper.title, nt.title);

                // Allow exact/near-exact title match when Wayland app_id diverges from
                // KWin desktopFileName (e.g. Chromium/Helium/Electron PWAs or XWayland).
                if (appScore === 0 && titleScore < 85) continue;

                let total = appScore + titleScore;
                if (Boolean(wrapper.activated) === Boolean(nt.activated)) total += 6;
                if (Boolean(wrapper.minimized) === Boolean(nt.minimized)) total += 4;
                if (wrapper.waylandToplevel === nt) total += 15;

                if (total >= 50) {
                    pairs.push({ wi: wi, ni: ni, score: total });
                }
            }
        }

        pairs.sort((a, b) => b.score - a.score);

        const assignedWrapper = {};
        const usedNative = {};
        const matchedTargets = new Array(wrappers.length);
        for (let wi = 0; wi < wrappers.length; wi++) {
            matchedTargets[wi] = null;
        }

        for (const pair of pairs) {
            if (assignedWrapper[pair.wi] || usedNative[pair.ni]) continue;
            assignedWrapper[pair.wi] = true;
            usedNative[pair.ni] = true;
            matchedTargets[pair.wi] = natives[pair.ni];
        }

        let missingCount = 0;
        for (let wi = 0; wi < wrappers.length; wi++) {
            const wrapper = wrappers[wi];
            if (!wrapper) continue;
            const target = matchedTargets[wi];
            if (wrapper.waylandToplevel !== target) {
                wrapper.waylandToplevel = target;
            }
            if (target === null) {
                missingCount++;
            }
        }

        if (missingCount > 0 && natives.length > 0 && root._toplevelAttachRetries < 6) {
            toplevelAttachTimer.restart();
        } else if (missingCount === 0) {
            root._toplevelAttachRetries = 0;
            toplevelAttachTimer.stop();
        }
    }

    function ensureWaylandToplevels() {
        if (!root.kwinBridgeActive || !root.kdeWindows || root.kdeWindows.length === 0)
            return;
        root._toplevelAttachRetries = 0;
        root._attachWaylandToplevels(root.kdeWindows);
    }

    // -------------------------------------------------------------------------
    // KWin State File Parsing & Rebuild
    // -------------------------------------------------------------------------

    function parseKdeWindows(rawText) {
        const trimmed = (rawText ?? "").trim();
        if (trimmed.length === 0) {
            return;
        }
        if (trimmed === root._lastRawJson && root.kwinBridgeActive) {
            return;
        }
        try {
            const parsed = JSON.parse(trimmed);
            if (!Array.isArray(parsed)) return;

            const list = [];
            const seenWinIds = {};
            for (const item of parsed) {
                if (!item || typeof item !== "object") continue;
                const winId = String(item.id ?? item.internalId ?? "");
                if (!winId) continue;

                const desktopFileName = root.normalizeId(item.desktopFileName ?? "");
                const resourceClass = root.normalizeId(item.resourceClass ?? "");
                const resourceName = root.normalizeId(item.resourceName ?? "");
                const rawAppId = root.normalizeId(item.appId ?? desktopFileName ?? resourceClass ?? resourceName ?? "");
                const candidates = [desktopFileName, rawAppId, resourceClass, resourceName].filter(Boolean);
                const resolvedAppId = root.canonicalAppId(candidates) || rawAppId;
                if (!resolvedAppId) continue;

                const title = String(item.title ?? item.caption ?? "");
                const activated = Boolean(item.activated !== undefined ? item.activated : item.active);
                const minimized = Boolean(item.minimized);
                const maximized = Boolean(item.maximized);
                const fullscreen = Boolean(item.fullscreen !== undefined ? item.fullscreen : item.fullScreen);
                const output = String(item.output ?? item.screen ?? "");
                const desktopsArr = Array.isArray(item.desktops) ? item.desktops : [];
                const desktopNum = (item.desktop !== undefined && item.desktop !== null)
                    ? Number(item.desktop)
                    : (desktopsArr.length > 0 ? Number(desktopsArr[0]) : -1);
                const normalizedDesktop = isNaN(desktopNum) ? -1 : desktopNum;
                const desktopName = String(item.desktopName ?? "");
                const onAllDesktops = Boolean(item.onAllDesktops);
                const keepAbove = Boolean(item.keepAbove);
                const keepBelow = Boolean(item.keepBelow);
                const iconName = String(item.iconName ?? "");
                const iconPath = String(item.iconPath ?? "");
                const x = Number(item.x) || 0;
                const y = Number(item.y) || 0;
                const width = Number(item.width) || 0;
                const height = Number(item.height) || 0;
                const stackIndex = Number(item.stackIndex ?? -1);

                let proxy = root._windowPool[winId];
                if (proxy) {
                    if (proxy.appId !== resolvedAppId) proxy.appId = resolvedAppId;
                    if (proxy.rawAppId !== rawAppId) proxy.rawAppId = rawAppId;
                    if (proxy.desktopFileName !== desktopFileName) proxy.desktopFileName = desktopFileName;
                    if (proxy.resourceClass !== resourceClass) proxy.resourceClass = resourceClass;
                    if (proxy.resourceName !== resourceName) proxy.resourceName = resourceName;
                    if (proxy.title !== title) proxy.title = title;
                    if (proxy.activated !== activated) proxy.activated = activated;
                    if (proxy.minimized !== minimized) proxy.minimized = minimized;
                    if (proxy.maximized !== maximized) proxy.maximized = maximized;
                    if (proxy.fullscreen !== fullscreen) proxy.fullscreen = fullscreen;
                    if (proxy.output !== output) proxy.output = output;
                    if (proxy.desktop !== normalizedDesktop) proxy.desktop = normalizedDesktop;
                    if (!root._sameArrayValues(proxy.desktops, desktopsArr)) proxy.desktops = desktopsArr;
                    if (proxy.desktopName !== desktopName) proxy.desktopName = desktopName;
                    if (proxy.onAllDesktops !== onAllDesktops) proxy.onAllDesktops = onAllDesktops;
                    if (proxy.keepAbove !== keepAbove) proxy.keepAbove = keepAbove;
                    if (proxy.keepBelow !== keepBelow) proxy.keepBelow = keepBelow;
                    if (proxy.iconName !== iconName) proxy.iconName = iconName;
                    if (proxy.iconPath !== iconPath) proxy.iconPath = iconPath;
                    if (proxy.x !== x) proxy.x = x;
                    if (proxy.y !== y) proxy.y = y;
                    if (proxy.width !== width) proxy.width = width;
                    if (proxy.height !== height) proxy.height = height;
                    if (proxy.stackIndex !== stackIndex) proxy.stackIndex = stackIndex;
                    if (!proxy.isKwinWrapper) proxy.isKwinWrapper = true;
                } else {
                    proxy = kdeToplevelComp.createObject(root, {
                        winId: winId,
                        appId: resolvedAppId,
                        rawAppId: rawAppId,
                        desktopFileName: desktopFileName,
                        resourceClass: resourceClass,
                        resourceName: resourceName,
                        title: title,
                        activated: activated,
                        minimized: minimized,
                        maximized: maximized,
                        fullscreen: fullscreen,
                        output: output,
                        desktop: normalizedDesktop,
                        desktops: desktopsArr,
                        desktopName: desktopName,
                        onAllDesktops: onAllDesktops,
                        keepAbove: keepAbove,
                        keepBelow: keepBelow,
                        iconName: iconName,
                        iconPath: iconPath,
                        x: x,
                        y: y,
                        width: width,
                        height: height,
                        stackIndex: stackIndex,
                        isKwinWrapper: true,
                        waylandToplevel: null
                    });
                    root._windowPool[winId] = proxy;
                }
                seenWinIds[winId] = true;
                list.push(proxy);
            }

            const staleWindows = [];
            for (const existingId of Object.keys(root._windowPool)) {
                if (!seenWinIds[existingId]) {
                    staleWindows.push(root._windowPool[existingId]);
                    delete root._windowPool[existingId];
                }
            }

            root._toplevelAttachRetries = 0;
            root._attachWaylandToplevels(list);

            root._lastRawJson = trimmed;
            root.kwinBridgeActive = true;
            if (!root._sameObjectList(root.kdeWindows, list)) {
                root.kdeWindows = list;
            }
            root.rebuildApps();

            if (staleWindows.length > 0) {
                Qt.callLater(() => {
                    for (const obj of staleWindows) {
                        if (obj) obj.destroy();
                    }
                });
            }
        } catch (e) {
            console.log("TaskbarApps: failed to parse KDE windows JSON:", e);
        }
    }

    function _buildNativeWrappers() {
        const old = root._nativeWrappers ?? [];
        const natives = Array.from(ToplevelManager.toplevels?.values ?? []).filter(t => Boolean(t && t.appId));
        const list = [];
        for (let i = 0; i < natives.length; i++) {
            const nt = natives[i];
            const rawAppId = root.normalizeId(nt.appId);
            const resolvedAppId = root.canonicalAppId(rawAppId) || rawAppId;
            if (!resolvedAppId) continue;
            list.push(kdeToplevelComp.createObject(root, {
                winId: `native:${i}:${rawAppId}:${String(nt.title ?? "")}`,
                appId: resolvedAppId,
                rawAppId: rawAppId,
                desktopFileName: "",
                resourceClass: rawAppId,
                resourceName: rawAppId,
                title: String(nt.title ?? ""),
                activated: Boolean(nt.activated),
                minimized: Boolean(nt.minimized),
                maximized: Boolean(nt.maximized),
                fullscreen: Boolean(nt.fullscreen),
                output: "",
                desktop: -1,
                desktops: [],
                desktopName: "",
                onAllDesktops: false,
                iconName: "",
                iconPath: "",
                isKwinWrapper: false,
                waylandToplevel: nt
            }));
        }
        root._nativeWrappers = list;
        for (const obj of old) {
            if (obj) obj.destroy();
        }
        return list;
    }

    function _compileIgnoredRegexes() {
        const ignoredRegexStrings = Config.options?.dock?.ignoredAppRegexes ?? [];
        const compiled = [];
        for (const pattern of ignoredRegexStrings) {
            if (!pattern) continue;
            try {
                compiled.push(new RegExp(pattern, "i"));
            } catch (e) {
                console.log("TaskbarApps: invalid ignoredAppRegex:", pattern, e);
            }
        }
        return compiled;
    }

    function _isWindowIgnored(toplevel, ignoredRegexes) {
        if (!ignoredRegexes || ignoredRegexes.length === 0) return false;
        const candidates = root.candidateListForWindow(toplevel);
        return candidates.some(c => ignoredRegexes.some(re => re.test(c)));
    }

    function rebuildApps() {
        const map = new Map();

        const pinnedApps = Config.options?.dock?.pinnedApps ?? [];
        for (const rawPin of pinnedApps) {
            const canonical = root.canonicalAppId(rawPin) || root.normalizeId(rawPin);
            const key = canonical.toLowerCase();
            if (!key) continue;
            if (!map.has(key)) {
                map.set(key, {
                    appId: canonical,
                    canonicalKey: key,
                    pinned: true,
                    desktopEntry: AppSearch.resolveDesktopEntry(rawPin),
                    toplevels: []
                });
            }
        }

        const hasPinned = map.size > 0;
        if (hasPinned) {
            map.set("SEPARATOR", {
                appId: "SEPARATOR",
                canonicalKey: "separator",
                pinned: false,
                desktopEntry: null,
                toplevels: []
            });
        }

        const ignoredRegexes = root._compileIgnoredRegexes();
        const activeToplevels = root.kwinBridgeActive
            ? root.kdeWindows
            : root._buildNativeWrappers();

        let anyActive = false;
        for (const toplevel of activeToplevels) {
            if (!toplevel) continue;
            if (root._isWindowIgnored(toplevel, ignoredRegexes)) continue;

            const candidates = root.candidateListForWindow(toplevel);
            const canonical = root.canonicalAppId(candidates) || root.normalizeId(toplevel.appId);
            const key = canonical.toLowerCase();
            if (!key) continue;

            if (toplevel.activated && !toplevel.minimized) {
                anyActive = true;
            }

            let targetKey = key;
            if (!map.has(targetKey)) {
                for (const [existingKey, existingVal] of map) {
                    if (existingKey === "SEPARATOR") continue;
                    if (root.matchesAppId(existingVal.appId, canonical) ||
                        candidates.some(c => root.matchesAppId(existingVal.appId, c))) {
                        targetKey = existingKey;
                        break;
                    }
                }
            }

            if (!map.has(targetKey)) {
                map.set(targetKey, {
                    appId: canonical,
                    canonicalKey: targetKey,
                    pinned: false,
                    desktopEntry: AppSearch.resolveDesktopEntry(candidates),
                    toplevels: []
                });
            }
            map.get(targetKey).toplevels.push(toplevel);
        }

        if (hasPinned) {
            const keys = Array.from(map.keys());
            if (keys.length > 0 && keys[keys.length - 1] === "SEPARATOR") {
                map.delete("SEPARATOR");
            }
        }

        const newEntries = [];
        const seenAppKeys = {};
        for (const [mapKey, value] of map) {
            const poolKey = value.canonicalKey || mapKey;
            const toplevels = value.toplevels;
            const entryHasActive = toplevels.some(t => Boolean(t?.activated) && !Boolean(t?.minimized));
            const entryAllMinimized = toplevels.length > 0 && toplevels.every(t => Boolean(t?.minimized));
            const firstIconPath = toplevels.find(t => (t?.iconPath ?? "").length > 0)?.iconPath
                || root.resolveBridgeIconPath(value.appId, value.desktopEntry);
            const firstIconName = toplevels.find(t => (t?.iconName ?? "").length > 0)?.iconName ?? "";

            let entry = root._appPool[poolKey];
            if (entry) {
                if (entry.appId !== value.appId) entry.appId = value.appId;
                if (entry.canonicalKey !== value.canonicalKey) entry.canonicalKey = value.canonicalKey;
                if (!root._sameObjectList(entry.toplevels, toplevels)) entry.toplevels = toplevels;
                if (entry.pinned !== value.pinned) entry.pinned = value.pinned;
                if (entry.desktopEntry !== value.desktopEntry) entry.desktopEntry = value.desktopEntry;
                if (entry.iconName !== firstIconName) entry.iconName = firstIconName;
                if (entry.iconPath !== firstIconPath) entry.iconPath = firstIconPath;
                if (entry.hasActiveWindow !== entryHasActive) entry.hasActiveWindow = entryHasActive;
                if (entry.allMinimized !== entryAllMinimized) entry.allMinimized = entryAllMinimized;
            } else {
                entry = appEntryComp.createObject(root, {
                    appId: value.appId,
                    canonicalKey: value.canonicalKey,
                    toplevels: toplevels,
                    pinned: value.pinned,
                    desktopEntry: value.desktopEntry,
                    iconName: firstIconName,
                    iconPath: firstIconPath,
                    hasActiveWindow: entryHasActive,
                    allMinimized: entryAllMinimized
                });
                root._appPool[poolKey] = entry;
            }
            seenAppKeys[poolKey] = true;
            newEntries.push(entry);
        }

        const staleEntries = [];
        for (const existingKey of Object.keys(root._appPool)) {
            if (!seenAppKeys[existingKey]) {
                staleEntries.push(root._appPool[existingKey]);
                delete root._appPool[existingKey];
            }
        }

        if (root.hasActiveWindow !== anyActive) {
            root.hasActiveWindow = anyActive;
        }
        if (!root._sameObjectList(root.apps, newEntries)) {
            root.apps = newEntries;
        }
        if (staleEntries.length > 0) {
            Qt.callLater(() => {
                for (const obj of staleEntries) {
                    if (obj) obj.destroy();
                }
            });
        }
    }

    // -------------------------------------------------------------------------
    // Lifecycle, File Watcher & Fallback Poller
    // -------------------------------------------------------------------------

    Component.onCompleted: {
        desktopIconsFile.reload();
        kdeWindowsFile.reload();
        root.rebuildApps();
    }

    FileView {
        id: desktopIconsFile
        path: "/tmp/qs_kwin_desktop_icons.json"
        preload: true
        blockLoading: false
        watchChanges: true
        onFileChanged: desktopIconsFile.reload()
        onLoaded: root.parseDesktopIcons(desktopIconsFile.text())
    }

    FileView {
        id: kdeWindowsFile
        path: "/tmp/qs_kwin_windows.json"
        preload: true
        blockLoading: false
        watchChanges: true
        onFileChanged: kdeWindowsFile.reload()
        onLoaded: root.parseKdeWindows(kdeWindowsFile.text())
    }

    Timer {
        id: toplevelAttachTimer
        interval: 250
        repeat: false
        onTriggered: {
            if (!root.kwinBridgeActive)
                return;
            root._toplevelAttachRetries++;
            root._attachWaylandToplevels(root.kdeWindows);
        }
    }

    Timer {
        id: bridgeReloadTimer
        interval: 1000
        running: true
        repeat: true
        onTriggered: {
            kdeWindowsFile.reload();
            if (Object.keys(root.desktopIconPaths || {}).length === 0) {
                desktopIconsFile.reload();
            }
        }
    }

    Connections {
        target: Config.options?.dock ?? null
        function onPinnedAppsChanged() {
            root.rebuildApps();
        }
        function onIgnoredAppRegexesChanged() {
            root.rebuildApps();
        }
    }

    Connections {
        target: DesktopEntries
        function onApplicationsChanged() {
            if (root.kwinBridgeActive && root._lastRawJson.length > 0) {
                const raw = root._lastRawJson;
                root._lastRawJson = "";
                root.parseKdeWindows(raw);
            } else {
                root.rebuildApps();
            }
        }
    }

    Connections {
        target: ToplevelManager.toplevels
        function onValuesChanged() {
            if (root.kwinBridgeActive) {
                root._toplevelAttachRetries = 0;
                root._attachWaylandToplevels(root.kdeWindows);
            } else {
                root.rebuildApps();
            }
        }
    }

    // -------------------------------------------------------------------------
    // Components
    // -------------------------------------------------------------------------

    component KdeToplevelProxy: QtObject {
        required property string winId
        readonly property string internalId: winId
        required property string appId
        property string rawAppId: ""
        property string desktopFileName: ""
        property string resourceClass: ""
        property string resourceName: ""
        required property string title
        readonly property string caption: title
        required property bool activated
        readonly property bool active: activated
        required property bool minimized
        property bool maximized: false
        property bool fullscreen: false
        property string output: ""
        property int desktop: -1
        property var desktops: []
        property string desktopName: ""
        property bool onAllDesktops: false
        property bool keepAbove: false
        property bool keepBelow: false
        property string iconName: ""
        property string iconPath: ""
        // Frame geometry in global logical coordinates; zero size means unknown.
        property real x: 0
        property real y: 0
        property real width: 0
        property real height: 0
        property int stackIndex: -1
        property bool isKwinWrapper: true
        readonly property bool isKdeProxy: isKwinWrapper
        property var waylandToplevel: null
        readonly property var captureSource: waylandToplevel

        function _callBridge(plainMethod, atMethod, targetRect) {
            if (targetRect && targetRect.w > 0 && targetRect.h > 0) {
                Quickshell.execDetached([
                    "qdbus6", "org.kde.qs", "/bridge",
                    "org.kde.qs.bridge." + atMethod,
                    winId,
                    String(Math.round(targetRect.x)),
                    String(Math.round(targetRect.y)),
                    String(Math.round(targetRect.w)),
                    String(Math.round(targetRect.h))
                ]);
            } else {
                Quickshell.execDetached([
                    "qdbus6", "org.kde.qs", "/bridge",
                    "org.kde.qs.bridge." + plainMethod,
                    winId
                ]);
            }
        }

        function activate(targetRect) {
            if (isKwinWrapper && winId.length > 0) {
                _callBridge("activateWindow", "activateWindowAt", targetRect);
            } else if (waylandToplevel && typeof waylandToplevel.activate === "function") {
                waylandToplevel.activate();
            }
        }

        function minimize(targetRect) {
            if (isKwinWrapper && winId.length > 0) {
                _callBridge("minimizeWindow", "minimizeWindowAt", targetRect);
            } else if (waylandToplevel) {
                try { waylandToplevel.minimized = true; } catch (e) {}
            }
        }

        function toggleMinimize(targetRect) {
            if (isKwinWrapper && winId.length > 0) {
                _callBridge("toggleMinimizeWindow", "toggleMinimizeWindowAt", targetRect);
            } else if (waylandToplevel) {
                try { waylandToplevel.minimized = !waylandToplevel.minimized; } catch (e) {}
            }
        }

        function activateOrMinimize(targetRect) {
            if (isKwinWrapper && winId.length > 0) {
                _callBridge("activateOrMinimizeWindow", "toggleMinimizeWindowAt", targetRect);
            } else if (waylandToplevel && typeof waylandToplevel.activate === "function") {
                waylandToplevel.activate();
            }
        }

        function close() {
            if (isKwinWrapper && winId.length > 0) {
                Quickshell.execDetached(["qdbus6", "org.kde.qs", "/bridge", "org.kde.qs.bridge.closeWindow", winId]);
            } else if (waylandToplevel && typeof waylandToplevel.close === "function") {
                waylandToplevel.close();
            }
        }
    }

    Component {
        id: kdeToplevelComp
        KdeToplevelProxy {}
    }

    component TaskbarAppEntry: QtObject {
        required property string appId
        property string canonicalKey: ""
        required property list<var> toplevels
        required property bool pinned
        property var desktopEntry: null
        property string iconName: ""
        property string iconPath: ""
        property bool hasActiveWindow: false
        property bool allMinimized: false
    }

    Component {
        id: appEntryComp
        TaskbarAppEntry {}
    }
}