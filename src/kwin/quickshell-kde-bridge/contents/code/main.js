"use strict";

function shouldInclude(w) {
    if (!w) return false;
    if (w.specialWindow || w.desktopWindow || w.dock || w.popupWindow || w.skipTaskbar) return false;
    var cls = String(w.resourceClass || "").trim();
    if (!cls) return false;
    return true;
}

function updateWindows() {
    var wins = workspace.windowList();
    var active = workspace.activeWindow;
    var out = [];
    for (var i = 0; i < wins.length; i++) {
        var w = wins[i];
        if (!shouldInclude(w)) continue;
        out.push({
            id: String(w.internalId),
            appId: String(w.resourceClass),
            title: String(w.caption || w.resourceClass),
            activated: (active === w),
            minimized: Boolean(w.minimized)
        });
    }
    callDBus("org.kde.qs", "/bridge", "org.kde.qs.bridge", "updateWindows", JSON.stringify(out));
}

function hookWindow(w) {
    if (!w || w._qsBridgeHooked) return;
    w._qsBridgeHooked = true;
    if (w.captionChanged) w.captionChanged.connect(updateWindows);
    if (w.minimizedChanged) w.minimizedChanged.connect(updateWindows);
}

var existing = workspace.windowList();
for (var i = 0; i < existing.length; i++) {
    hookWindow(existing[i]);
}

workspace.windowAdded.connect(function (w) {
    hookWindow(w);
    updateWindows();
});
workspace.windowRemoved.connect(updateWindows);
workspace.windowActivated.connect(updateWindows);

updateWindows();
