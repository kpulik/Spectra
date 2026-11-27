import Foundation

/// A structured description of what a process is (AGENTS.md section 70).
public struct ProcessExplanation: Sendable, Equatable {
    public let title: String
    public let technicalDescription: String
    public let plainWhatItDoes: String
    public let plainShouldYouQuit: String
    public let plainWhatHappens: String
    public let confidence: ExplanationConfidence

    public init(
        title: String, technicalDescription: String, plainWhatItDoes: String,
        plainShouldYouQuit: String, plainWhatHappens: String, confidence: ExplanationConfidence
    ) {
        self.title = title
        self.technicalDescription = technicalDescription
        self.plainWhatItDoes = plainWhatItDoes
        self.plainShouldYouQuit = plainShouldYouQuit
        self.plainWhatHappens = plainWhatHappens
        self.confidence = confidence
    }
}

/// Local, offline database of process explanations.
///
/// Scope rule (AGENTS.md sections 18 and 70): entries exist only for processes whose
/// purpose is publicly documented, mostly by man page. Anything not in the table gets a
/// structural description derived from observable facts (path, bundle, uid) or an explicit
/// "could not determine", never an invented account of an undocumented Apple daemon.
public struct ExplanationDatabase: Sendable {

    public init() {}

    public func explanation(for process: ProcessSnapshot) -> ProcessExplanation {
        if let bundle = process.bundleIdentifier, let hit = Self.byBundleIdentifier[bundle] {
            return hit
        }
        if let hit = Self.byName[process.shortName] {
            return hit
        }
        if let path = process.executablePath {
            for (fragment, explanation) in Self.byPathFragment where path.contains(fragment) {
                return explanation
            }
        }
        return Self.structuralFallback(for: process)
    }

    // MARK: - Fallbacks derived from observable facts only

    private static func structuralFallback(for process: ProcessSnapshot) -> ProcessExplanation {
        let path = process.executablePath

        if process.isApplication {
            let appName = process.applicationName ?? process.name
            return ProcessExplanation(
                title: appName,
                technicalDescription: """
                    Application bundle process\(process.bundleIdentifier.map { " with bundle identifier \($0)" } ?? "").
                    """,
                plainWhatItDoes: "This is an app you or macOS launched.",
                plainShouldYouQuit: "Usually yes, if you no longer need it.",
                plainWhatHappens: "The app closes. Anything you have not saved may be lost.",
                confidence: .likely
            )
        }

        if let path, path.contains(".app/Contents/") {
            return ProcessExplanation(
                title: process.name,
                technicalDescription: "Helper executable inside an application bundle.",
                plainWhatItDoes: """
                    A background helper belonging to an app. Many apps split work such as \
                    rendering web pages or decoding video into separate helper processes.
                    """,
                plainShouldYouQuit: "Usually the owning app should be quit instead.",
                plainWhatHappens: "The app normally restarts the helper, or the feature it powers stops working.",
                confidence: .likely
            )
        }

        if let path, path.hasPrefix("/usr/libexec/") || path.hasPrefix("/System/") {
            return ProcessExplanation(
                title: process.name,
                technicalDescription: "System executable at \(path).",
                plainWhatItDoes: """
                    We could identify this as a macOS background process, but we could not \
                    reliably determine its specific purpose.
                    """,
                plainShouldYouQuit: "Not recommended.",
                plainWhatHappens: "macOS usually restarts these automatically, but a feature may stop working until it does.",
                confidence: .unknown
            )
        }

        return ProcessExplanation(
            title: process.name,
            technicalDescription: path.map { "Executable at \($0)." }
                ?? "No executable path available for this process.",
            plainWhatItDoes: """
                We could not reliably determine what this process does.
                """,
            plainShouldYouQuit: "Spectra cannot advise confidently. Investigate before quitting it.",
            plainWhatHappens: "Unknown.",
            confidence: .unknown
        )
    }

    // MARK: - Curated entries

    private static func entry(
        _ title: String, _ technical: String, _ does: String, _ quit: String, _ happens: String,
        _ confidence: ExplanationConfidence = .known
    ) -> ProcessExplanation {
        ProcessExplanation(
            title: title, technicalDescription: technical, plainWhatItDoes: does,
            plainShouldYouQuit: quit, plainWhatHappens: happens, confidence: confidence
        )
    }

    static let byName: [String: ProcessExplanation] = [
        "kernel_task": entry(
            "kernel_task",
            "Aggregate accounting for kernel threads. Not a user-space process and cannot be signalled.",
            "This is macOS itself, not an app. Its CPU time covers work the core of the system does, including managing heat.",
            "No. It cannot be quit.",
            "macOS does not allow it to be terminated."
        ),
        "launchd": entry(
            "launchd",
            "System-wide and per-user service manager, described in launchd(8). Runs as pid 1 and is the ancestor of every other process.",
            "macOS uses launchd to start and supervise every other program on the system.",
            "No.",
            "Terminating launchd panics the system and forces a restart."
        ),
        "WindowServer": entry(
            "WindowServer",
            "Compositing display server. Owns the connection between applications and the screen.",
            "This is what actually draws windows on your display. Every app talks to it to appear on screen.",
            "No.",
            "The graphical session ends and you are logged out immediately."
        ),
        "loginwindow": entry(
            "loginwindow",
            "Manages the login session lifecycle, including login, logout, restart and shutdown.",
            "Runs your login session and handles logging out and shutting down.",
            "No.",
            "You are logged out and any unsaved work in open apps is lost."
        ),
        "Finder": entry(
            "Finder",
            "The macOS file manager and desktop process.",
            "Shows your desktop, windows of files and folders, and the sidebar.",
            "It is usually safe. macOS restarts it automatically.",
            "The desktop and any open Finder windows disappear briefly, then come back."
        ),
        "Dock": entry(
            "Dock",
            "Hosts the Dock, Mission Control, Launchpad and Stage Manager.",
            "Draws the Dock at the edge of your screen and runs Mission Control.",
            "It is usually safe. macOS restarts it automatically.",
            "The Dock disappears for a moment and then reappears."
        ),
        "SystemUIServer": entry(
            "SystemUIServer",
            "Hosts menu bar extras (menu-bar status items) for the current session.",
            "Draws some of the small icons on the right side of the menu bar.",
            "Usually safe. macOS restarts it automatically.",
            "Menu bar icons vanish briefly and then return."
        ),
        "coreaudiod": entry(
            "coreaudiod",
            "Core Audio daemon, described in coreaudiod(8). Mediates audio device access for all applications.",
            "Handles all sound input and output on your Mac.",
            "Not recommended while audio is playing.",
            "Audio stops for a moment. macOS restarts the daemon, and apps usually recover."
        ),
        "configd": entry(
            "configd",
            "System configuration daemon, described in configd(8). Maintains dynamic network and system configuration state.",
            "Keeps track of your network settings and tells apps when the network changes.",
            "No.",
            "Networking behaves unpredictably until it is restarted."
        ),
        "powerd": entry(
            "powerd",
            "Power management daemon, described in powerd(8). Handles sleep, wake and power assertions.",
            "Manages sleep, wake and battery behaviour.",
            "No.",
            "Sleep and wake stop working correctly."
        ),
        "opendirectoryd": entry(
            "opendirectoryd",
            "Open Directory daemon. Resolves users, groups and authentication for the whole system.",
            "Looks up user accounts and passwords whenever something needs to check who you are.",
            "No.",
            "Logins and permission checks fail across the system."
        ),
        "securityd": entry(
            "securityd",
            "Security daemon that manages keychains and cryptographic operations, described in securityd(8).",
            "Guards your passwords and keychain items.",
            "No.",
            "Apps lose access to saved passwords and certificates."
        ),
        "trustd": entry(
            "trustd",
            "Evaluates certificate trust on behalf of other processes, described in trustd(8).",
            "Checks that websites and apps have valid security certificates.",
            "Not recommended.",
            "Secure connections may fail until macOS restarts it."
        ),
        "notifyd": entry(
            "notifyd",
            "Notification server for the notify(3) API used for inter-process signalling.",
            "Lets programs on your Mac tell each other when something has changed.",
            "No.",
            "Many apps and services stop reacting to system changes."
        ),
        "distnoted": entry(
            "distnoted",
            "Distributed notification centre daemon, relaying NSDistributedNotificationCenter messages.",
            "Passes messages between apps.",
            "Not recommended.",
            "Apps may stop noticing changes made elsewhere. macOS restarts it."
        ),
        "cfprefsd": entry(
            "cfprefsd",
            "CoreFoundation preferences daemon. Reads and writes application preference files.",
            "Saves and loads app settings.",
            "Not recommended.",
            "Recently changed settings may not save. macOS restarts it automatically."
        ),
        "logd": entry(
            "logd",
            "Unified logging daemon that collects log messages from the system.",
            "Collects the diagnostic logs macOS and apps write.",
            "Not recommended.",
            "Log collection stops until it restarts. Little user-visible effect."
        ),
        "syslogd": entry(
            "syslogd",
            "Legacy BSD system logging daemon, described in syslogd(8).",
            "Records older-style system log messages.",
            "Not recommended.",
            "Some logging stops until macOS restarts it."
        ),
        "fseventsd": entry(
            "fseventsd",
            "File system events daemon. Records directory change events used by Spotlight, Time Machine and apps.",
            "Notices when files and folders change so other features can keep up.",
            "Not recommended.",
            "Apps that watch for file changes stop updating until it restarts."
        ),
        "diskarbitrationd": entry(
            "diskarbitrationd",
            "Arbitrates disk mounting and unmounting, described in diskarbitrationd(8).",
            "Handles mounting and ejecting disks and volumes.",
            "No.",
            "Disks may fail to mount or eject properly."
        ),
        "mds": entry(
            "mds",
            "Spotlight metadata server, described in mds(8). Coordinates indexing of file metadata.",
            "Runs Spotlight search indexing.",
            "Not recommended, though it is not dangerous.",
            "Spotlight search results become incomplete until indexing resumes."
        ),
        "mds_stores": entry(
            "mds_stores",
            "Spotlight index store writer, a companion process to mds.",
            "Writes the Spotlight search index to disk.",
            "Not recommended.",
            "Spotlight indexing pauses and resumes later. High disk use from this process is usually temporary."
        ),
        "mdworker": entry(
            "mdworker",
            "Spotlight importer worker. Short-lived process that extracts metadata from individual files.",
            "Reads new or changed files so Spotlight can search inside them.",
            "Usually safe; these come and go constantly.",
            "That one indexing job stops. macOS starts new workers as needed."
        ),
        "mdworker_shared": entry(
            "mdworker_shared",
            "Sandboxed shared Spotlight importer worker process.",
            "Reads new or changed files so Spotlight can search inside them.",
            "Usually safe; these come and go constantly.",
            "That one indexing job stops. macOS starts new workers as needed."
        ),
        "bluetoothd": entry(
            "bluetoothd",
            "Bluetooth daemon managing device pairing and connections.",
            "Runs Bluetooth and keeps your wireless keyboard, mouse and headphones connected.",
            "Not recommended while Bluetooth devices are in use.",
            "Bluetooth devices disconnect and reconnect after macOS restarts the daemon."
        ),
        "hidd": entry(
            "hidd",
            "Human interface device daemon, handling keyboard, mouse and trackpad input events.",
            "Delivers your keyboard and trackpad input to apps.",
            "No.",
            "Input may stop responding until macOS restarts it."
        ),
        "apsd": entry(
            "apsd",
            "Apple Push Notification service daemon. Maintains the persistent push connection.",
            "Keeps the connection that delivers push notifications.",
            "Not recommended.",
            "Push notifications stop arriving until it reconnects."
        ),
        "nsurlsessiond": entry(
            "nsurlsessiond",
            "Background URLSession daemon that performs downloads and uploads on behalf of apps.",
            "Handles downloads and uploads that continue in the background.",
            "Usually safe.",
            "Background transfers pause and typically resume later."
        ),
        "backupd": entry(
            "backupd",
            "Time Machine backup daemon.",
            "Runs Time Machine backups.",
            "Safe, but it interrupts a backup in progress.",
            "The current backup stops and restarts at the next scheduled time."
        ),
        "tccd": entry(
            "tccd",
            "Transparency, Consent and Control daemon. Enforces per-app privacy permissions.",
            "Handles the permission prompts asking whether an app may use your camera, microphone, files and so on.",
            "No.",
            "Privacy permission checks fail and apps may lose access until it restarts."
        ),
        "amfid": entry(
            "amfid",
            "Apple Mobile File Integrity daemon. Validates code signatures when binaries are loaded.",
            "Checks that programs are properly signed before macOS runs them.",
            "No.",
            "Launching applications can fail system-wide."
        ),
        "syspolicyd": entry(
            "syspolicyd",
            "System policy daemon backing Gatekeeper and notarisation checks.",
            "Decides whether apps you download are allowed to open.",
            "No.",
            "App launching and security checks misbehave."
        ),
        "installd": entry(
            "installd",
            "Installation daemon that handles package installation requests.",
            "Installs software packages.",
            "Not while an installation is running.",
            "An in-progress installation may fail and need to be repeated."
        ),
        "softwareupdated": entry(
            "softwareupdated",
            "Software Update daemon that checks for and applies macOS updates.",
            "Checks for and downloads macOS updates.",
            "Safe when no update is being installed.",
            "Update checking stops until macOS restarts the service."
        ),
        "universalaccessd": entry(
            "universalaccessd",
            "Accessibility daemon supporting VoiceOver, Zoom and other assistive features.",
            "Runs accessibility features such as VoiceOver and screen zoom.",
            "Not recommended if you use accessibility features.",
            "Assistive features stop working until it restarts."
        ),
        "photoanalysisd": entry(
            "photoanalysisd",
            "Analyses the Photos library for people, scenes and memories while the machine is idle.",
            "Scans your photo library so Photos can recognise people and places.",
            "Safe.",
            "Photo analysis pauses and resumes later, usually when your Mac is idle."
        ),
        "coreduetd": entry(
            "coreduetd",
            "CoreDuet daemon that records device usage patterns used for proactive suggestions.",
            "Learns usage patterns to power Siri and system suggestions.",
            "Usually safe.",
            "Suggestions become less accurate until it restarts.",
            .likely
        ),
        "cloudd": entry(
            "cloudd",
            "CloudKit daemon handling iCloud database traffic for apps.",
            "Syncs app data with iCloud.",
            "Usually safe.",
            "iCloud syncing pauses and resumes when macOS restarts it.",
            .likely
        ),
        "bird": entry(
            "bird",
            "iCloud Drive document synchronisation helper.",
            "Syncs your iCloud Drive files.",
            "Usually safe.",
            "iCloud Drive syncing pauses and resumes later.",
            .likely
        ),
        "sharingd": entry(
            "sharingd",
            "Supports AirDrop, Handoff, Universal Clipboard and shared services discovery.",
            "Runs AirDrop and Handoff between your Apple devices.",
            "Usually safe.",
            "AirDrop and Handoff stop working until it restarts.",
            .likely
        ),
        "rapportd": entry(
            "rapportd",
            "Supports Continuity features that discover and connect nearby Apple devices.",
            "Lets your Mac find and talk to your other Apple devices nearby.",
            "Usually safe.",
            "Continuity features stop working until it restarts.",
            .likely
        ),
        "identityservicesd": entry(
            "identityservicesd",
            "Identity Services daemon underpinning iMessage and FaceTime account identity.",
            "Handles your Apple account identity for Messages and FaceTime.",
            "Not recommended while using Messages or FaceTime.",
            "Messages and FaceTime may sign out or fail to send until it restarts.",
            .likely
        ),
        "node": entry(
            "node",
            "Node.js JavaScript runtime executing a script or server.",
            "A program written in JavaScript, often a development server or build tool.",
            "Depends entirely on what it is running.",
            "Whatever the script was doing stops. Development servers can simply be restarted.",
            .likely
        ),
    ]

    static let byBundleIdentifier: [String: ProcessExplanation] = [
        "com.apple.Safari": entry(
            "Safari",
            "Apple's web browser. Renders each page in a separate sandboxed WebContent process.",
            "Apple's web browser.",
            "Yes.",
            "Safari closes. It normally offers to reopen your windows next time."
        ),
        "com.google.Chrome": entry(
            "Google Chrome",
            "Chromium-based browser using a multi-process architecture: one browser process plus renderer, GPU and utility helpers.",
            "Google's web browser.",
            "Yes.",
            "Chrome closes along with all its helper processes. It usually offers to restore your tabs."
        ),
    ]

    static let byPathFragment: [(String, ProcessExplanation)] = [
        (
            "Google Chrome Helper (Renderer)",
            entry(
                "Google Chrome Helper (Renderer)",
                "Chrome renderer process. Each hosts one or more tabs or frames in a sandbox.",
                "Runs the content of individual Chrome tabs. Chrome deliberately uses many of these.",
                "Usually safe. It corresponds to particular tabs.",
                "Those tabs show a crash page and can be reloaded.",
                .known
            )
        ),
        (
            "Google Chrome Helper (GPU)",
            entry(
                "Google Chrome Helper (GPU)",
                "Chrome GPU process, responsible for compositing and hardware-accelerated rendering.",
                "Draws Chrome's pages using your graphics hardware.",
                "Usually safe.",
                "Chrome restarts it. The window may flicker briefly.",
                .known
            )
        ),
        (
            "com.apple.WebKit.WebContent",
            entry(
                "WebKit Web Content",
                "Sandboxed WebKit process rendering a single web page for Safari or another WebKit host.",
                "Runs the content of one web page in Safari or an app that shows web pages.",
                "Usually safe. It corresponds to a particular page.",
                "That page reloads or shows an error. Other pages are unaffected.",
                .known
            )
        ),
        (
            "com.apple.WebKit.Networking",
            entry(
                "WebKit Networking",
                "WebKit networking process handling HTTP traffic and cookies for WebKit content processes.",
                "Handles the network side of web pages in Safari.",
                "Usually safe.",
                "Safari restarts it. Pages in flight may need reloading.",
                .known
            )
        ),
    ]
}
