pragma Singleton

import qs.modules.common
import qs.modules.common.models
import qs.modules.common.functions
import QtQuick
import Qt.labs.folderlistmodel
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland

Singleton {
    id: root

    property string query: ""

    function ensurePrefix(prefix) {
        const p = Config.options.search.prefix;
        const current = [p.action, p.app, p.clipboard, p.emojis, p.math, p.shellCommand, p.webSearch]
            .filter(value => value && root.query.startsWith(value))
            .sort((a, b) => b.length - a.length)[0] ?? "";
        root.query = prefix + root.query.slice(current.length);
    }

    // https://specifications.freedesktop.org/menu/latest/category-registry.html
    property list<string> mainRegisteredCategories: ["AudioVideo", "Development", "Education", "Game", "Graphics", "Network", "Office", "Science", "Settings", "System", "Utility"]
    property list<string> appCategories: DesktopEntries.applications.values.reduce((acc, entry) => {
        for (const category of entry.categories) {
            if (!acc.includes(category) && mainRegisteredCategories.includes(category)) {
                acc.push(category);
            }
        }
        return acc;
    }, []).sort()

    // Load user action scripts from ~/.config/illogical-impulse/actions/
    // Uses FolderListModel to auto-reload when scripts are added/removed
    property var userActionScripts: {
        const actions = [];
        for (let i = 0; i < userActionsFolder.count; i++) {
            const fileName = userActionsFolder.get(i, "fileName");
            const filePath = userActionsFolder.get(i, "filePath");
            if (fileName && filePath) {
                const actionName = fileName.replace(/\.[^/.]+$/, ""); // strip extension
                actions.push({
                    action: actionName,
                    execute: ((path) => (args) => {
                        Quickshell.execDetached([path, ...(args ? args.split(" ") : [])]);
                    })(FileUtils.trimFileProtocol(filePath.toString()))
                });
            }
        }
        return actions;
    }

    FolderListModel {
        id: userActionsFolder
        folder: Qt.resolvedUrl(Directories.userActions)
        showDirs: false
        showHidden: false
        sortField: FolderListModel.Name
    }

    property var searchActions: [
        {
            action: "accentcolor",
            execute: args => {
                Quickshell.execDetached([Directories.wallpaperSwitchScriptPath, "--noswitch", "--color", ...(args != '' ? [`${args}`] : [])]);
            }
        },
        {
            action: "dark",
            execute: () => {
                Quickshell.execDetached([Directories.wallpaperSwitchScriptPath, "--mode", "dark", "--noswitch"]);
            }
        },
        {
            action: "konachanwallpaper",
            execute: () => {
                Quickshell.execDetached([Quickshell.shellPath("scripts/colors/random/random_konachan_wall.sh")]);
            }
        },
        {
            action: "light",
            execute: () => {
                Quickshell.execDetached([Directories.wallpaperSwitchScriptPath, "--mode", "light", "--noswitch"]);
            }
        },
        {
            action: "superpaste",
            execute: args => {
                if (!/^(\d+)/.test(args.trim())) {
                    // Invalid if doesn't start with numbers
                    Quickshell.execDetached(["notify-send", Translation.tr("Superpaste"), Translation.tr("Usage: <tt>%1superpaste NUM_OF_ENTRIES[i]</tt>\nSupply <tt>i</tt> when you want images\nExamples:\n<tt>%1superpaste 4i</tt> for the last 4 images\n<tt>%1superpaste 7</tt> for the last 7 entries").arg(Config.options.search.prefix.action), "-a", "Shell"]);
                    return;
                }
                const syntaxMatch = /^(?:(\d+)(i)?)/.exec(args.trim());
                const count = syntaxMatch[1] ? parseInt(syntaxMatch[1]) : 1;
                const isImage = !!syntaxMatch[2];
                Cliphist.superpaste(count, isImage);
            }
        },
        {
            action: "todo",
            execute: args => {
                Todo.addTask(args);
            }
        },
        {
            action: "wallpaper",
            execute: () => {
                Hyprland.dispatch(`hl.dsp.global("quickshell:wallpaperSelectorToggle")`)
            }
        },
        {
            action: "wipeclipboard",
            execute: () => {
                Cliphist.wipe();
            }
        },
    ]

    // Combined built-in and user actions
    property var allActions: searchActions.concat(userActionScripts)

    property string mathResult: ""
    property bool clipboardWorkSafetyActive: {
        const enabled = Config.options.workSafety.enable.clipboard;
        const sensitiveNetwork = (StringUtils.stringListContainsSubstring(Network.networkName.toLowerCase(), Config.options.workSafety.triggerCondition.networkNameKeywords));
        return enabled && sensitiveNetwork;
    }

    function containsUnsafeLink(entry) {
        if (entry == undefined)
            return false;
        const unsafeKeywords = Config.options.workSafety.triggerCondition.linkKeywords;
        return StringUtils.stringListContainsSubstring(entry.toLowerCase(), unsafeKeywords);
    }

    // Both launchers share the calculator. Debounce input changes, not result
    // rendering, and never accept output for an expression that was replaced.
    readonly property string mathExpression: {
        const q = root.query;
        const p = Config.options.search.prefix;
        if (!q || (p.clipboard && q.startsWith(p.clipboard)) || (p.emojis && q.startsWith(p.emojis)))
            return "";
        if (p.math && q.startsWith(p.math))
            return q.slice(p.math.length).trim();
        return (p.showDefaultActionsWithoutPrefix || /^\d/.test(q)) ? q.trim() : "";
    }
    property Process activeMathJob: null
    onMathExpressionChanged: {
        nonAppResultsTimer.stop();
        if (root.activeMathJob) {
            const oldJob = root.activeMathJob;
            root.activeMathJob = null;
            oldJob.running = false;
            oldJob.destroy();
        }
        root.mathResult = "";
        if (root.mathExpression)
            nonAppResultsTimer.restart();
    }

    Timer {
        id: nonAppResultsTimer
        interval: Config.options.search.nonAppResultDelay
        onTriggered: {
            if (!root.mathExpression) return;
            root.activeMathJob = mathJobComponent.createObject(root, { expression: root.mathExpression });
            if (root.activeMathJob) root.activeMathJob.running = true;
        }
    }

    Component {
        id: mathJobComponent
        Process {
            id: job
            required property string expression
            command: ["qalc", "-t", "-m", "1000", "--", expression]
            stdout: StdioCollector {
                id: mathOutput
                onStreamFinished: {
                    if (root.activeMathJob === job && root.mathExpression === job.expression)
                        root.mathResult = mathOutput.text.trim();
                }
            }
        }
    }

    property list<var> results: {
        // Search results are handled here
        ////////////////// Skip? //////////////////
        // Delegates can briefly outlive their result model while a host closes or
        // another surface takes focus. Run exactly what the activated row showed.
        const queryText = root.query;
        const prefixes = Config.options.search.prefix;
        if (queryText == "")
            return [];

        ///////////// Special cases ///////////////
        if (prefixes.clipboard && queryText.startsWith(prefixes.clipboard)) {
            // Clipboard
            const searchString = StringUtils.cleanPrefix(queryText, Config.options.search.prefix.clipboard);
            return Cliphist.fuzzyQuery(searchString).map((entry, index, array) => {
                const mightBlurImage = Cliphist.entryIsImage(entry) && root.clipboardWorkSafetyActive;
                let shouldBlurImage = mightBlurImage;
                if (mightBlurImage) {
                    shouldBlurImage = shouldBlurImage && (root.containsUnsafeLink(array[index - 1]) || root.containsUnsafeLink(array[index + 1]));
                }
                const type = `#${entry.match(/^\s*(\S+)/)?.[1] || ""}`;
                return resultComp.createObject(null, {
                    resultKind: "clipboard",
                    rawValue: entry,
                    name: StringUtils.cleanCliphistEntry(entry),
                    verb: "",
                    type: type,
                    execute: () => {
                        Cliphist.copy(entry);
                    },
                    actions: [resultComp.createObject(null, {
                            name: Translation.tr("Copy"),
                            iconName: "content_copy",
                            iconType: LauncherSearchResult.IconType.Material,
                            execute: () => {
                                Cliphist.copy(entry);
                            }
                        }), resultComp.createObject(null, {
                            name: Translation.tr("Delete"),
                            iconName: "delete",
                            iconType: LauncherSearchResult.IconType.Material,
                            execute: () => {
                                Cliphist.deleteEntry(entry);
                            }
                        })],
                    blurImage: shouldBlurImage
                });
            }).filter(Boolean);
        } else if (prefixes.emojis && queryText.startsWith(prefixes.emojis)) {
            // Clipboard
            const searchString = StringUtils.cleanPrefix(queryText, Config.options.search.prefix.emojis);
            return Emojis.fuzzyQuery(searchString).map(entry => {
                const emoji = entry.match(/^\s*(\S+)/)?.[1] || "";
                return resultComp.createObject(null, {
                    resultKind: "emoji",
                    rawValue: entry,
                    name: entry.replace(/^\s*\S+\s+/, ""),
                    iconName: emoji,
                    iconType: LauncherSearchResult.IconType.Text,
                    verb: Translation.tr("Copy"),
                    type: Translation.tr("Emoji"),
                    execute: () => {
                        Quickshell.clipboardText = entry.match(/^\s*(\S+)/)?.[1];
                    }
                });
            }).filter(Boolean);
        }

        ////////////////// Init ///////////////////
        const calculatedValue = root.mathResult;
        const mathResultObject = resultComp.createObject(null, {
            resultKind: "math",
            ready: calculatedValue.length > 0,
            name: calculatedValue || "…",
            verb: calculatedValue ? Translation.tr("Copy") : "",
            type: Translation.tr("Math result"),
            fontType: LauncherSearchResult.FontType.Monospace,
            iconName: 'calculate',
            iconType: LauncherSearchResult.IconType.Material,
            execute: () => {
                if (calculatedValue) Quickshell.clipboardText = calculatedValue;
            }
        });
        const appResultObjects = AppSearch.fuzzyQuery(StringUtils.cleanPrefix(queryText, Config.options.search.prefix.app)).map(entry => {
            return resultComp.createObject(null, {
                resultKind: "app",
                type: Translation.tr("App"),
                id: entry.id,
                name: entry.name,
                iconName: entry.icon,
                iconType: LauncherSearchResult.IconType.System,
                verb: Translation.tr("Open"),
                execute: () => {
                    if (!entry.runInTerminal)
                        entry.execute();
                    else {
                        // Probably needs more proper escaping, but this will do for now
                        Quickshell.execDetached(["bash", '-c', `${Config.options.apps.terminal} -e '${StringUtils.shellSingleQuoteEscape(entry.command.join(' '))}'`]);
                    }
                },
                comment: entry.comment,
                runInTerminal: entry.runInTerminal,
                genericName: entry.genericName,
                keywords: entry.keywords,
                actions: entry.actions.map(action => {
                    return resultComp.createObject(null, {
                        name: action.name,
                        iconName: action.icon,
                        iconType: LauncherSearchResult.IconType.System,
                        execute: () => {
                            if (!action.runInTerminal)
                                action.execute();
                            else {
                                Quickshell.execDetached(["bash", '-c', `${Config.options.apps.terminal} -e '${StringUtils.shellSingleQuoteEscape(action.command.join(' '))}'`]);
                            }
                        }
                    });
                })
            });
        });
        const shellPrefix = Config.options.search.prefix.shellCommand;
        const shellInput = StringUtils.cleanPrefix(queryText, shellPrefix);
        const commandText = shellInput.startsWith("file://") ? shellInput.slice("file://".length) : shellInput;
        const commandResultObject = resultComp.createObject(null, {
            resultKind: "command",
            name: commandText,
            verb: Translation.tr("Run"),
            type: Translation.tr("Command"),
            fontType: LauncherSearchResult.FontType.Monospace,
            iconName: 'terminal',
            iconType: LauncherSearchResult.IconType.Material,
            execute: () => {
                if (!commandText.trim()) return;
                if (commandText.startsWith("sudo "))
                    Quickshell.execDetached(["bash", "-c", `${Config.options.apps.terminal} fish -C '${StringUtils.shellSingleQuoteEscape(commandText)}'`]);
                else
                    Quickshell.execDetached(["bash", "-c", commandText]);
            }
        });
        const webText = StringUtils.cleanPrefix(queryText, Config.options.search.prefix.webSearch);
        const webUrl = Config.options.search.engineBaseUrl + encodeURIComponent(
            [webText, ...Config.options.search.excludedSites.map(site => `-site:${site}`)].join(" "));
        const webSearchResultObject = resultComp.createObject(null, {
            resultKind: "web",
            name: webText,
            verb: Translation.tr("Search"),
            type: Translation.tr("Web search"),
            iconName: 'travel_explore',
            iconType: LauncherSearchResult.IconType.Material,
            execute: () => Qt.openUrlExternally(webUrl)
        });
        const launcherActionObjects = root.allActions.map(action => {
            const actionString = `${Config.options.search.prefix.action}${action.action}`;
            if (actionString.startsWith(queryText) || queryText.startsWith(actionString)) {
                return resultComp.createObject(null, {
                    name: queryText.startsWith(actionString) ? queryText : actionString,
                    verb: Translation.tr("Run"),
                    resultKind: "action",
                    type: Translation.tr("Action"),
                    iconName: 'settings_suggest',
                    iconType: LauncherSearchResult.IconType.Material,
                    execute: () => {
                        action.execute(queryText.split(" ").slice(1).join(" "));
                    }
                });
            }
            return null;
        }).filter(Boolean);

        //////// Prioritized by prefix /////////
        let result = [];
        const startsWithNumber = /^\d/.test(queryText);
        const startsWithMathPrefix = prefixes.math && queryText.startsWith(prefixes.math);
        const startsWithShellCommandPrefix = prefixes.shellCommand && queryText.startsWith(prefixes.shellCommand);
        const startsWithWebSearchPrefix = prefixes.webSearch && queryText.startsWith(prefixes.webSearch);
        if (startsWithNumber || startsWithMathPrefix) {
            result.push(mathResultObject);
        } else if (startsWithShellCommandPrefix) {
            result.push(commandResultObject);
        } else if (startsWithWebSearchPrefix) {
            result.push(webSearchResultObject);
        }

        //////////////// Apps //////////////////
        result = result.concat(appResultObjects);

        ////////// Launcher actions ////////////
        result = result.concat(launcherActionObjects);

        /// Math result, command, web search ///
        if (Config.options.search.prefix.showDefaultActionsWithoutPrefix) {
            if (!startsWithShellCommandPrefix)
                result.push(commandResultObject);
            if (!startsWithNumber && !startsWithMathPrefix && calculatedValue)
                result.push(mathResultObject);
            if (!startsWithWebSearchPrefix)
                result.push(webSearchResultObject);
        }

        return result;
    }

    Component {
        id: resultComp
        LauncherSearchResult {}
    }
}
