import QtQuick
import Quickshell
import Quickshell.Io
import qs.modules.common
import qs.modules.common.functions
import qs.services

Process {
    id: screenshotProc
    running: true
    property string screenshotDir: Directories.screenshotTemp
    property ShellScreen screen: null
    property string screenshotPath: screen
        ? `${screenshotDir}/image-${screen.name}.png`
        : `${screenshotDir}/desktop.png`
    command: {
        const dirEsc = StringUtils.shellSingleQuoteEscape(screenshotDir);
        const pathEsc = StringUtils.shellSingleQuoteEscape(screenshotPath);
        if (HyprlandData.isHyprland) {
            const outputArg = screen ? `-o '${StringUtils.shellSingleQuoteEscape(screen.name)}' ` : "";
            return ["bash", "-c", `mkdir -p '${dirEsc}' && grim ${outputArg}'${pathEsc}'`];
        }
        return ["bash", "-c", `mkdir -p '${dirEsc}' && spectacle -b -n -f -o '${pathEsc}'`];
    }
}