pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland

/**
 * Provides access to Hyprland data, with KDE Plasma 6 (KWin bridge + KScreen) fallback.
 */
Singleton {
    id: root
    readonly property bool isHyprland: Boolean(Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE"))
    property int kwinCurrentDesktop: 1
    property double _lastDesktopSwitchMs: 0
    readonly property int desktopSwitchCooldownMs: 80
    property string kdeSyncRevision: TaskbarApps._lastRawJson
    property int _toplevelRevision: 0

    property var windowList: []
    property var addresses: []
    property var windowByAddress: ({})
    property var workspaces: []
    property var workspaceIds: []
    property var workspaceById: ({})
    property var activeWorkspace: null
    property var monitors: []
    property var desktopBounds: ({ minX: 0, minY: 0, maxX: 0, maxY: 0, width: 0, height: 0 })
    property var layers: ({})
    readonly property bool hasAnyFullscreen: hasFullscreenOnScreen("")
    readonly property bool hasAnyMaximized: hasMaximizedOnScreen("")

    onKdeSyncRevisionChanged: {
        if (!root.isHyprland)
            root.syncFromKdeBridge();
    }

    // Desktop switching helpers (Hyprland + KDE Plasma 6)
    function switchDesktopRelative(delta) {
        if (delta === 0)
            return;
        const now = Date.now();
        if (now - root._lastDesktopSwitchMs < root.desktopSwitchCooldownMs)
            return;
        root._lastDesktopSwitchMs = now;
        if (root.isHyprland) {
            Hyprland.dispatch(delta > 0 ? "workspace r+1" : "workspace r-1");
            return;
        }
        const method = delta > 0 ? "nextDesktop" : "previousDesktop";
        Quickshell.execDetached(["qdbus6", "org.kde.KWin", "/KWin", method]);
    }

    function setDesktop(desktopNum) {
        const n = Math.max(1, Math.round(desktopNum));
        if (root.isHyprland) {
            Hyprland.dispatch(`workspace ${n}`);
            return;
        }
        Quickshell.execDetached(["qdbus6", "org.kde.KWin", "/KWin", "setCurrentDesktop", String(n)]);
    }

    function _computeDesktopBounds(monitorList) {
        const list = Array.isArray(monitorList) ? monitorList : [];
        if (list.length === 0)
            return { minX: 0, minY: 0, maxX: 0, maxY: 0, width: 0, height: 0 };

        let minX = Infinity;
        let minY = Infinity;
        let maxX = -Infinity;
        let maxY = -Infinity;

        for (let i = 0; i < list.length; ++i) {
            const m = list[i];
            if (!m)
                continue;
            const mx = Number(m.x ?? 0);
            const my = Number(m.y ?? 0);
            const scale = (Number(m.scale) > 0) ? Number(m.scale) : 1.0;
            const lw = Number(m.logicalWidth ?? 0) > 0
                ? Number(m.logicalWidth)
                : Math.round(Number(m.width ?? 0) / scale);
            const lh = Number(m.logicalHeight ?? 0) > 0
                ? Number(m.logicalHeight)
                : Math.round(Number(m.height ?? 0) / scale);
            if (lw <= 0 || lh <= 0)
                continue;
            if (mx < minX) minX = mx;
            if (my < minY) minY = my;
            if (mx + lw > maxX) maxX = mx + lw;
            if (my + lh > maxY) maxY = my + lh;
        }

        if (!isFinite(minX) || !isFinite(minY) || !isFinite(maxX) || !isFinite(maxY))
            return { minX: 0, minY: 0, maxX: 0, maxY: 0, width: 0, height: 0 };

        return {
            minX: minX,
            minY: minY,
            maxX: maxX,
            maxY: maxY,
            width: Math.max(0, maxX - minX),
            height: Math.max(0, maxY - minY)
        };
    }

    function syncMonitorsFromScreens() {
        if (root.isHyprland)
            return;
        const screens = Quickshell.screens || [];
        const wsObj = { id: root.kwinCurrentDesktop, name: String(root.kwinCurrentDesktop) };
        const existingByName = {};
        if (Array.isArray(root.monitors)) {
            for (let i = 0; i < root.monitors.length; ++i) {
                const em = root.monitors[i];
                if (em && em.name)
                    existingByName[em.name] = em;
            }
        }

        const nextMonitors = [];
        for (let i = 0; i < screens.length; ++i) {
            const s = screens[i];
            if (!s)
                continue;
            const prev = existingByName[s.name];
            const scale = (prev && prev._fromKScreen && Number(prev.scale) > 0)
                ? Number(prev.scale)
                : ((Number(s.devicePixelRatio) > 0) ? Number(s.devicePixelRatio) : 1.0);
            const logW = (prev && prev._fromKScreen && Number(prev.logicalWidth) > 0)
                ? Number(prev.logicalWidth)
                : Number(s.width ?? 0);
            const logH = (prev && prev._fromKScreen && Number(prev.logicalHeight) > 0)
                ? Number(prev.logicalHeight)
                : Number(s.height ?? 0);
            const posX = (prev && prev._fromKScreen) ? Number(prev.x ?? 0) : Number(s.x ?? 0);
            const posY = (prev && prev._fromKScreen) ? Number(prev.y ?? 0) : Number(s.y ?? 0);
            nextMonitors.push({
                id: prev ? prev.id : i,
                name: s.name || "",
                x: posX,
                y: posY,
                width: (prev && prev._fromKScreen && Number(prev.width) > 0) ? Number(prev.width) : Math.round(logW * scale),
                height: (prev && prev._fromKScreen && Number(prev.height) > 0) ? Number(prev.height) : Math.round(logH * scale),
                logicalWidth: logW,
                logicalHeight: logH,
                scale: scale,
                transform: prev ? (prev.transform ?? 0) : 0,
                activeWorkspace: wsObj,
                reserved: [0, 0, 0, 0],
                focused: prev ? Boolean(prev.focused) : (i === 0),
                _fromKScreen: Boolean(prev && prev._fromKScreen)
            });
        }

        root.monitors = nextMonitors;
        root.desktopBounds = root._computeDesktopBounds(nextMonitors);
    }

    function monitorForScreen(screen) {
        if (!screen)
            return null;
        const name = String(screen.name ?? "");
        if (name.length > 0 && Array.isArray(root.monitors)) {
            const found = root.monitors.find(m => m && m.name === name);
            if (found)
                return found;
        }
        if (root.isHyprland) {
            const hm = Hyprland.monitorFor(screen);
            if (hm) {
                const scale = (Number(hm.scale) > 0) ? Number(hm.scale) : (Number(screen.devicePixelRatio) || 1.0);
                return {
                    id: hm.id ?? 0,
                    name: hm.name || name,
                    x: Number(hm.x ?? 0),
                    y: Number(hm.y ?? 0),
                    width: Number(hm.width ?? Math.round((screen.width || 0) * scale)),
                    height: Number(hm.height ?? Math.round((screen.height || 0) * scale)),
                    logicalWidth: Number(screen.width ?? 0),
                    logicalHeight: Number(screen.height ?? 0),
                    scale: scale,
                    activeWorkspace: hm.activeWorkspace ?? root.activeWorkspace,
                    reserved: [0, 0, 0, 0]
                };
            }
        }
        const fallbackScale = (Number(screen.devicePixelRatio) > 0) ? Number(screen.devicePixelRatio) : 1.0;
        const lw = Number(screen.width ?? 0);
        const lh = Number(screen.height ?? 0);
        return {
            id: 0,
            name: name,
            x: Number(screen.x ?? 0),
            y: Number(screen.y ?? 0),
            width: Math.round(lw * fallbackScale),
            height: Math.round(lh * fallbackScale),
            logicalWidth: lw,
            logicalHeight: lh,
            scale: fallbackScale,
            activeWorkspace: root.activeWorkspace ?? { id: root.kwinCurrentDesktop, name: String(root.kwinCurrentDesktop) },
            reserved: [0, 0, 0, 0]
        };
    }

    function getDesktopBounds() {
        if (root.desktopBounds && root.desktopBounds.width > 0 && root.desktopBounds.height > 0)
            return root.desktopBounds;
        if (Array.isArray(root.monitors) && root.monitors.length > 0)
            return root._computeDesktopBounds(root.monitors);
        const screens = Quickshell.screens || [];
        const fallbackList = [];
        for (let i = 0; i < screens.length; ++i) {
            const s = screens[i];
            if (!s) continue;
            fallbackList.push({
                x: Number(s.x ?? 0),
                y: Number(s.y ?? 0),
                logicalWidth: Number(s.width ?? 0),
                logicalHeight: Number(s.height ?? 0),
                scale: (Number(s.devicePixelRatio) > 0) ? Number(s.devicePixelRatio) : 1.0
            });
        }
        return root._computeDesktopBounds(fallbackList);
    }

    function _toplevelMatchesScreen(toplevel, screenName) {
        if (!screenName || !toplevel)
            return true;
        const screens = toplevel.screens;
        if (!screens || screens.length === 0)
            return true;
        for (let i = 0; i < screens.length; ++i) {
            if (screens[i]?.name === screenName)
                return true;
        }
        return false;
    }

    function hasFullscreenOnScreen(screenName) {
        void root._toplevelRevision;
        const curDesktop = root.kwinCurrentDesktop;
        const targetScreen = String(screenName ?? "");

        if (root.isHyprland) {
            let activeWsId = root.activeWorkspace?.id ?? -1;
            if (targetScreen.length > 0 && Array.isArray(root.monitors)) {
                const mon = root.monitors.find(m => m?.name === targetScreen);
                if (mon?.activeWorkspace?.id !== undefined)
                    activeWsId = mon.activeWorkspace.id;
            }
            return (root.windowList || []).some(w =>
                w && Number(w.fullscreen ?? 0) > 0 && (activeWsId <= 0 || w.workspace?.id === activeWsId)
            );
        }

        // Primary on KDE: KWin bridge windows scoped to current virtual desktop + screen
        const wins = root.windowList || [];
        for (let i = 0; i < wins.length; ++i) {
            const w = wins[i];
            if (!w || w.minimized)
                continue;
            const onCurrentDesktop = Boolean(w.onAllDesktops)
                || (Array.isArray(w.desktops) && w.desktops.includes(curDesktop))
                || (w.workspace?.id === curDesktop);
            if (!onCurrentDesktop)
                continue;
            if (targetScreen.length > 0 && w.output && w.output !== targetScreen)
                continue;
            if (Number(w.fullscreen ?? 0) > 0 || Boolean(w.fullScreen) || Boolean(w.waylandToplevel?.fullscreen))
                return true;
        }

        // Instant fallback via Wayland ToplevelManager (active toplevel, or all if bridge inactive)
        const activeToplevel = ToplevelManager.activeToplevel;
        if (activeToplevel && Boolean(activeToplevel.fullscreen) && !Boolean(activeToplevel.minimized)) {
            if (root._toplevelMatchesScreen(activeToplevel, targetScreen))
                return true;
        }

        if (!TaskbarApps.kwinBridgeActive) {
            const natives = ToplevelManager.toplevels?.values ?? [];
            for (let i = 0; i < natives.length; ++i) {
                const t = natives[i];
                if (t && Boolean(t.fullscreen) && !Boolean(t.minimized) && root._toplevelMatchesScreen(t, targetScreen))
                    return true;
            }
        }

        return false;
    }

    function hasMaximizedOnScreen(screenName) {
        void root._toplevelRevision;
        const curDesktop = root.kwinCurrentDesktop;
        const targetScreen = String(screenName ?? "");

        if (root.isHyprland) {
            let activeWsId = root.activeWorkspace?.id ?? -1;
            if (targetScreen.length > 0 && Array.isArray(root.monitors)) {
                const mon = root.monitors.find(m => m?.name === targetScreen);
                if (mon?.activeWorkspace?.id !== undefined)
                    activeWsId = mon.activeWorkspace.id;
            }
            return (root.windowList || []).some(w =>
                w && (Number(w.fullscreen ?? 0) === 1 || Boolean(w.maximized))
                && (activeWsId <= 0 || w.workspace?.id === activeWsId)
            );
        }

        // Primary on KDE: KWin bridge windows scoped to current virtual desktop + screen
        const wins = root.windowList || [];
        for (let i = 0; i < wins.length; ++i) {
            const w = wins[i];
            if (!w || w.minimized || Boolean(w.fullScreen) || Number(w.fullscreen ?? 0) >= 2)
                continue;
            const onCurrentDesktop = Boolean(w.onAllDesktops)
                || (Array.isArray(w.desktops) && w.desktops.includes(curDesktop))
                || (w.workspace?.id === curDesktop);
            if (!onCurrentDesktop)
                continue;
            const matchesScreen = targetScreen.length === 0
                || (w.output ? w.output === targetScreen : root._toplevelMatchesScreen(w.waylandToplevel, targetScreen));
            if (!matchesScreen)
                continue;
            if (Boolean(w.maximized) || Boolean(w.waylandToplevel?.maximized))
                return true;
        }

        // Instant fallback via Wayland ToplevelManager for active toplevel (unless bridge places it on another desktop)
        const activeToplevel = ToplevelManager.activeToplevel;
        if (activeToplevel && Boolean(activeToplevel.maximized) && !Boolean(activeToplevel.minimized) && !Boolean(activeToplevel.fullscreen)) {
            const bridgeMatch = wins.find(w => w && w.waylandToplevel === activeToplevel);
            const bridgeSaysOtherDesktop = bridgeMatch && !(
                Boolean(bridgeMatch.onAllDesktops)
                || (Array.isArray(bridgeMatch.desktops) && bridgeMatch.desktops.includes(curDesktop))
                || (bridgeMatch.workspace?.id === curDesktop)
            );
            if (!bridgeSaysOtherDesktop && root._toplevelMatchesScreen(activeToplevel, targetScreen))
                return true;
        }

        if (!TaskbarApps.kwinBridgeActive) {
            const natives = ToplevelManager.toplevels?.values ?? [];
            for (let i = 0; i < natives.length; ++i) {
                const t = natives[i];
                if (t && Boolean(t.maximized) && !Boolean(t.minimized) && !Boolean(t.fullscreen) && root._toplevelMatchesScreen(t, targetScreen))
                    return true;
            }
        }

        return false;
    }

    function syncFromKdeBridge() {
        if (root.isHyprland)
            return;
        const wins = TaskbarApps.kdeWindows || [];
        const mapped = [];
        const winByAddr = {};
        const occupiedSet = {};

        for (let i = 0; i < wins.length; ++i) {
            const w = wins[i];
            if (!w)
                continue;
            const dNum = (w.desktop && w.desktop > 0) ? w.desktop : root.kwinCurrentDesktop;
            const dList = (w.desktops && w.desktops.length > 0) ? w.desktops : [dNum];
            const isFs = Boolean(w.fullscreen) || Boolean(w.waylandToplevel?.fullscreen);
            const isMax = !isFs && (Boolean(w.maximized) || Boolean(w.waylandToplevel?.maximized));
            const hasGeom = (typeof w.x === "number" && typeof w.y === "number" && Number(w.width) > 0 && Number(w.height) > 0);
            const entry = {
                address: w.winId,
                internalId: w.winId,
                "class": w.appId || w.resourceClass || w.resourceName || "",
                initialClass: w.resourceClass || w.appId || "",
                title: w.title || "",
                workspace: { id: dNum },
                desktops: dList,
                onAllDesktops: Boolean(w.onAllDesktops),
                minimized: Boolean(w.minimized),
                activated: Boolean(w.activated),
                fullscreen: isFs ? 2 : 0,
                fullScreen: isFs,
                maximized: isMax,
                output: w.output || "",
                waylandToplevel: w.waylandToplevel || null,
                iconPath: w.iconPath || "",
                hasGeometry: hasGeom,
                at: hasGeom ? [w.x, w.y] : null,
                size: hasGeom ? [w.width, w.height] : null,
                stackIndex: Number(w.stackIndex ?? -1),
                // biggestWindowForWorkspace prefers the focused window over the literally largest one
                heuristicSize: w.activated ? [1000, 1000] : (w.minimized ? [10, 10] : [500, 500])
            };
            mapped.push(entry);
            winByAddr[entry.address] = entry;
            if (!entry.onAllDesktops) {
                for (let j = 0; j < dList.length; ++j) {
                    if (dList[j] > 0)
                        occupiedSet[dList[j]] = true;
                }
            }
        }

        root.windowList = mapped;
        root.windowByAddress = winByAddr;
        root.addresses = mapped.map(w => w.address);

        const wsIds = Object.keys(occupiedSet).map(k => parseInt(k)).sort((a, b) => a - b);
        const wsList = wsIds.map(id => ({
            id: id,
            name: String(id),
            windows: mapped.filter(w => !w.onAllDesktops && w.desktops.includes(id)).length
        }));
        const wsById = {};
        for (let i = 0; i < wsList.length; ++i)
            wsById[wsList[i].id] = wsList[i];
        root.workspaces = wsList;
        root.workspaceById = wsById;
        root.workspaceIds = wsIds;
        const activeWs = { id: root.kwinCurrentDesktop, name: String(root.kwinCurrentDesktop) };
        root.activeWorkspace = activeWs;

        if (Array.isArray(root.monitors) && root.monitors.length > 0) {
            let needsUpdate = false;
            for (let i = 0; i < root.monitors.length; ++i) {
                if (root.monitors[i]?.activeWorkspace?.id !== activeWs.id) {
                    needsUpdate = true;
                    break;
                }
            }
            if (needsUpdate) {
                root.monitors = root.monitors.map(m => Object.assign({}, m, { activeWorkspace: activeWs }));
            }
        }
    }

    // Convenient stuff

    function toplevelsForWorkspace(workspace) {
        return ToplevelManager.toplevels.values.filter(toplevel => {
            const address = `0x${toplevel.HyprlandToplevel?.address}`;
            var win = HyprlandData.windowByAddress[address];
            return win?.workspace?.id === workspace;
        })
    }

    function hyprlandClientsForWorkspace(workspace) {
        return root.windowList.filter(win => win.workspace?.id === workspace);
    }

    function clientForToplevel(toplevel) {
        if (!toplevel || !toplevel.HyprlandToplevel) {
            return null;
        }
        const address = `0x${toplevel?.HyprlandToplevel?.address}`;
        return root.windowByAddress[address];
    }

    // Internals

    function updateWindowList() {
        if (!root.isHyprland) {
            root.syncFromKdeBridge();
            return;
        }
        getClients.running = true;
    }

    function updateLayers() {
        if (!root.isHyprland) {
            root.layers = ({});
            return;
        }
        getLayers.running = true;
    }

    function updateMonitors() {
        if (!root.isHyprland) {
            root.syncMonitorsFromScreens();
            if (!kscreenDoctorProc.running)
                kscreenDoctorProc.running = true;
            return;
        }
        getMonitors.running = true;
    }

    function updateWorkspaces() {
        if (!root.isHyprland) {
            if (!kwinDesktopPoller.running)
                kwinDesktopPoller.running = true;
            return;
        }
        getWorkspaces.running = true;
        getActiveWorkspace.running = true;
    }

    function updateAll() {
        updateWindowList();
        updateMonitors();
        updateLayers();
        updateWorkspaces();
    }

    function biggestWindowForWorkspace(workspaceId) {
        const windowsInThisWorkspace = HyprlandData.windowList.filter(w => {
            if (!w || w.onAllDesktops) return false;
            if (Array.isArray(w.desktops) && w.desktops.length > 0)
                return w.desktops.includes(workspaceId);
            return w.workspace?.id == workspaceId;
        });
        return windowsInThisWorkspace.reduce((maxWin, win) => {
            const maxSize = maxWin?.heuristicSize ?? maxWin?.size;
            const winSize = win?.heuristicSize ?? win?.size;
            const maxArea = (maxSize?.[0] ?? 0) * (maxSize?.[1] ?? 0);
            const winArea = (winSize?.[0] ?? 0) * (winSize?.[1] ?? 0);
            return winArea > maxArea ? win : maxWin;
        }, null);
    }

    Component.onCompleted: {
        updateAll();
    }

    Connections {
        target: Quickshell
        enabled: !root.isHyprland
        ignoreUnknownSignals: true
        function onScreensChanged() {
            root.updateMonitors();
        }
    }

    Connections {
        target: TaskbarApps
        enabled: !root.isHyprland
        function onKdeWindowsChanged() {
            root.syncFromKdeBridge();
        }
    }

    Connections {
        target: ToplevelManager
        enabled: !root.isHyprland
        function onActiveToplevelChanged() {
            root._toplevelRevision++;
        }
    }

    Connections {
        target: ToplevelManager.toplevels
        enabled: !root.isHyprland
        function onValuesChanged() {
            root._toplevelRevision++;
            root.syncFromKdeBridge();
        }
    }

    Connections {
        target: ToplevelManager.activeToplevel
        enabled: !root.isHyprland && Boolean(ToplevelManager.activeToplevel)
        ignoreUnknownSignals: true
        function onFullscreenChanged() {
            root._toplevelRevision++;
        }
        function onMaximizedChanged() {
            root._toplevelRevision++;
        }
        function onMinimizedChanged() {
            root._toplevelRevision++;
        }
        function onScreensChanged() {
            root._toplevelRevision++;
        }
    }

    Process {
        id: kscreenDoctorProc
        running: false
        command: ["kscreen-doctor", "-j"]
        stdout: StdioCollector {
            id: kscreenDoctorCollector
            onStreamFinished: {
                const raw = (kscreenDoctorCollector.text || "").trim();
                if (!raw)
                    return;
                try {
                    const data = JSON.parse(raw);
                    const outputs = Array.isArray(data?.outputs) ? data.outputs : [];
                    const wsObj = { id: root.kwinCurrentDesktop, name: String(root.kwinCurrentDesktop) };
                    const screens = Quickshell.screens || [];
                    const screenByName = {};
                    for (let i = 0; i < screens.length; ++i) {
                        if (screens[i]?.name)
                            screenByName[screens[i].name] = screens[i];
                    }

                    const parsed = [];
                    for (let i = 0; i < outputs.length; ++i) {
                        const o = outputs[i];
                        if (!o || o.enabled === false || o.connected === false)
                            continue;
                        const s = screenByName[o.name];
                        const scale = (Number(o.scale) > 0)
                            ? Number(o.scale)
                            : ((s && Number(s.devicePixelRatio) > 0) ? Number(s.devicePixelRatio) : 1.0);
                        const rot = Number(o.rotation ?? 1);
                        const rotated90 = (rot === 2 || rot === 8);
                        const rawW = Number(o.size?.width ?? 0);
                        const rawH = Number(o.size?.height ?? 0);
                        const physW = rotated90 ? rawH : rawW;
                        const physH = rotated90 ? rawW : rawH;
                        const logW = physW > 0 ? Math.round(physW / scale) : Number(s?.width ?? 0);
                        const logH = physH > 0 ? Math.round(physH / scale) : Number(s?.height ?? 0);
                        const posX = (o.pos && typeof o.pos.x === "number") ? o.pos.x : Number(s?.x ?? 0);
                        const posY = (o.pos && typeof o.pos.y === "number") ? o.pos.y : Number(s?.y ?? 0);

                        parsed.push({
                            id: Number(o.id ?? i),
                            name: String(o.name ?? ""),
                            x: posX,
                            y: posY,
                            width: physW > 0 ? physW : Math.round(logW * scale),
                            height: physH > 0 ? physH : Math.round(logH * scale),
                            logicalWidth: logW,
                            logicalHeight: logH,
                            scale: scale,
                            transform: rot,
                            activeWorkspace: wsObj,
                            reserved: [0, 0, 0, 0],
                            focused: Number(o.priority ?? 0) === 1,
                            _fromKScreen: true
                        });
                    }

                    if (parsed.length > 0) {
                        root.monitors = parsed;
                        root.desktopBounds = root._computeDesktopBounds(parsed);
                    }
                } catch (e) {
                    console.warn("[HyprlandData] Failed to parse kscreen-doctor -j:", e);
                }
            }
        }
    }

    Process {
        id: kwinDesktopPoller
        running: !root.isHyprland
        command: ["qdbus6", "org.kde.KWin", "/KWin", "currentDesktop"]
        stdout: StdioCollector {
            onStreamFinished: {
                const val = parseInt(text.trim());
                if (!isNaN(val) && val > 0) {
                    root.kwinCurrentDesktop = val;
                    root.syncFromKdeBridge();
                }
            }
        }
    }

    Process {
        id: kwinDesktopListener
        running: !root.isHyprland
        command: ["dbus-monitor", "type='signal',interface='org.kde.KWin.VirtualDesktopManager',member='currentChanged'"]
        stdout: StdioCollector {
            waitForEnd: false
            onDataChanged: {
                if (!kwinDesktopPoller.running)
                    kwinDesktopPoller.running = true;
            }
        }
    }

    Connections {
        target: Hyprland
        enabled: root.isHyprland

        function onRawEvent(event) {
            if (["openlayer", "closelayer", "screencast"].includes(event.name)) return;
            updateAll()
        }
    }

    Process {
        id: getClients
        command: ["hyprctl", "clients", "-j"]
        stdout: StdioCollector {
            id: clientsCollector
            onStreamFinished: {
                root.windowList = JSON.parse(clientsCollector.text)
                let tempWinByAddress = {};
                for (var i = 0; i < root.windowList.length; ++i) {
                    var win = root.windowList[i];
                    tempWinByAddress[win.address] = win;
                }
                root.windowByAddress = tempWinByAddress;
                root.addresses = root.windowList.map(win => win.address);
            }
        }
    }

    Process {
        id: getMonitors
        command: ["hyprctl", "monitors", "-j"]
        stdout: StdioCollector {
            id: monitorsCollector
            onStreamFinished: {
                root.monitors = JSON.parse(monitorsCollector.text);
                root.desktopBounds = root._computeDesktopBounds(root.monitors);
            }
        }
    }

    Process {
        id: getLayers
        command: ["hyprctl", "layers", "-j"]
        stdout: StdioCollector {
            id: layersCollector
            onStreamFinished: {
                root.layers = JSON.parse(layersCollector.text);
            }
        }
    }

    Process {
        id: getWorkspaces
        command: ["hyprctl", "workspaces", "-j"]
        stdout: StdioCollector {
            id: workspacesCollector
            onStreamFinished: {
                var rawWorkspaces = JSON.parse(workspacesCollector.text);
                // Filter out invalid workspace ids (e.g. lock-screen temp workspace 2147483647 - N)
                root.workspaces = rawWorkspaces.filter(ws => ws.id >= 1 && ws.id <= 100);
                let tempWorkspaceById = {};
                for (var i = 0; i < root.workspaces.length; ++i) {
                    var ws = root.workspaces[i];
                    tempWorkspaceById[ws.id] = ws;
                }
                root.workspaceById = tempWorkspaceById;
                root.workspaceIds = root.workspaces.map(ws => ws.id);
            }
        }
    }

    Process {
        id: getActiveWorkspace
        command: ["hyprctl", "activeworkspace", "-j"]
        stdout: StdioCollector {
            id: activeWorkspaceCollector
            onStreamFinished: {
                root.activeWorkspace = JSON.parse(activeWorkspaceCollector.text);
            }
        }
    }
}