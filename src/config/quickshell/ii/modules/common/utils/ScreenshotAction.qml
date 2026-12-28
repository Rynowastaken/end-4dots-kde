pragma ComponentBehavior: Bound
pragma Singleton
import qs.modules.common
import qs.modules.common.utils
import qs.modules.common.functions
import qs.modules.common.widgets
import qs.services
import QtQuick
import QtQuick.Controls
import Qt.labs.synchronizer
import Quickshell

Singleton {
    id: root

    enum Action {
        Copy,
        Edit,
        Search,
        CharRecognition,
        Record,
        RecordWithSound
    }

    property string imageSearchEngineBaseUrl: Config.options.search.imageSearch.imageSearchEngineBaseUrl
    property string fileUploadApiEndpoint: "https://uguu.se/upload"

    function getCommand(x, y, width, height, screenshotPath, action, saveDir = "", desktopBounds = null) {
        const srcEsc = StringUtils.shellSingleQuoteEscape(screenshotPath);
        const cleanup = `rm -f '${srcEsc}'`;
        const annotationCommand = `${Config.options.regionSelector.annotation.useSatty ? "satty" : "swappy"} -f -`;
        const uploadAndGetUrl = (filePath) => {
            return `curl -sF files[]=@'${StringUtils.shellSingleQuoteEscape(filePath)}' ${root.fileUploadApiEndpoint} | jq -r '.files[0].url'`;
        };
        // saveDir may contain ~/ — pass it to bash and let bash expand via ${var/#\~/$HOME}
        const rawSaveDir = saveDir;

        // When desktopBounds is provided (KDE full-desktop spectacle -f capture),
        // map logical desktop-relative coordinates onto the actual captured PNG dimensions.
        // This handles dual/multi-monitor offsets, negative origins, and uniform or mixed DPI scaling.
        const useDesktopMapping = Boolean(desktopBounds && Number(desktopBounds.width) > 0 && Number(desktopBounds.height) > 0);
        const rx = Math.round(x);
        const ry = Math.round(y);
        const rw = Math.max(1, Math.round(width));
        const rh = Math.max(1, Math.round(height));

        let cropSetup = "";
        let cropBase = "";
        if (useDesktopMapping) {
            const dw = Number(desktopBounds.width);
            const dh = Number(desktopBounds.height);
            cropSetup =
                `SRC_IMG='${srcEsc}'; ` +
                `read -r IMG_W IMG_H < <(magick identify -format '%w %h\n' "$SRC_IMG"); ` +
                `read -r CX CY CW CH < <(awk -v x='${x}' -v y='${y}' -v w='${width}' -v h='${height}' ` +
                `-v dw='${dw}' -v dh='${dh}' -v iw="$IMG_W" -v ih="$IMG_H" 'BEGIN { ` +
                `sx = iw / dw; sy = ih / dh; ` +
                `cx = int(x * sx + 0.5); cy = int(y * sy + 0.5); ` +
                `cw = int(w * sx + 0.5); ch = int(h * sy + 0.5); ` +
                `if (cx < 0) { cw += cx; cx = 0; } ` +
                `if (cy < 0) { ch += cy; cy = 0; } ` +
                `if (cx >= iw) cx = iw - 1; ` +
                `if (cy >= ih) cy = ih - 1; ` +
                `if (cw < 1) cw = 1; if (ch < 1) ch = 1; ` +
                `if (cx + cw > iw) cw = iw - cx; ` +
                `if (cy + ch > ih) ch = ih - cy; ` +
                `if (cw < 1) cw = 1; if (ch < 1) ch = 1; ` +
                `printf "%d %d %d %d\\n", cx, cy, cw, ch; }'); `;
            cropBase = `magick "$SRC_IMG" -crop "\${CW}x\${CH}+\${CX}+\${CY}" +repage`;
        } else {
            cropBase = `magick '${srcEsc}' -crop ${rw}x${rh}+${rx}+${ry} +repage`;
        }

        const cropToFile = (outPath) => `${cropBase} '${StringUtils.shellSingleQuoteEscape(outPath)}'`;

        switch (action) {
            case ScreenshotAction.Action.Copy: {
                // If savePath config is empty, fallback to a default failproof directory
                let targetSaveDir = rawSaveDir === "" ? "~/Pictures/Screenshots" : rawSaveDir;

                return [
                    "bash", "-c",
                    `set -euo pipefail; ` +
                    `${cropSetup}` +
                    `SAVE_DIR='${StringUtils.shellSingleQuoteEscape(targetSaveDir)}'; ` +
                    `SAVE_DIR="\${SAVE_DIR/#\\~/$HOME}"; ` +
                    `mkdir -p "$SAVE_DIR" && ` +
                    `saveFile="$SAVE_DIR/screenshot-$(date +%Y-%m-%d_%H.%M.%S).png" && ` +
                    `${cropBase} "$saveFile" && ` +
                    `wl-copy -t image/png < "$saveFile"; ` +
                    `${cleanup}`
                ];
            }

            case ScreenshotAction.Action.Edit:
                return ["bash", "-c",
                    `set -euo pipefail; ${cropSetup}TMPF=$(mktemp /tmp/qs-snip-XXXXXX.png); ` +
                    `${cropBase} "$TMPF" && ` +
                    `${annotationCommand} < "$TMPF"; ` +
                    `rm -f "$TMPF"; ${cleanup}`
                ];

            case ScreenshotAction.Action.Search: {
                const tmpFile = "/tmp/qs-snip-search.png";
                return ["bash", "-c",
                    `set -euo pipefail; ${cropSetup}` +
                    `${cropToFile(tmpFile)} && ` +
                    `xdg-open "${root.imageSearchEngineBaseUrl}$(${uploadAndGetUrl(tmpFile)})"; ` +
                    `rm -f '${tmpFile}'; ${cleanup}`
                ];
            }

            case ScreenshotAction.Action.CharRecognition:
                return ["bash", "-c",
                    `set -euo pipefail; ${cropSetup}TMPF=$(mktemp /tmp/qs-snip-XXXXXX.png); ` +
                    `${cropBase} "$TMPF" && ` +
                    `tesseract "$TMPF" stdout -l $(tesseract --list-langs | awk 'NR>1{print $1}' | tr '\\n' '+' | sed 's/\\+$/\\n/') | wl-copy; ` +
                    `rm -f "$TMPF"; ${cleanup}`
                ];

            case ScreenshotAction.Action.Record:
                if (!HyprlandData.isHyprland) {
                    return ["bash", "-c", `${cleanup}; '${StringUtils.shellSingleQuoteEscape(Directories.recordScriptPath)}'`];
                }
                return ["bash", "-c", `${Directories.recordScriptPath} --region '${rx},${ry} ${rw}x${rh}'`];

            case ScreenshotAction.Action.RecordWithSound:
                if (!HyprlandData.isHyprland) {
                    return ["bash", "-c", `${cleanup}; '${StringUtils.shellSingleQuoteEscape(Directories.recordScriptPath)}' --sound`];
                }
                return ["bash", "-c", `${Directories.recordScriptPath} --region '${rx},${ry} ${rw}x${rh}' --sound`];

            default:
                console.warn("[Region Selector] Unknown snip action, skipping snip.");
                return;
        }
    }
}