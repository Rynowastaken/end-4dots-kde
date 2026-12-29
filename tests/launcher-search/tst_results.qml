import QtQuick
import QtTest
import Quickshell
import qs.services

TestCase {
    name: "LauncherResults"
    function init() { LauncherSearch.query = "" }
    function results(query) { LauncherSearch.query = query; return LauncherSearch.results }
    function first(query, kind) {
        const items = results(query)
        verify(items.length > 0)
        compare(items[0].resultKind, kind)
        return items[0]
    }

    function test_blank() { compare(results("").length, 0) }
    function test_application_and_secondary() {
        const row = first(">Demo", "app")
        compare(row.id, "demo.desktop")
        compare(row.actions.length, 1)
        compare(row.actions[0].name, "New window")
        const before = AppSearch.launches
        row.execute()
        compare(AppSearch.launches, before + 1)
        const beforeSecondary = AppSearch.secondary
        row.actions[0].execute()
        compare(AppSearch.secondary, beforeSecondary + 1)
    }
    function test_explicit_command_keeps_snapshot() {
        const row = first("$echo fixture", "command")
        // Closing the menu clears the query before activation on some surfaces.
        LauncherSearch.query = ""
        row.execute()
        compare(Quickshell.lastCommand[Quickshell.lastCommand.length - 1], "echo fixture")
    }
    function test_emoji_keeps_selection() {
        const row = first(":star", "emoji")
        LauncherSearch.query = ""
        row.execute()
        compare(Quickshell.clipboardText, "★")
    }
    function test_clipboard_actions_and_work_safety() {
        const rows = results(";")
        compare(rows.length, 2)
        compare(rows[1].resultKind, "clipboard")
        compare(rows[1].blurImage, true)
        rows[0].execute()
        compare(Cliphist.copied, "11\thttps://private.invalid")
        const del = rows[1].actions.find(a => a.name === "Delete")
        verify(!!del)
        del.execute()
        compare(Cliphist.deleted, "12\tPNG image")
        compare(results(";none").length, 0)
    }
    function test_action_arguments_snapshot() {
        const row = first("/todo bring notebook", "action")
        LauncherSearch.query = ""
        row.execute()
        compare(Todo.added, "bring notebook")
    }
    function test_math_job_is_bound_to_query() {
        compare(first("=2 * 3", "math").ready, false)
        tryVerify(() => LauncherSearch.activeMathJob !== null)
        const oldJob = LauncherSearch.activeMathJob
        compare(oldJob.command[0], "qalc")
        compare(oldJob.command[oldJob.command.length - 1], "2 * 3")
        oldJob.stdout.text = "6"
        oldJob.stdout.streamFinished()
        const row = LauncherSearch.results[0]
        compare(row.name, "6")
        compare(row.ready, true)
        LauncherSearch.query = "=9 + 2"
        compare(LauncherSearch.mathResult, "")
        // Simulate late stdout before the old QObject's deferred destruction.
        oldJob.stdout.text = "obsolete"
        oldJob.stdout.streamFinished()
        compare(LauncherSearch.mathResult, "")
        tryVerify(() => LauncherSearch.activeMathJob !== null)
        const nextJob = LauncherSearch.activeMathJob
        nextJob.stdout.text = "11"
        nextJob.stdout.streamFinished()
        compare(LauncherSearch.results[0].name, "11")
        row.execute()
        compare(Quickshell.clipboardText, "6")
        LauncherSearch.query = ""
        compare(LauncherSearch.activeMathJob, null)
    }
    function test_web_query_is_visible_without_opening_url() {
        const row = first("?two words", "web")
        compare(row.name, "two words")
    }
}
