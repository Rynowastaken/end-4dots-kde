#!/usr/bin/env bash
set -u

# Stop an active Spectacle recording if the D-Bus toggle is available
if command -v qdbus6 >/dev/null 2>&1; then
    if qdbus6 org.kde.Spectacle / org.kde.Spectacle.isRecording 2>/dev/null | grep -qi true; then
        notify-send "Recording Stopped" "Stopped" -a "Recorder" >/dev/null 2>&1 &
        qdbus6 org.kde.Spectacle / org.kde.Spectacle.StopRecording >/dev/null 2>&1 || true
        exit 0
    fi
fi

MODE="region"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --fullscreen|--screen)
            MODE="screen"
            shift
            ;;
        --window)
            MODE="window"
            shift
            ;;
        --region)
            # Spectacle -R r does not accept explicit coordinates; consume optional value if passed
            MODE="region"
            if [[ $# -ge 2 && "${2}" != --* ]]; then
                shift 2
            else
                shift
            fi
            ;;
        --sound)
            # Spectacle controls audio capture via its own recording settings
            shift
            ;;
        *)
            shift
            ;;
    esac
done

case "$MODE" in
    screen)
        nohup spectacle -R s >/dev/null 2>&1 &
        ;;
    window)
        nohup spectacle -R w >/dev/null 2>&1 &
        ;;
    *)
        nohup spectacle -R r >/dev/null 2>&1 &
        ;;
esac