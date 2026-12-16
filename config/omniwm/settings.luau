--!strict
-- OmniWM 0.9.5 settings (Omacosy migration from schema-3 settings.toml).
local theme = require("./theme")

local settings: OmniWMSettings = {
    general = {
        defaultLayoutType = "dwindle",
        animationsEnabled = true,
        hotkeysEnabled = true,
        ipcEnabled = true,
        preventSleepEnabled = false,
        updateChecksEnabled = false,
    },
    focus = {
        followsMouse = true,
        raiseOnMouseFocus = false,
        lockModifier = "off",
        moveMouseToFocusedWindow = false,
        followsWindowToMonitor = true,
        crossesMonitorAtEdge = true,
        moveCrossesMonitorAtEdge = true,
    },
    mouseWarp = {
        enabled = true,
        margin = 1,
        constrainToArrangement = false,
    },
    routing = {
        mode = "macOS",
    },
    -- Gapless, like the AeroSpace setup this replaces: no inner or outer
    -- space around windows. The bar still reserves its own strip below.
    gaps = {
        size = 0.0,
        fullscreenUsesOuterGaps = false,
        outer = {
            bottom = 0.0,
            left = 0.0,
            right = 0.0,
            top = 0.0,
        },
    },
    -- Normal windows are placed by the zones helper (quarter-half-quarter
    -- by default: center main spans slots 2-3 of 4, sides are quarter
    -- stacks). These tiling defaults only affect the brief tiled state
    -- before the helper floats a newly created window.
    dwindle = {
        defaultSplitRatio = 1.0,
        moveToRootStable = true,
        singleWindowFit = "fill",
        smartSplit = false,
        splitWidthMultiplier = 1.4,
        useGlobalGaps = true,
    },
    -- Niri stays available as the alternate layout; neutral defaults.
    niri = {
        visibleContainerCount = 2,
        infiniteLoop = false,
        centerFocusedColumn = "never",
        alwaysCenterSingleColumn = false,
        singleWindowFit = "fill",
        defaultContainerPrimarySpan = 0.5,
        containerPrimarySpanPresets = { 1.0 / 3.0, 0.5, 2.0 / 3.0 },
        resizeStepPercent = 5,
    },
    borders = {
        enabled = false,
        width = 0.0,
        color = theme.border,
    },
    overview = {
        zoom = 1.0,
        backdrop = {
            alpha = 1.0,
            blue = 0.08,
            green = 0.05,
            red = 0.05,
        },
        windowBorders = {
            hovered = {
                alpha = 1.0,
                blue = 1.0,
                green = 0.6,
                red = 0.4,
            },
            normal = {
                alpha = 0.5,
                blue = 0.35,
                green = 0.3,
                red = 0.3,
            },
            selected = {
                alpha = 1.0,
                blue = 0.4,
                green = 0.8,
                red = 0.3,
            },
        },
        matchFocusBorder = false,
    },
    workspaceBar = {
        enabled = false,
        backgroundOpacity = 0.1,
        deduplicateAppIcons = false,
        excludedBundleIDs = {},
        height = 24.0,
        hideEmptyWorkspaces = false,
        hideInNativeFullscreen = false,
        notchActiveZoneWidth = 180.0,
        notchMode = "moveBelowMenuBar",
        position = "overlappingMenuBar",
        reserveLayoutSpace = false,
        revealHoldMilliseconds = 200.0,
        revealModifier = "off",
        -- Zone-managed windows are all OmniWM floating windows; expose
        -- them in the workspace-bar projection so external consumers
        -- (omacosy-bar) see occupied workspaces and window titles.
        showFloatingWindows = true,
        showLabels = true,
        systemStatsButton = false,
        windowLevel = "popup",
        xOffset = 0.0,
        yOffset = 0.0,
    },
    statusBar = {
        showAppNames = false,
        showWorkspaceName = false,
        useWorkspaceId = false,
    },
    hiddenBar = {
        enabled = false,
        hiddenBundleIDs = {},
        rehideIntervalSeconds = 5.0,
    },
    clipboard = {
        historyEnabled = true,
        maxItemBytes = 8388608,
        maxItems = 200,
        maxTotalBytes = 67108864,
    },
    quakeTerminal = {
        animationDuration = 0.2,
        autoHide = false,
        backgroundBlurRadius = 0,
        backgroundEffect = "standardBlur",
        enabled = false,
        heightPercent = 50.0,
        monitorMode = "focusedWindow",
        opacity = 1.0,
        position = "center",
        widthPercent = 50.0,
    },
    gestures = {
        scrollEnabled = true,
        scrollSensitivity = 5.0,
        scrollModifierKey = "optionShift",
        fingerCount = 4,
        invertDirection = true,
        trackpadScrollStyle = "snap",
        workspaceSwipeEnabled = false,
        workspaceSwipeFingerCount = 4,
        workspaceSwipeAxis = "horizontal",
    },
    appRules = {
        {
            bundleId = "com.openai.codex",
            id = "6A31F08A-4051-4354-B439-42F4C71894A3",
            minHeight = 600.0,
            minWidth = 800.0,
        },
        {
            bundleId = "com.eltima.cmd1.pro.mas",
            id = "4BA546DA-2875-4BEF-B13F-1539E833B1A0",
            minHeight = 550.0,
            minWidth = 950.0,
        },
        {
            bundleId = "com.google.Chrome",
            id = "486CEFA6-69AA-4A3C-AF27-BCD38F4F138B",
            minHeight = 375.0,
            minWidth = 500.0,
        },
        {
            bundleId = "dev.zed.Zed",
            id = "979F05F4-FFA2-4EDD-B23F-08A9944C759F",
            minHeight = 240.0,
            minWidth = 360.0,
        },
        {
            bundleId = "com.apple.Safari",
            id = "81426D13-C1A5-475E-AFBC-00BBA05042D0",
            minHeight = 220.0,
            minWidth = 574.0,
        },
        {
            bundleId = "app.zen-browser.zen",
            id = "1CF39647-F30D-4E76-9686-79B551F1B094",
            minHeight = 495.0,
            minWidth = 500.0,
        },
        {
            bundleId = "org.mozilla.firefox",
            id = "005C00D3-F665-47F8-BDAE-D80790E9E46B",
            minHeight = 120.0,
            minWidth = 500.0,
        },
        {
            bundleId = "company.thebrowser.dia",
            id = "C21156B1-0224-4998-97E3-8F4FA65B9F3B",
            minHeight = 420.0,
            minWidth = 500.0,
        },
        {
            bundleId = "com.spotify.client",
            id = "2DE9390B-0DB4-4D0C-9ABA-06F76F1D4EA9",
            minHeight = 600.0,
            minWidth = 800.0,
        },
        {
            bundleId = "com.hnc.Discord",
            id = "AF752D95-8497-4844-BE20-4C93E73BAEF2",
            minHeight = 500.0,
            minWidth = 800.0,
        },
        {
            bundleId = "com.mitchellh.ghostty",
            id = "7876C9EF-437E-4D4F-9C27-B1B02F4AABCE",
            minHeight = 48.0,
            minWidth = 90.0,
        },
        {
            bundleId = "com.microsoft.Outlook",
            id = "8ECAB78B-BCDD-4245-BC25-1609A49B1C86",
            minHeight = 650.0,
            minWidth = 930.0,
        },
        {
            bundleId = "com.apple.MobileSMS",
            id = "552FB77D-BF0E-4737-90A6-B5BC6986C579",
            minHeight = 320.0,
            minWidth = 660.0,
        },
        {
            bundleId = "com.colliderli.iina",
            id = "51D24E9A-3C6B-4B5E-9C4E-0D7A4E7B6A11",
            layout = "float",
        },
        {
            bundleId = "com.blizzard.worldofwarcraft",
            id = "8F1D5C2B-7E3A-4D0C-A6B9-2F4E8C1D9A72",
            layout = "float",
        },
    },
    hotkeys = {
        {
            binding = "Control+Option+Command+B",
            id = "workspaceBackAndForth",
        },
        {
            binding = "Control+Option+Command+Left Arrow",
            id = "focus.left",
        },
        {
            binding = "Control+Option+Command+Down Arrow",
            id = "focus.down",
        },
        {
            binding = "Control+Option+Command+Up Arrow",
            id = "focus.up",
        },
        {
            binding = "Control+Option+Command+Right Arrow",
            id = "focus.right",
        },
        {
            binding = "Option+Tab",
            id = "focusPrevious",
        },
        {
            binding = "Control+Option+Shift+Page Up",
            id = "moveColumnToWorkspaceUp",
        },
        {
            binding = "Control+Option+Shift+Page Down",
            id = "moveColumnToWorkspaceDown",
        },
        {
            binding = "Control+Option+Shift+Left Arrow",
            id = "move.left",
        },
        {
            binding = "Control+Option+Shift+Down Arrow",
            id = "move.down",
        },
        {
            binding = "Control+Option+Shift+Up Arrow",
            id = "move.up",
        },
        {
            binding = "Control+Option+Shift+Right Arrow",
            id = "move.right",
        },
        {
            binding = "Control+Option+Tab",
            id = "focusMonitorNext",
        },
        {
            binding = "Control+Option+Shift+Tab",
            id = "focusMonitorPrevious",
        },
        {
            binding = "Control+Command+Grave",
            id = "focusMonitorLast",
        },
        {
            binding = "Control+Option+Command+F",
            id = "toggleFullscreen",
        },
        {
            binding = "Control+Option+Command+N",
            id = "toggleNativeFullscreen",
        },
        {
            binding = "Hyper+Left Arrow",
            id = "moveColumn.left",
        },
        {
            binding = "Hyper+Right Arrow",
            id = "moveColumn.right",
        },
        {
            binding = "Hyper+Up Arrow",
            id = "moveColumn.up",
        },
        {
            binding = "Hyper+Down Arrow",
            id = "moveColumn.down",
        },
        {
            binding = "Control+Option+Home",
            id = "moveColumnToFirst",
        },
        {
            binding = "Control+Option+End",
            id = "moveColumnToLast",
        },
        {
            binding = "Option+T",
            id = "toggleColumnTabbed",
        },
        {
            binding = "Option+Home",
            id = "focusColumnFirst",
        },
        {
            binding = "Option+End",
            id = "focusColumnLast",
        },
        {
            binding = "Control+Option+1",
            id = "focusColumn.0",
        },
        {
            binding = "Control+Option+2",
            id = "focusColumn.1",
        },
        {
            binding = "Control+Option+3",
            id = "focusColumn.2",
        },
        {
            binding = "Control+Option+4",
            id = "focusColumn.3",
        },
        {
            binding = "Control+Option+5",
            id = "focusColumn.4",
        },
        {
            binding = "Control+Option+6",
            id = "focusColumn.5",
        },
        {
            binding = "Control+Option+7",
            id = "focusColumn.6",
        },
        {
            binding = "Control+Option+8",
            id = "focusColumn.7",
        },
        {
            binding = "Control+Option+9",
            id = "focusColumn.8",
        },
        {
            binding = "Option+Period",
            id = "cycleSizeForward",
        },
        {
            binding = "Option+Comma",
            id = "cycleSizeBackward",
        },
        {
            binding = "Option+Shift+F",
            id = "toggleContainerFullPrimarySpan",
        },
        {
            binding = "Control+Option+F",
            id = "expandContainerToAvailablePrimarySpan",
        },
        {
            binding = "Control+Option+R",
            id = "resetWindowSecondarySpan",
        },
        {
            binding = "Option+Minus",
            id = "resizeContainerPrimarySpan.shrink",
        },
        {
            binding = "Option+Equal",
            id = "resizeContainerPrimarySpan.grow",
        },
        {
            binding = "Option+Shift+Minus",
            id = "resizeWindowSecondarySpan.shrink",
        },
        {
            binding = "Option+Shift+Equal",
            id = "resizeWindowSecondarySpan.grow",
        },
        {
            binding = "Option+Shift+B",
            id = "balanceSizes",
        },
        {
            binding = "Control+Option+Command+J",
            id = "toggleSplit",
        },
        {
            binding = "Control+Option+Command+Equal",
            id = "resizeFocusedWindow.grow",
        },
        {
            binding = "Control+Option+Command+Minus",
            id = "resizeFocusedWindow.shrink",
        },
        {
            binding = "Control+Option+Command+S",
            id = "raiseAllFloatingWindows",
        },
        {
            binding = "Control+Option+Command+T",
            id = "toggleFocusedWindowFloating",
        },
        {
            binding = "Control+Option+M",
            id = "openMenuAnywhere",
        },
        {
            binding = "Option+Grave",
            id = "toggleQuakeTerminal",
        },
        {
            binding = "Option+Shift+L",
            id = "toggleWorkspaceLayout",
        },
    },
    workspaces = {
        {
            id = "006FFC60-64D0-466B-80B2-7A57332DCA5C",
            name = "1",
            layoutType = "dwindle",
            monitorAssignment = {
                type = "main",
            },
        },
        {
            id = "6198A7C7-C06F-4F13-850E-6E0010A5621A",
            name = "2",
            layoutType = "dwindle",
            monitorAssignment = {
                type = "main",
            },
        },
        {
            id = "B4FE4043-697F-451E-9D48-9D9A37AE638D",
            name = "3",
            layoutType = "dwindle",
            monitorAssignment = {
                type = "main",
            },
        },
        {
            id = "18ED2DE7-D1CC-4836-B1BB-DDA49323B376",
            name = "4",
            layoutType = "dwindle",
            monitorAssignment = {
                type = "main",
            },
        },
        {
            id = "3606B0AD-A1BB-4310-B54A-F8E21F1A0611",
            name = "5",
            layoutType = "dwindle",
            monitorAssignment = {
                type = "main",
            },
        },
        {
            id = "EF1B936E-B031-4202-AA71-DAEA9FC7D3FA",
            name = "6",
            layoutType = "dwindle",
            monitorAssignment = {
                type = "main",
            },
        },
        {
            id = "5ECFAED7-6DCE-4078-A5D2-B577BA7AAF50",
            name = "7",
            layoutType = "dwindle",
            monitorAssignment = {
                type = "main",
            },
        },
        {
            id = "82A5188E-26C5-4BC3-8D75-305B022FB3B7",
            name = "8",
            layoutType = "dwindle",
            monitorAssignment = {
                type = "main",
            },
        },
        {
            id = "1AE98F21-6826-421B-B567-6ABABE1066BA",
            name = "9",
            layoutType = "dwindle",
            monitorAssignment = {
                type = "main",
            },
        },
        {
            id = "0D8B61DE-0194-4741-9125-3A24DFCB726E",
            name = "11",
            -- both displays start at slot 1 (AeroSpace's per-monitor numbering)
            displayName = "1",
            layoutType = "dwindle",
            monitorAssignment = {
                type = "secondary",
            },
        },
        {
            id = "BC08C1CF-6D87-4904-9079-1495631F96C8",
            name = "12",
            layoutType = "dwindle",
            monitorAssignment = {
                type = "secondary",
            },
        },
        {
            id = "B0DF8309-EA62-4D0A-92F0-DA111723D023",
            name = "13",
            layoutType = "dwindle",
            monitorAssignment = {
                type = "secondary",
            },
        },
        {
            id = "5810E59D-5A68-43AC-9050-AD14721738E8",
            name = "14",
            layoutType = "dwindle",
            monitorAssignment = {
                type = "secondary",
            },
        },
        {
            id = "2ED6CC8F-48FA-4528-8B28-AC5CFD1F3325",
            name = "15",
            layoutType = "dwindle",
            monitorAssignment = {
                type = "secondary",
            },
        },
        {
            id = "7D8676BF-59CA-4639-9012-F4C3A975A790",
            name = "16",
            layoutType = "dwindle",
            monitorAssignment = {
                type = "secondary",
            },
        },
        {
            id = "F4F1600F-3B32-4D33-8FC7-0015F92D651F",
            name = "17",
            layoutType = "dwindle",
            monitorAssignment = {
                type = "secondary",
            },
        },
        {
            id = "549FA193-3198-44A8-8515-34C10F2F04ED",
            name = "18",
            layoutType = "dwindle",
            monitorAssignment = {
                type = "secondary",
            },
        },
        {
            id = "0894B020-A5C1-4ECA-8994-740A13E7CEDC",
            name = "19",
            layoutType = "dwindle",
            monitorAssignment = {
                type = "secondary",
            },
        },
    },
    monitorGapOverrides = {
        {
            id = "4A1C9E2B-65D3-4E0A-9F18-7C2B5D9A0E31",
            monitorName = "C49RG9x",
            monitorDisplayUUID = "C6B49490-8294-435A-BD25-9F684057034B",
            innerGap = 0.0,
            outerGapBottom = 0.0,
            outerGapLeft = 0.0,
            outerGapRight = 0.0,
            outerGapTop = 34.0,
            fullscreenUsesOuterGaps = false,
        },
        {
            id = "9E5D74C6-1B0A-4D2E-B7C3-0F8A6E2D4B58",
            monitorName = "Built-in Retina Display",
            monitorDisplayUUID = "37D8832A-2D66-02CA-B9F7-8F30A301B230",
            innerGap = 0.0,
            outerGapBottom = 0.0,
            outerGapLeft = 0.0,
            outerGapRight = 0.0,
            outerGapTop = 2.0,
            fullscreenUsesOuterGaps = false,
        },
    },
}

return settings
