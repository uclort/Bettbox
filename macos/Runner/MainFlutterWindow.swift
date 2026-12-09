import Cocoa
import FlutterMacOS
import window_manager
import LaunchAtLogin
import window_ext

class MainFlutterWindow: NSWindow {
    private var appMethodChannel: FlutterMethodChannel?
    private var systemDidWakeObserver: NSObjectProtocol?
    private var appearanceObservation: NSKeyValueObservation?

    override func awakeFromNib() {
        let flutterViewController = FlutterViewController()
        let windowFrame = self.frame
        self.contentViewController = flutterViewController
        self.setFrame(windowFrame, display: true)

        setupTitlebar()

        FlutterMethodChannel(
            name: "launch_at_startup", binaryMessenger: flutterViewController.engine.binaryMessenger
        )
        .setMethodCallHandler { (_ call: FlutterMethodCall, result: @escaping FlutterResult) in
            switch call.method {
            case "launchAtStartupIsEnabled":
                result(MacLaunchAtLogin.isEnabled)
            case "launchAtStartupSetEnabled":
                if let arguments = call.arguments as? [String: Any],
                   let enabled = arguments["setEnabledValue"] as? Bool {
                    MacLaunchAtLogin.setEnabled(enabled)
                }
                result(nil)
            default:
                result(FlutterMethodNotImplemented)
            }
        }
        MacLaunchAtLogin.removeLegacyAgentIfNeeded()

        setupAppMethodChannel(flutterViewController: flutterViewController)
        setupSystemWakeNotification()

        observeAppearance(flutterViewController.engine)

        RegisterGeneratedPlugins(registry: flutterViewController)

        if isNetworkPanel {
            NSApp.setActivationPolicy(.regular)
            _ = setDockIcon(named: "network_monitor_icon")
        }

        super.awakeFromNib()
    }

    deinit {
        if let observer = systemDidWakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    private func observeAppearance(_ engine: FlutterEngine) {
        let channel = FlutterBasicMessageChannel(
            name: "flutter/settings", binaryMessenger: engine.binaryMessenger,
            codec: FlutterJSONMessageCodec.sharedInstance()
        )
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak engine] app, _ in
            if let engine {
                DistributedNotificationCenter.default().removeObserver(
                    engine,
                    name: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
                    object: nil
                )
            }
            let isDark = app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let hourFormat =
                DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? ""
            DispatchQueue.main.async {
                channel.sendMessage([
                    "platformBrightness": isDark ? "dark" : "light",
                    "textScaleFactor": 1.0,
                    "alwaysUse24HourFormat": !hourFormat.contains("a"),
                ])
            }
        }
    }

    private func setupTitlebar() {
        self.titleVisibility = .hidden
        self.titlebarAppearsTransparent = true
        self.styleMask.insert(.fullSizeContentView)

        let toolbar = NSToolbar(identifier: "MainAppToolbar")
        self.toolbar = toolbar
        if #available(macOS 11.0, *) {
            self.toolbarStyle = .unifiedCompact
            self.titlebarSeparatorStyle = .none
        }
    }

    override public func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        super.order(place, relativeTo: otherWin)
        if isNetworkPanel {
            return
        }
        // BETTBOX-CUSTOM: xib 启动就会显示窗口；先藏起首次显示，Dart 才能按静默启动决定打开或留在后台。
        hiddenWindowAtLaunch()
        DispatchQueue.main.async {
            // BETTBOX-CUSTOM: 等窗口排序完成后，以最终状态同步 Dock。
            DockIconVisibility.synchronize()
        }
    }

    private var isNetworkPanel: Bool {
        CommandLine.arguments.contains("--network-panel")
    }

    private func setupAppMethodChannel(flutterViewController: FlutterViewController) {
        appMethodChannel = FlutterMethodChannel(
            name: "app",
            binaryMessenger: flutterViewController.engine.binaryMessenger
        )

        appMethodChannel?.setMethodCallHandler { [weak self] call, result in
            guard let self = self else {
                result(FlutterError(code: "UNAVAILABLE", message: "窗口不可用", details: nil))
                return
            }

            switch call.method {
            case "performMenuAction":
                let arguments = call.arguments as? [String: Any]
                let selectors: [String: Selector] = [
                    "hide": #selector(NSApplication.hide(_:)),
                    "hideOthers": #selector(NSApplication.hideOtherApplications(_:)),
                    "showAll": #selector(NSApplication.unhideAllApplications(_:)),
                    "bringAllToFront": #selector(NSApplication.arrangeInFront(_:)),
                    "fullScreen": #selector(NSWindow.toggleFullScreen(_:)),
                    "zoom": #selector(NSWindow.performZoom(_:)),
                    "undo": Selector(("undo:")), "redo": Selector(("redo:")),
                    "cut": Selector(("cut:")), "copy": Selector(("copy:")),
                    "paste": Selector(("paste:")), "selectAll": Selector(("selectAll:"))
                ]
                if let action = arguments?["action"] as? String, let selector = selectors[action] {
                    NSApp.sendAction(selector, to: nil, from: self)
                }
                result(nil)
            case "getPackageIcon":
                let arguments = call.arguments as? [String: Any]
                let processPath = arguments?["processPath"] as? String ?? ""
                let processName = arguments?["packageName"] as? String ?? ""
                result(self.processIconData(processPath: processPath, processName: processName))
            default:
                result(FlutterMethodNotImplemented)
            }
        }
    }

    private func setupSystemWakeNotification() {
        systemDidWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.appMethodChannel?.invokeMethod("systemDidWake", arguments: nil)
        }
    }

    private func setDockIcon(named iconName: String) -> Bool {
        guard let iconPath = Bundle.main.privateFrameworksURL?
            .appendingPathComponent("App.framework/Resources/flutter_assets/assets/images/\(iconName).png").path,
              let image = NSImage(contentsOfFile: iconPath) else {
            if let appIcon = NSImage(named: "AppIcon") {
                NSApp.applicationIconImage = appIcon
            }
            return false
        }

        NSApp.applicationIconImage = image
        return true
    }

    private func processIconData(processPath: String, processName: String) -> FlutterStandardTypedData? {
        return autoreleasepool {
            let image: NSImage?
            if processPath.isEmpty {
                if processName.isEmpty {
                    image = NSApp.applicationIconImage
                } else {
                    let application = NSWorkspace.shared.runningApplications.first { application in
                        let names = [
                            application.localizedName,
                            application.executableURL?.lastPathComponent,
                            application.bundleURL?.deletingPathExtension().lastPathComponent,
                        ].compactMap { $0 }
                        return names.contains { $0.caseInsensitiveCompare(processName) == .orderedSame }
                    }
                    let iconPath = application?.bundleURL?.path ?? application?.executableURL?.path
                    image = iconPath.map { NSWorkspace.shared.icon(forFile: $0) }
                }
            } else {
                var iconPath = processPath
                if let range = processPath.range(of: ".app/", options: .caseInsensitive) {
                    iconPath = String(processPath[..<range.upperBound].dropLast())
                }
                image = NSWorkspace.shared.icon(forFile: iconPath)
            }
            guard let image else { return nil }

            let size = NSSize(width: 64, height: 64)
            let resized = NSImage(size: size)
            resized.lockFocus()
            NSGraphicsContext.current?.imageInterpolation = .high
            image.draw(in: NSRect(origin: .zero, size: size))
            resized.unlockFocus()

            guard let tiff = resized.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiff),
                  let data = bitmap.representation(using: .png, properties: [:]) else {
                return nil
            }
            return FlutterStandardTypedData(bytes: data)
        }
    }

}

private enum MacLaunchAtLogin {
    static var isEnabled: Bool {
        if #available(macOS 13, *) {
            return LaunchAtLogin.isEnabled
        }
        return LegacyLaunchAtLogin.isEnabled(
            agentDirectory: LegacyLaunchAtLogin.defaultAgentDirectory,
            bundleURL: Bundle.main.bundleURL
        )
    }

    static func setEnabled(_ enabled: Bool) {
        if #available(macOS 13, *) {
            LaunchAtLogin.isEnabled = enabled
            return
        }
        do {
            // shortcut: 启动项记下当前 App 路径；移动位置后要重新打开并保持开关，才会改写。
            try LegacyLaunchAtLogin.setEnabled(
                enabled,
                agentDirectory: LegacyLaunchAtLogin.defaultAgentDirectory,
                bundleURL: Bundle.main.bundleURL
            )
        } catch {
            NSLog("开机启动设置失败: \(error.localizedDescription)")
        }
    }

    static func removeLegacyAgentIfNeeded() {
        guard #available(macOS 13, *) else { return }
        try? LegacyLaunchAtLogin.setEnabled(
            false,
            agentDirectory: LegacyLaunchAtLogin.defaultAgentDirectory,
            bundleURL: Bundle.main.bundleURL
        )
    }
}
