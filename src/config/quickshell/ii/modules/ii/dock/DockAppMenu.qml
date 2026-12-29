pragma ComponentBehavior: Bound
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import qs.modules.ii.overview as Overview
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import org.kde.kirigami as Kirigami

PanelWindow {
    id: menuWindow

    property bool open: false
    property real dockHeight: 85
    property string activeTab: "all"
    // Keep the local input private to this screen; only its open menu writes the
    // shared query. An inactive menu never creates clipboard/result delegates.
    readonly property string searchQuery: searchInput.text
    readonly property bool searching: open && searchQuery.trim().length > 0
    readonly property var results: searching && LauncherSearch.query === searchQuery
        ? LauncherSearch.results : []
    property string selectedResultKey: ""
    readonly property int resultIndex: {
        const i = selectedResultKey ? results.findIndex(r => r.key === selectedResultKey) : -1;
        return i >= 0 ? i : (results.length ? 0 : -1);
    }
    readonly property string highlightQuery: {
        const p = Config.options.search.prefix;
        return StringUtils.cleanOnePrefix(searchQuery, [p.action, p.app, p.clipboard, p.emojis, p.math, p.shellCommand, p.webSearch]);
    }
    readonly property bool defaultCommandNeedsSelection: {
        const row = results[resultIndex];
        const prefix = Config.options.search.prefix.shellCommand;
        return row?.resultKind === "command" && selectedResultKey !== row.key
            && !(prefix && searchQuery.startsWith(prefix));
    }
    property var recentAppIds: []
    property bool _initialFocusPending: false
    property bool _hideForRegionSearch: false
    property int selectedIndex: -1 // App highlighted from the keyboard, -1 for none

    readonly property var categoryMeta: ({
        "AudioVideo":  { label: "Media",     icon: "play_circle" },
        "Development": { label: "Dev",       icon: "code" },
        "Education":   { label: "Education", icon: "school" },
        "Game":        { label: "Games",     icon: "sports_esports" },
        "Graphics":    { label: "Graphics",  icon: "palette" },
        "Network":     { label: "Internet",  icon: "public" },
        "Office":      { label: "Office",    icon: "description" },
        "Science":     { label: "Science",   icon: "science" },
        "Settings":    { label: "Settings",  icon: "tune" },
        "System":      { label: "System",    icon: "terminal" },
        "Utility":     { label: "Utilities", icon: "build" }
    })

    readonly property var filterTabs: {
        const tabs = [
            { id: "all",       label: "All",       icon: "apps" },
            { id: "favorites", label: "Favorites", icon: "star" },
            { id: "recent",    label: "Recent",    icon: "history" }
        ];
        const cats = LauncherSearch.appCategories ?? [];
        for (let i = 0; i < cats.length; i++) {
            const cat = cats[i];
            const meta = menuWindow.categoryMeta[cat];
            tabs.push({
                id: "cat:" + cat,
                label: meta ? meta.label : cat,
                icon: meta ? meta.icon : "category"
            });
        }
        return tabs;
    }

    readonly property var filteredApps: {
        // Reactive dependencies
        const _all = AppSearch.list;
        const _pinnedDock = Config.options?.dock?.pinnedApps ?? [];
        const _pinnedLauncher = Config.options?.launcher?.pinnedApps ?? [];
        const _running = TaskbarApps.apps;
        const _recent = menuWindow.recentAppIds;
        if (menuWindow.searching)
            return [];

        if (menuWindow.activeTab === "favorites") {
            const seen = {};
            const out = [];
            const combined = [..._pinnedDock, ..._pinnedLauncher];
            for (let i = 0; i < combined.length; i++) {
                const entry = AppSearch.resolveDesktopEntry(combined[i]) ?? DesktopEntries.byId(combined[i]);
                if (!entry || !entry.id) continue;
                const key = AppSearch.normalizeAppId(entry.id).toLowerCase();
                if (!seen[key]) {
                    seen[key] = true;
                    out.push(entry);
                }
            }
            return out;
        }

        if (menuWindow.activeTab === "recent") {
            const seen = {};
            const out = [];
            const addEntry = (entry) => {
                if (!entry || !entry.id) return;
                const key = AppSearch.normalizeAppId(entry.id).toLowerCase();
                if (!seen[key]) {
                    seen[key] = true;
                    out.push(entry);
                }
            };
            for (let i = 0; i < _recent.length; i++) {
                addEntry(AppSearch.resolveDesktopEntry(_recent[i]) ?? DesktopEntries.byId(_recent[i]));
            }
            for (let i = 0; i < _running.length; i++) {
                const app = _running[i];
                if (!app || app.appId === "SEPARATOR" || !(app.toplevels?.length > 0)) continue;
                addEntry(app.desktopEntry ?? AppSearch.resolveDesktopEntry(app.appId));
            }
            return out;
        }

        if (menuWindow.activeTab.startsWith("cat:")) {
            const targetCat = menuWindow.activeTab.slice(4);
            return _all
                .filter(e => Boolean(e && e.name && e.categories?.includes(targetCat)))
                .slice()
                .sort((a, b) => String(a.name).localeCompare(String(b.name)));
        }

        return _all
            .filter(e => Boolean(e && e.name))
            .slice()
            .sort((a, b) => String(a.name).localeCompare(String(b.name)));
    }

    function toggle() {
        if (menuWindow.open)
            menuWindow.close();
        else
            menuWindow.show();
    }

    function show() {
        menuWindow._hideForRegionSearch = false;
        searchInput.clear();
        menuWindow.selectedResultKey = "";
        menuWindow.selectedIndex = -1;
        menuWindow.open = true;
        LauncherSearch.query = "";
    }

    function moveSelection(delta) {
        const count = menuWindow.filteredApps.length;
        if (count === 0)
            return;
        const current = menuWindow.selectedIndex;
        menuWindow.selectedIndex = current < 0 ? 0 : Math.max(0, Math.min(count - 1, current + delta));
        appGrid.positionViewAtIndex(menuWindow.selectedIndex, GridView.Contain);
    }

    function launchSelected() {
        const entry = menuWindow.filteredApps[Math.max(0, menuWindow.selectedIndex)];
        if (entry)
            menuWindow.launchEntry(entry);
    }

    function close() {
        if (!menuWindow.open)
            return;
        const clearShared = !GlobalStates.overviewOpen && LauncherSearch.query === menuWindow.searchQuery;
        menuWindow.open = false;
        if (clearShared)
            LauncherSearch.query = "";
        searchInput.clear();
        menuWindow.selectedResultKey = "";
    }

    function moveResult(delta) {
        const count = results.length;
        if (!count) return;
        const i = Math.max(0, Math.min(count - 1, resultIndex + delta));
        selectedResultKey = results[i].key;
        resultList.positionViewAtIndex(i, ListView.Contain);
    }

    function runResult(entry, explicitlyChosen) {
        if (!open || !searching || !entry || entry.ready === false || typeof entry.execute !== "function")
            return;
        // Typing an unmatched app name must not silently turn Return into an
        // arbitrary shell command. Click/select the command row, or use its prefix.
        const prefix = Config.options.search.prefix.shellCommand;
        if (entry.resultKind === "command" && !explicitlyChosen && !(prefix && searchQuery.startsWith(prefix)))
            return;
        const execute = entry.execute;
        if (entry.id) recordRecent(entry.id);
        close();
        execute();
    }

    function acceptSelection() {
        if (searching) {
            const entry = results[resultIndex];
            runResult(entry, !!entry && selectedResultKey === entry.key);
        } else {
            launchSelected();
        }
    }

    function clearSearch() {
        searchInput.clear();
        searchInput.forceActiveFocus();
    }

    function recordRecent(appId) {
        const norm = AppSearch.normalizeAppId(appId);
        if (!norm) return;
        const low = norm.toLowerCase();
        const next = [norm, ...menuWindow.recentAppIds.filter(id => id.toLowerCase() !== low)].slice(0, 24);
        menuWindow.recentAppIds = next;
    }

    function launchEntry(entry) {
        if (!entry) return;
        menuWindow.recordRecent(entry.id);
        if (typeof entry.execute === "function") {
            entry.execute();
        }
        menuWindow.close();
    }

    function isRunning(entry) {
        if (!entry || !entry.id) return false;
        const apps = TaskbarApps.apps ?? [];
        for (let i = 0; i < apps.length; i++) {
            const a = apps[i];
            if (!a || a.appId === "SEPARATOR" || !(a.toplevels?.length > 0)) continue;
            if (TaskbarApps.matchesAppId(a.appId, entry.id)) return true;
        }
        return false;
    }

    function resolveIconUrl(entry) {
        if (!entry) return "";
        const bridgePath = TaskbarApps.resolveBridgeIconPath(entry.id ?? "", entry);
        if (bridgePath && bridgePath.length > 0) {
            return bridgePath.startsWith("file://") ? bridgePath : ("file://" + bridgePath);
        }
        const rawIcon = String(entry.icon ?? "").trim();
        if (rawIcon.startsWith("file://")) return rawIcon;
        if (rawIcon.startsWith("/")) return "file://" + rawIcon;
        const iconName = rawIcon || AppSearch.guessIcon(entry.id ?? "");
        if (iconName.length > 0) {
            const qsPath = Quickshell.iconPath(iconName, true);
            if (qsPath && qsPath.length > 0 && !qsPath.includes("image-missing"))
                return qsPath;
        }
        return "";
    }

    visible: menuWindow.open || (!menuWindow._hideForRegionSearch && menuCard.opacity > 0.01)
    color: "transparent"

    BackgroundEffect.blurRegion: Region {
        id: menuBlurRegion
        item: (Config.options.appearance.transparency.enable && menuWindow.open) ? menuCard : null
        radius: menuCard.radius
    }
    Timer { // The card moves and grows as it opens, so match the blur to where it ends up
        id: menuBlurTimer
        interval: 280
        onTriggered: menuBlurRegion.changed()
    }

    WlrLayershell.namespace: "quickshell:dockAppMenu"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: !menuWindow.open
        ? WlrKeyboardFocus.None
        : ((HyprlandData.isHyprland || !menuWindow._initialFocusPending)
            ? WlrKeyboardFocus.OnDemand
            : WlrKeyboardFocus.Exclusive)

    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }

    Timer {
        id: initialFocusTimer
        interval: 160
        repeat: false
        onTriggered: {
            if (menuWindow.open) {
                searchInput.forceActiveFocus();
            }
            menuWindow._initialFocusPending = false;
        }
    }

    onOpenChanged: {
        if (menuWindow.open) {
            menuBlurTimer.restart();
            if (!HyprlandData.isHyprland) {
                menuWindow._initialFocusPending = true;
                initialFocusTimer.interval = 160;
                initialFocusTimer.restart();
            }
            GlobalFocusGrab.addDismissable(menuWindow);
            Qt.callLater(() => searchInput.forceActiveFocus());
        } else {
            initialFocusTimer.stop();
            menuWindow._initialFocusPending = false;
            GlobalFocusGrab.removeDismissable(menuWindow);
        }
    }

    Connections {
        target: GlobalFocusGrab
        function onDismissed() {
            if (menuWindow.open) {
                menuWindow.close();
            }
        }
    }

    Item {
        id: rootContainer
        anchors.fill: parent
        property bool windowActive: Window.active

        onWindowActiveChanged: {
            if (windowActive && menuWindow._initialFocusPending) {
                searchInput.forceActiveFocus();
                initialFocusTimer.interval = 40;
                initialFocusTimer.restart();
            }
        }

        // Click anywhere outside the menu card to dismiss
        MouseArea {
            anchors.fill: parent
            enabled: menuWindow.open
            onClicked: menuWindow.close()
        }

        Keys.onPressed: event => {
            if (event.key === Qt.Key_Escape && !searchInput.inputMethodComposing) {
                if (menuWindow.searchQuery.length > 0) {
                    menuWindow.clearSearch();
                } else {
                    menuWindow.close();
                }
                event.accepted = true;
            }
        }

        StyledRectangularShadow {
            target: menuCard
            opacity: menuCard.opacity
        }

        Rectangle {
            id: menuCard
            objectName: "menuCard"
            width: Math.min(800, Math.max(460, rootContainer.width - 48))
            height: Math.min(590, Math.max(360, rootContainer.height - menuWindow.dockHeight - 96))
            anchors {
                horizontalCenter: parent.horizontalCenter
                bottom: parent.bottom
                bottomMargin: menuWindow.dockHeight + 10
            }
            radius: Appearance.rounding.verylarge
            color: Appearance.colors.colLayer0
            border.width: 1
            border.color: Appearance.colors.colLayer0Border
            clip: true

            opacity: menuWindow.open ? 1.0 : 0.0
            scale: menuWindow.open ? 1.0 : 0.96
            transformOrigin: Item.Bottom
            transform: Translate {
                y: menuWindow.open ? 0 : 18
                Behavior on y {
                    NumberAnimation {
                        duration: menuWindow.open ? 260 : 180
                        easing.type: Easing.BezierSpline
                        easing.bezierCurve: menuWindow.open
                            ? Appearance.animationCurves.emphasizedDecel
                            : Appearance.animationCurves.emphasizedAccel
                    }
                }
            }

            Behavior on opacity {
                NumberAnimation {
                    duration: menuWindow.open ? 220 : 150
                    easing.type: Easing.OutCubic
                }
            }
            Behavior on scale {
                NumberAnimation {
                    duration: menuWindow.open ? 260 : 180
                    easing.type: Easing.OutCubic
                }
            }

            // Swallow clicks inside the card so they don't hit the backdrop MouseArea
            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
            }

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 16
                spacing: 14

                // Search field and search/overview buttons. Do not let the
                // nested search tools stretch the header into the grid.
                RowLayout {
                    id: launcherHeader
                    objectName: "launcherHeader"
                    Layout.fillWidth: true
                    Layout.fillHeight: false
                    Layout.minimumHeight: 48
                    Layout.preferredHeight: 48
                    Layout.maximumHeight: 48
                    spacing: 8

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Layout.minimumWidth: 100
                        implicitHeight: 48
                        radius: Appearance.rounding.full
                        color: Appearance.colors.colLayer1

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 18
                            anchors.rightMargin: 10
                            spacing: 12

                            MaterialSymbol {
                                text: "search"
                                iconSize: 22
                                color: Appearance.colors.colPrimary
                            }

                            TextInput {
                                id: searchInput
                                objectName: "launcherSearchField"
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                Layout.preferredWidth: 200
                                Layout.alignment: Qt.AlignVCenter
                                color: Appearance.colors.colOnLayer0
                                selectionColor: Appearance.colors.colPrimaryContainer
                                selectedTextColor: Appearance.colors.colOnPrimaryContainer
                                font.family: Appearance.font.family.main
                                font.pixelSize: Appearance.font.pixelSize.normal
                                clip: true

                                onTextChanged: {
                                    if (menuWindow.open && !GlobalStates.overviewOpen) {
                                        menuWindow.selectedResultKey = "";
                                        LauncherSearch.query = text.trim().length > 0 ? text : "";
                                        resultList.positionViewAtBeginning();
                                    }
                                    menuWindow.selectedIndex = -1;
                                }

                                Keys.onPressed: event => {
                                    if (inputMethodComposing) {
                                        event.accepted = false;
                                        return;
                                    }
                                    const typing = menuWindow.searching;
                                    if (typing) {
                                        const row = menuWindow.results[menuWindow.resultIndex];
                                        if (event.key === Qt.Key_Down || event.key === Qt.Key_Up) {
                                            menuWindow.moveResult(event.key === Qt.Key_Down ? 1 : -1);
                                        } else if (event.key === Qt.Key_Tab && event.modifiers === Qt.NoModifier && row && row.ready !== false) {
                                            text = row.name;
                                            cursorPosition = text.length;
                                        } else if (event.key === Qt.Key_Delete && event.modifiers === Qt.ShiftModifier && row?.resultKind === "clipboard") {
                                            const action = row.actions.find(a => a.name === Translation.tr("Delete"));
                                            if (action) action.execute();
                                        } else {
                                            event.accepted = false;
                                            return;
                                        }
                                        event.accepted = true;
                                        return;
                                    }
                                    if (event.key === Qt.Key_Down)
                                        menuWindow.moveSelection(appGrid.columns);
                                    else if (event.key === Qt.Key_Up)
                                        menuWindow.moveSelection(-appGrid.columns);
                                    else if (event.key === Qt.Key_Right && !text.length)
                                        menuWindow.moveSelection(1);
                                    else if (event.key === Qt.Key_Left && !text.length)
                                        menuWindow.moveSelection(-1);
                                    else
                                        return;
                                    event.accepted = true;
                                }
                                onAccepted: menuWindow.acceptSelection()
                                Keys.onEscapePressed: event => {
                                    if (inputMethodComposing) {
                                        event.accepted = false;
                                        return;
                                    }
                                    if (text.length > 0) menuWindow.clearSearch();
                                    else menuWindow.close();
                                    event.accepted = true;
                                }

                                StyledText {
                                    anchors.verticalCenter: parent.verticalCenter
                                    visible: searchInput.text.length === 0 && searchInput.preeditText.length === 0
                                    text: Translation.tr("Search, calculate or run")
                                    font.pixelSize: Appearance.font.pixelSize.normal
                                    color: Appearance.colors.colSubtext
                                }
                            }

                            RippleButton {
                                visible: searchInput.text.length > 0
                                implicitWidth: 32
                                implicitHeight: 32
                                buttonRadius: Appearance.rounding.full
                                colBackground: "transparent"
                                onClicked: menuWindow.clearSearch()
                                contentItem: MaterialSymbol {
                                    anchors.fill: parent
                                    horizontalAlignment: Text.AlignHCenter
                                    verticalAlignment: Text.AlignVCenter
                                    text: "close"
                                    iconSize: 18
                                    color: Appearance.colors.colSubtext
                                }
                            }
                        }
                    }

                    Overview.SearchTools {
                        onRegionSearchRequested: {
                            // Exclude the fading card from the region screenshot.
                            menuWindow._hideForRegionSearch = true;
                            menuWindow.close();
                        }
                    }

                    RippleButton {
                        implicitWidth: 48
                        implicitHeight: 48
                        Layout.fillWidth: false
                        Layout.fillHeight: false
                        buttonRadius: Appearance.rounding.full
                        colBackground: Appearance.colors.colLayer1
                        colBackgroundHover: Appearance.colors.colLayer1Hover
                        onClicked: {
                            menuWindow.close();
                            GlobalStates.overviewOpen = true;
                        }
                        contentItem: MaterialSymbol {
                            anchors.fill: parent
                            horizontalAlignment: Text.AlignHCenter
                            verticalAlignment: Text.AlignVCenter
                            text: "overview_key"
                            iconSize: 22
                            color: Appearance.colors.colOnLayer1
                        }
                        StyledToolTip {
                            text: "Overview"
                        }
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    spacing: 14

                    // Categories
                    ListView {
                        id: categoryList
                        // Rich result rows use the full card width; clearing the
                        // query restores the previous category and its app grid.
                        visible: !menuWindow.searching
                        Layout.preferredWidth: 144
                        Layout.fillHeight: true
                        clip: true
                        spacing: 2
                        boundsBehavior: Flickable.StopAtBounds
                        model: menuWindow.filterTabs

                        delegate: RippleButton {
                            id: tabBtn
                            required property var modelData
                            readonly property bool selected: menuWindow.searchQuery.trim().length === 0
                                && menuWindow.activeTab === modelData.id
                            readonly property color contentColor: selected
                                ? Appearance.colors.colOnSecondaryContainer
                                : Appearance.colors.colOnLayer1

                            width: categoryList.width
                            height: 34
                            buttonRadius: Appearance.rounding.full
                            colBackground: selected ? Appearance.colors.colSecondaryContainer : "transparent"
                            colBackgroundHover: selected
                                ? Appearance.colors.colSecondaryContainerHover
                                : Appearance.colors.colLayer1Hover

                            onClicked: {
                                menuWindow.activeTab = modelData.id;
                                menuWindow.clearSearch();
                                menuWindow.selectedIndex = -1;
                                appGrid.contentY = 0;
                            }

                            contentItem: RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 12
                                anchors.rightMargin: 12
                                spacing: 10
                                MaterialSymbol {
                                    text: tabBtn.modelData.icon
                                    iconSize: 18
                                    fill: tabBtn.selected ? 1 : 0
                                    color: tabBtn.contentColor
                                }
                                StyledText {
                                    Layout.fillWidth: true
                                    text: tabBtn.modelData.label
                                    elide: Text.ElideRight
                                    font.pixelSize: Appearance.font.pixelSize.smallie
                                    font.weight: tabBtn.selected ? Font.DemiBold : Font.Normal
                                    color: tabBtn.contentColor
                                }
                            }
                        }
                    }

                    // Apps
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        radius: Appearance.rounding.normal
                        color: Appearance.colors.colLayer1

                        RowLayout {
                            id: gridHeader
                            anchors {
                                top: parent.top
                                left: parent.left
                                right: parent.right
                                topMargin: 12
                                leftMargin: 18
                                rightMargin: 18
                            }
                            spacing: 8

                            StyledText {
                                text: menuWindow.searchQuery.trim().length > 0
                                    ? "Results"
                                    : (menuWindow.filterTabs.find(t => t.id === menuWindow.activeTab)?.label ?? "All")
                                font.pixelSize: Appearance.font.pixelSize.normal
                                font.weight: Font.DemiBold
                                color: Appearance.colors.colOnLayer0
                            }
                            StyledText {
                                text: menuWindow.searching ? menuWindow.results.length : menuWindow.filteredApps.length
                                font.pixelSize: Appearance.font.pixelSize.smallie
                                color: Appearance.colors.colSubtext
                            }
                            Item { Layout.fillWidth: true }
                            StyledText {
                                visible: !menuWindow.searching || menuWindow.defaultCommandNeedsSelection
                                text: menuWindow.searching ? Translation.tr("Select a command to run it") : "Right-click to pin"
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: Appearance.colors.colSubtext
                            }
                        }

                        // The overview owns search ranking/providers. Use its same delegate
                        // so previews, privacy blur, verbs and secondary actions stay in sync.
                        ListView {
                            id: resultList
                            objectName: "launcherResults"
                            visible: menuWindow.searching
                            anchors.fill: appGrid
                            clip: true
                            spacing: 2
                            boundsBehavior: Flickable.StopAtBounds
                            model: menuWindow.results
                            currentIndex: menuWindow.resultIndex
                            ScrollBar.vertical: StyledScrollBar {}
                            delegate: Overview.SearchItem {
                                required property var modelData
                                required property int index
                                width: ListView.view.width
                                entry: modelData
                                query: menuWindow.highlightQuery
                                keyboardHighlighted: index === menuWindow.resultIndex
                                showUrlFavicons: false
                                activateEntry: row => menuWindow.runResult(row, true)
                                altAction: () => {
                                    if (modelData.id) TaskbarApps.togglePin(modelData.id);
                                }
                            }
                        }

                        GridView {
                            id: appGrid
                            objectName: "launcherAppGrid"
                            visible: !menuWindow.searching
                            anchors {
                                top: gridHeader.bottom
                                left: parent.left
                                right: parent.right
                                bottom: parent.bottom
                                topMargin: 8
                                leftMargin: 8
                                rightMargin: 8
                                bottomMargin: 8
                            }
                            clip: true
                            readonly property int columns: 5
                            cellWidth: Math.floor(width / columns)
                            cellHeight: 108
                            boundsBehavior: Flickable.StopAtBounds
                            model: menuWindow.filteredApps

                            ScrollBar.vertical: StyledScrollBar {}

                            delegate: Item {
                                id: tileWrapper
                                required property var modelData
                                required property int index
                                width: appGrid.cellWidth
                                height: appGrid.cellHeight

                                readonly property string iconFileUrl: menuWindow.resolveIconUrl(modelData)
                                readonly property string iconFallbackName: {
                                    const raw = String(modelData?.icon ?? "").trim();
                                    if (raw.length > 0 && !raw.startsWith("/") && !raw.startsWith("file://"))
                                        return raw;
                                    const g = AppSearch.guessIcon(modelData?.id ?? "");
                                    return (g && g !== "image-missing") ? g : "";
                                }
                                readonly property bool pinned: TaskbarApps.isPinned(modelData?.id ?? "")
                                readonly property bool running: menuWindow.isRunning(modelData)
                                readonly property bool selected: index === menuWindow.selectedIndex

                                RippleButton {
                                    id: appTile
                                    anchors.fill: parent
                                    anchors.margins: 2
                                    buttonRadius: Appearance.rounding.normal
                                    colBackground: tileWrapper.selected ? Appearance.colors.colSecondaryContainer : "transparent"
                                    colBackgroundHover: tileWrapper.selected
                                        ? Appearance.colors.colSecondaryContainerHover
                                        : Appearance.colors.colLayer2Hover

                                    onClicked: menuWindow.launchEntry(tileWrapper.modelData)
                                    altAction: () => {
                                        if (tileWrapper.modelData?.id) {
                                            TaskbarApps.togglePin(tileWrapper.modelData.id);
                                        }
                                    }

                                    contentItem: Item {
                                        anchors.fill: parent

                                        Item {
                                            id: tileIcon
                                            anchors {
                                                top: parent.top
                                                topMargin: 10
                                                horizontalCenter: parent.horizontalCenter
                                            }
                                            width: 48
                                            height: 48
                                            scale: appTile.down ? 0.92 : appTile.hovered ? 1.06 : 1
                                            Behavior on scale {
                                                animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                                            }

                                            Image {
                                                id: tileIconImg
                                                anchors.fill: parent
                                                visible: status === Image.Ready
                                                source: tileWrapper.iconFileUrl
                                                // Loaded a bit larger, to stay sharp when hovered
                                                sourceSize: Qt.size(
                                                    Math.round(64 * Math.max(1, Screen.devicePixelRatio)),
                                                    Math.round(64 * Math.max(1, Screen.devicePixelRatio))
                                                )
                                                fillMode: Image.PreserveAspectFit
                                                smooth: true
                                                mipmap: true
                                                asynchronous: true
                                            }

                                            Loader {
                                                anchors.fill: parent
                                                active: tileWrapper.iconFileUrl.length === 0 || tileIconImg.status === Image.Error
                                                sourceComponent: Kirigami.Icon {
                                                    source: tileWrapper.iconFallbackName
                                                    fallback: "application-x-executable"
                                                    implicitWidth: 48
                                                    implicitHeight: 48
                                                    roundToIconSize: false
                                                    isMask: false
                                                }
                                            }
                                        }

                                        // Running indicator
                                        Rectangle {
                                            visible: tileWrapper.running
                                            anchors {
                                                horizontalCenter: parent.horizontalCenter
                                                top: tileIcon.bottom
                                                topMargin: 3
                                            }
                                            width: 12
                                            height: 3
                                            radius: Appearance.rounding.full
                                            color: Appearance.colors.colPrimary
                                        }

                                        // Pinned indicator
                                        MaterialSymbol {
                                            visible: tileWrapper.pinned
                                            anchors {
                                                top: parent.top
                                                right: parent.right
                                                topMargin: 6
                                                rightMargin: 8
                                            }
                                            text: "keep"
                                            fill: 1
                                            iconSize: 14
                                            color: Appearance.colors.colPrimary
                                        }

                                        StyledText {
                                            anchors {
                                                top: tileIcon.bottom
                                                left: parent.left
                                                right: parent.right
                                                topMargin: 9
                                                leftMargin: 6
                                                rightMargin: 6
                                            }
                                            horizontalAlignment: Text.AlignHCenter
                                            text: String(tileWrapper.modelData?.name ?? "")
                                            font.pixelSize: Appearance.font.pixelSize.smaller
                                            color: tileWrapper.selected
                                                ? Appearance.colors.colOnSecondaryContainer
                                                : Appearance.colors.colOnLayer0
                                            maximumLineCount: 2
                                            lineHeight: 0.95
                                            wrapMode: Text.Wrap
                                            elide: Text.ElideRight
                                        }
                                    }
                                }
                            }
                        }

                        // Empty state
                        ColumnLayout {
                            anchors.centerIn: parent
                            visible: menuWindow.searching ? menuWindow.results.length === 0 : menuWindow.filteredApps.length === 0
                            spacing: 8

                            MaterialSymbol {
                                Layout.alignment: Qt.AlignHCenter
                                text: menuWindow.searchQuery.trim().length > 0 ? "search_off" : "apps"
                                iconSize: 40
                                color: Appearance.colors.colSubtext
                            }
                            StyledText {
                                Layout.alignment: Qt.AlignHCenter
                                text: {
                                    if (menuWindow.searchQuery.trim().length > 0)
                                        return Translation.tr("No results");
                                    if (menuWindow.activeTab === "favorites")
                                        return "No favorites yet. Right-click any app to pin it.";
                                    if (menuWindow.activeTab === "recent")
                                        return "No recent or running apps yet";
                                    return "No apps in this category";
                                }
                                font.pixelSize: Appearance.font.pixelSize.small
                                color: Appearance.colors.colSubtext
                            }
                        }
                    }
                }
            }
        }
    }
}
