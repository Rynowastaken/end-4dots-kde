pragma Singleton
pragma ComponentBehavior: Bound

import qs.modules.common
import qs.modules.common.functions
import qs
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Notifications

/**
 * Provides extra features not in Quickshell.Services.Notifications:
 *  - Persistent storage
 *  - Popup notifications, with timeout
 *  - Notification groups by app
 */
Singleton {
	id: root
    component Notif: QtObject {
        id: wrapper
        required property int notificationId // Could just be `id` but it conflicts with the default prop in QtObject
        property Notification notification
        property list<var> actions: notification?.actions.map((action) => ({
            "identifier": action.identifier,
            "text": action.text,
        })) ?? []
        property bool popup: false
        property bool isTransient: notification?.hints.transient ?? false
        property string appIcon: notification?.appIcon ?? ""
        property string appName: notification?.appName ?? ""
        property string desktopEntry: notification?.desktopEntry ?? ""
        property string captureFile: "" // Screenshot to open on click, see captureFileFor()
        property string body: notification?.body ?? ""
        property string image: notification?.image ?? ""
        property string savedImage: "" // Copy on disk, see saveImage()
        property string summary: notification?.summary ?? ""
        property double time
        property string urgency: notification?.urgency.toString() ?? "normal"
        property Timer timer

        onNotificationChanged: {
            if (notification === null) {
                root.discardNotification(notificationId);
            }
        }
    }

    function notifToJSON(notif) {
        return {
            "notificationId": notif.notificationId,
            "actions": notif.actions,
            "appIcon": notif.appIcon,
            "appName": notif.appName,
            "desktopEntry": notif.desktopEntry,
            "captureFile": notif.captureFile,
            "body": notif.body,
            "image": notif.savedImage || notif.image,
            "summary": notif.summary,
            "time": notif.time,
            "urgency": notif.urgency,
        }
    }
    function notifToString(notif) {
        return JSON.stringify(notifToJSON(notif), null, 2);
    }

    component NotifTimer: Timer {
        required property int notificationId
        interval: 7000
        running: true
        onTriggered: () => {
            const index = root.list.findIndex((notif) => notif.notificationId === notificationId);
            const notifObject = root.list[index];
            print("[Notifications] Notification timer triggered for ID: " + notificationId + ", transient: " + notifObject?.isTransient);
            if (notifObject.isTransient) root.discardNotification(notificationId);
            else root.timeoutNotification(notificationId);
            destroy()
        }
    }

    property bool silent: false
    property int unread: 0
    property var filePath: Directories.notificationsPath
    property list<Notif> list: []
    property var popupList: list.filter((notif) => notif.popup);
    property bool popupInhibited: (GlobalStates?.sidebarRightOpen ?? false) || silent
    property var latestTimeForApp: ({})
    Component {
        id: notifComponent
        Notif {}
    }
    Component {
        id: notifTimerComponent
        NotifTimer {}
    }

    function stringifyList(list) {
        return JSON.stringify(list.map((notif) => notifToJSON(notif)), null, 2);
    }
    
    onListChanged: {
        // Update latest time for each app
        root.list.forEach((notif) => {
            if (!root.latestTimeForApp[notif.appName] || notif.time > root.latestTimeForApp[notif.appName]) {
                root.latestTimeForApp[notif.appName] = Math.max(root.latestTimeForApp[notif.appName] || 0, notif.time);
            }
        });
        // Remove apps that no longer have notifications
        Object.keys(root.latestTimeForApp).forEach((appName) => {
            if (!root.list.some((notif) => notif.appName === appName)) {
                delete root.latestTimeForApp[appName];
            }
        });
    }

    function appNameListForGroups(groups) {
        return Object.keys(groups).sort((a, b) => {
            // Sort by time, descending
            return groups[b].time - groups[a].time;
        });
    }

    function groupsForList(list) {
        const groups = {};
        list.forEach((notif) => {
            if (!groups[notif.appName]) {
                groups[notif.appName] = {
                    appName: notif.appName,
                    appIcon: notif.appIcon,
                    notifications: [],
                    time: 0
                };
            }
            groups[notif.appName].notifications.push(notif);
            // Always set to the latest time in the group
            groups[notif.appName].time = latestTimeForApp[notif.appName] || notif.time;
        });
        return groups;
    }

    property var groupsByAppName: groupsForList(root.list)
    property var popupGroupsByAppName: groupsForList(root.popupList)
    property list<string> appNameList: appNameListForGroups(root.groupsByAppName)
    property list<string> popupAppNameList: appNameListForGroups(root.popupGroupsByAppName)

    // Quickshell's notification IDs starts at 1 on each run, while saved notifications
    // can already contain higher IDs. This is for avoiding id collisions
    property int idOffset
    signal initDone();
    signal notify(notification: var);
    signal discard(id: int);
    signal discardAll();
    signal timeout(id: var);

	NotificationServer {
        id: notifServer
        // actionIconsSupported: true
        actionsSupported: true
        bodyHyperlinksSupported: true
        bodyImagesSupported: true
        bodyMarkupSupported: true
        bodySupported: true
        imageSupported: true
        keepOnReload: false
        persistenceSupported: true

        onNotification: (notification) => {
            notification.tracked = true
            const newNotifObject = notifComponent.createObject(root, {
                "notificationId": notification.id + root.idOffset,
                "notification": notification,
                "captureFile": root.captureFileFor(notification, notification.id + root.idOffset),
                "time": Date.now(),
            });
			root.list = [...root.list, newNotifObject];

            // Popup
            if (!root.popupInhibited) {
                newNotifObject.popup = true;
                if (notification.expireTimeout != 0) {
                    newNotifObject.timer = notifTimerComponent.createObject(root, {
                        "notificationId": newNotifObject.notificationId,
                        "interval": notification.expireTimeout < 0 ? (Config?.options.notifications.timeout ?? 7000) : notification.expireTimeout,
                    });
                }
                root.unread++;
            }
            root.notify(newNotifObject);
            // console.log(notifToString(newNotifObject));
            notifFileView.setText(stringifyList(root.list));
        }
    }

    function markAllRead() {
        root.unread = 0;
    }

    function discardNotification(id) {
        console.log("[Notifications] Discarding notification with ID: " + id);
        const index = root.list.findIndex((notif) => notif.notificationId === id);
        const notifServerIndex = notifServer.trackedNotifications.values.findIndex((notif) => notif.id + root.idOffset === id);
        if (index !== -1) {
            root.deleteSavedImages([root.list[index]]);
            root.list.splice(index, 1);
            notifFileView.setText(stringifyList(root.list));
            triggerListChange()
        }
        if (notifServerIndex !== -1) {
            notifServer.trackedNotifications.values[notifServerIndex].dismiss()
        }
        root.discard(id); // Emit signal
    }

    function discardAllNotifications() {
        root.deleteSavedImages(root.list);
        root.list = []
        triggerListChange()
        notifFileView.setText(stringifyList(root.list));
        notifServer.trackedNotifications.values.forEach((notif) => {
            notif.dismiss()
        })
        root.discardAll();
    }

    function cancelTimeout(id) {
        const index = root.list.findIndex((notif) => notif.notificationId === id);
        if (root.list[index] != null)
            root.list[index].timer.stop();
    }

    function timeoutNotification(id) {
        const index = root.list.findIndex((notif) => notif.notificationId === id);
        if (root.list[index] != null)
            root.list[index].popup = false;
        root.timeout(id);
    }

    function timeoutAll() {
        root.popupList.forEach((notif) => {
            root.timeout(notif.notificationId);
        })
        root.popupList.forEach((notif) => {
            notif.popup = false;
        });
    }

    function attemptInvokeAction(id, notifIdentifier) {
        console.log("[Notifications] Attempting to invoke action with identifier: " + notifIdentifier + " for notification ID: " + id);
        const notifServerIndex = notifServer.trackedNotifications.values.findIndex((notif) => notif.id + root.idOffset === id);
        console.log("Notification server index: " + notifServerIndex);
        if (notifServerIndex !== -1) {
            const notifServerNotif = notifServer.trackedNotifications.values[notifServerIndex];
            const action = notifServerNotif.actions.find((action) => action.identifier === notifIdentifier);
            // console.log("Action found: " + JSON.stringify(action));
            action.invoke()
        } 
        else {
            console.log("Notification not found in server: " + id)
        }
        root.discardNotification(id);
    }

    function windowsForApp(appIds) {
        return TaskbarApps.kdeWindows.filter((win) =>
            TaskbarApps.candidateListForWindow(win).some((winAppId) =>
                appIds.some((appId) => TaskbarApps.matchesAppId(winAppId, appId))));
    }

    function raiseAppWindow(appIds) {
        const windows = root.windowsForApp(appIds);
        if (windows.length === 0 || windows.some((win) => win.activated && !win.minimized)) return;
        (windows.find((win) => !win.minimized) ?? windows[0]).activate();
    }

    // Apps usually focus the right window themselves after their default action, but KWin can
    // refuse that since we don't hand out activation tokens. Give them a moment, then step in.
    Timer {
        id: raiseTimer
        property var appIds: []
        interval: 300
        onTriggered: root.raiseAppWindow(appIds)
    }

    readonly property string imageDir: FileUtils.trimFileProtocol(`${Directories.cache}/notifications/images`)

    /**
     * Images sent with a notification (e.g. Discord avatars) only live as long as the shell.
     * Keep a copy, so they're still there after a restart. `item` is an Image showing it.
     */
    function saveImage(notif, item) {
        const file = `${root.imageDir}/${Math.round(notif.time)}-${notif.notificationId}.png`;
        item.grabToImage((result) => {
            if (!root.list.includes(notif) || !result.saveToFile(file)) return; // Discarded meanwhile
            notif.savedImage = `file://${file}`;
            notifFileView.setText(stringifyList(root.list));
        });
    }

    function deleteSavedImages(notifs) {
        const files = notifs.map((notif) => FileUtils.trimFileProtocol(notif.savedImage || notif.image))
            .filter((path) => path.startsWith(`${root.imageDir}/`));
        if (files.length > 0) Quickshell.execDetached(["rm", "-f", "--", ...files]);
    }

    readonly property string captureDir: FileUtils.trimFileProtocol(`${Directories.cache}/notifications/captures`)
    readonly property int captureSlots: 30

    /**
     * Flameshot's notifications have no action, and clipboard captures don't exist as a file.
     * Returns the path it saved to, or keeps a copy of the clipboard image in one of
     * `captureSlots` reused files, so captures never pile up.
     */
    function captureFileFor(notification, id) {
        if (notification.appName.toLowerCase() !== "flameshot") return "";
        const savedPath = notification.body.match(/\/.+\.(?:png|jpe?g|webp|bmp)/i);
        if (savedPath) return savedPath[0];
        if (!/clipboard/i.test(notification.body)) return "";

        const file = `${root.captureDir}/${id % root.captureSlots}.png`;
        // The older notification using this slot must not open the new image
        root.list.forEach((notif) => { if (notif.captureFile === file) notif.captureFile = ""; });
        Quickshell.execDetached(["bash", "-c", `
            sleep 0.5 # Let the clipboard offer land
            mkdir -p "$2" && wl-paste --type image/png > "$1"
        `, "_", file, root.captureDir]);
        return file;
    }

    function openCapture(file) {
        Quickshell.execDetached(["bash", "-c", `
            if [ -s "$1" ]; then exec xdg-open "$1"; fi
            notify-send -a Screenshots "Screenshot not available" "The image is no longer on disk."
        `, "_", file]);
    }

    // Launching these on click is unhelpful: flameshot would only post another notification
    readonly property list<string> neverLaunchApps: ["flameshot"]

    function launcherEntryForApp(appIds) {
        const ids = appIds.map((appId) => appId.toLowerCase());
        if (ids.some((appId) => root.neverLaunchApps.includes(appId))) return null;
        return AppSearch.list.find((entry) =>
            ids.includes(entry.id.toLowerCase()) || ids.includes(entry.name.toLowerCase())) ?? null;
    }

    function launchEntry(entry) {
        if (entry.runInTerminal)
            Quickshell.execDetached(["bash", "-c", `${Config.options.apps.terminal} -e '${StringUtils.shellSingleQuoteEscape(entry.command.join(' '))}'`]);
        else
            entry.execute();
    }

    /**
     * Plain click on a notification: run its default action and bring its app to the front,
     * open the screenshot it is about, or launch the app if it has no window (e.g. Cachy-Update).
     * With nothing to open, a popup is just hidden (it stays in the sidebar).
     * Returns whether the click did anything.
     */
    function activateNotification(id) {
        const notif = root.list.find((notif) => notif.notificationId === id);
        if (!notif) return false;
        const appIds = [notif.desktopEntry, notif.appName].filter((appId) => appId.length > 0);
        const launcherEntry = root.launcherEntryForApp(appIds);
        console.log("[Notifications] Clicked notification with ID: " + id + ", launcher: " + launcherEntry?.id);

        if (notif.actions.some((action) => action.identifier === "default")) {
            raiseTimer.appIds = appIds;
            raiseTimer.restart();
            root.attemptInvokeAction(id, "default");
        } else if (root.windowsForApp(appIds).length > 0) {
            root.raiseAppWindow(appIds);
            root.discardNotification(id);
        } else if (notif.captureFile.length > 0) {
            root.openCapture(notif.captureFile);
            root.discardNotification(id);
        } else if (launcherEntry) {
            root.launchEntry(launcherEntry);
            root.discardNotification(id);
        } else if (notif.popup) {
            root.timeoutNotification(id);
            return true;
        } else {
            return false;
        }
        GlobalStates.sidebarRightOpen = false;
        return true;
    }

    function triggerListChange() {
        root.list = root.list.slice(0)
    }

    function refresh() {
        notifFileView.reload()
    }

    Component.onCompleted: {
        Quickshell.execDetached(["mkdir", "-p", root.imageDir]);
        refresh()
    }

    FileView {
        id: notifFileView
        path: Qt.resolvedUrl(filePath)
        onLoaded: {
            const fileContents = notifFileView.text()
            root.list = JSON.parse(fileContents).map((notif) => {
                return notifComponent.createObject(root, {
                    "notificationId": notif.notificationId,
                    "actions": [], // Notification actions are meaningless if they're not tracked by the server or the sender is dead
                    "appIcon": notif.appIcon,
                    "appName": notif.appName,
                    "desktopEntry": notif.desktopEntry ?? "",
                    "captureFile": notif.captureFile ?? "",
                    "body": notif.body,
                    "image": notif.image,
                    "summary": notif.summary,
                    "time": notif.time,
                    "urgency": notif.urgency,
                });
            });
            // Find largest notificationId
            let maxId = 0
            root.list.forEach((notif) => {
                maxId = Math.max(maxId, notif.notificationId)
            })

            console.log("[Notifications] File loaded")
            root.idOffset = maxId
            root.initDone()
        }
        onLoadFailed: (error) => {
            if(error == FileViewError.FileNotFound) {
                console.log("[Notifications] File not found, creating new file.")
                root.list = []
                notifFileView.setText(stringifyList(root.list));
            } else {
                console.log("[Notifications] Error loading file: " + error)
            }
        }
    }
}
