import QtQuick
import QtTest
import Quickshell
import qs
import qs.services
import qs.modules.ii.overview

// The delegate is the unmodified SearchItem used by both launcher surfaces.
// Only its theme controls, system providers and image loaders are substitutes.
Item {
    width: 600
    height: 180

    SearchItem {
        id: row
        x: 10; y: 10; width: 570; height: 110
        query: ""
        showUrlFavicons: false
        activateEntry: result => { result.execute() }
    }

    TestCase {
        name: "OverviewAndDockSearchRow"
        when: windowShown

        function init() {
            LauncherSearch.query = ""
            row.entry = null
            row.keyboardHighlighted = false
            GlobalStates.overviewOpen = false
            Cliphist.copied = ""
            Cliphist.deleted = ""
            Quickshell.clipboardText = ""
        }

        function test_enter_activates_visible_row() {
            LauncherSearch.query = ";"
            row.entry = LauncherSearch.results[0]
            row.forceActiveFocus()
            tryVerify(() => row.activeFocus)
            keyClick(Qt.Key_Return)
            compare(Cliphist.copied, "11\thttps://private.invalid")
            compare(GlobalStates.overviewOpen, false)
        }
        function test_shift_delete_is_clipboard_secondary_action() {
            LauncherSearch.query = ";"
            row.entry = LauncherSearch.results[1]
            row.forceActiveFocus()
            keyClick(Qt.Key_Delete, Qt.ShiftModifier)
            compare(Cliphist.deleted, "12\tPNG image")
            compare(Cliphist.copied, "")
        }
        function test_scoped_click_action() {
            LauncherSearch.query = ":star"
            row.entry = LauncherSearch.results[0]
            compare(row.bigText, "★")
            GlobalStates.overviewOpen = true
            mouseClick(row, 50, 30)
            // Dock's activation callback must not mutate the overview's open state.
            compare(GlobalStates.overviewOpen, true)
            compare(row.itemClickActionName, "Copy")
            compare(Quickshell.clipboardText, "★")
        }
        function test_guarded_clipboard_preview() {
            LauncherSearch.query = ";"
            row.entry = LauncherSearch.results[1]
            tryVerify(() => findChild(row, "preview") !== null)
            compare(findChild(row, "preview").blur, true)
            compare(row.blurImage, true)
        }
        function test_private_url_never_fetches_favicon() {
            LauncherSearch.query = ";"
            row.entry = LauncherSearch.results[0]
            row.showUrlFavicons = true
            compare(row.urls.length, 1)
            wait(0)
            verify(!findChild(row, "favicon"))
            row.showUrlFavicons = false
        }
    }
}
