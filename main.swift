import AppKit
import ServiceManagement

let home = FileManager.default.homeDirectoryForCurrentUser.path
let hostAgentPidFile = home + "/.colima/_lima/colima/ha.pid"
let searchPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

enum Status {
    case running, stopped, starting, stopping, failed
}

struct Container {
    let name: String
    let state: String
}

struct PodContainer {
    let namespace: String
    let pod: String
    let container: String
    let state: String
}

func podContainer(_ container: Container) -> PodContainer? {
    let parts = container.name.split(separator: "_").map(String.init)
    guard parts.count >= 4, parts[0] == "k8s" else { return nil }
    return PodContainer(namespace: parts[3], pod: parts[2], container: parts[1], state: container.state)
}

func detailTitle(_ name: String, _ detail: String) -> NSAttributedString {
    let font = NSFont.menuFont(ofSize: 0)
    let title = NSMutableAttributedString(string: name, attributes: [.font: font])
    title.append(NSAttributedString(
        string: "  " + detail,
        attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
    ))
    return title
}

func run(_ args: [String], includeErrors: Bool = false) -> (output: String, ok: Bool) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = args
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = searchPath
    process.environment = environment
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = includeErrors ? pipe : FileHandle.nullDevice
    do {
        try process.run()
    } catch {
        return ("\(error)", false)
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (String(decoding: data, as: UTF8.self), process.terminationStatus == 0)
}

func hostAgentPid() -> Int32? {
    guard let text = try? String(contentsOfFile: hostAgentPidFile, encoding: .utf8),
          let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
          kill(pid, 0) == 0
    else { return nil }
    return pid
}

func readableError(_ output: String) -> String {
    let lastLine = output.split(separator: "\n").last.map(String.init) ?? "unknown error"
    if let range = lastLine.range(of: #"msg="([^"]*)""#, options: .regularExpression) {
        return String(lastLine[range].dropFirst(5).dropLast())
    }
    return String(lastLine.prefix(80))
}

func gigabytes(_ bytes: Double) -> String {
    "\(Int((bytes / 1_073_741_824).rounded())) GB"
}

func vmSize() -> String? {
    let result = run(["colima", "list", "--json"])
    for line in result.output.split(separator: "\n") {
        guard let data = line.data(using: .utf8),
              let profile = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              profile["name"] as? String == "default"
        else { continue }
        let cpus = profile["cpus"] as? Int ?? 0
        let memory = profile["memory"] as? Double ?? 0
        let disk = profile["disk"] as? Double ?? 0
        return "\(cpus) CPUs · \(gigabytes(memory)) memory · \(gigabytes(disk)) disk"
    }
    return nil
}

func runningContainers() -> [Container] {
    let result = run(["docker", "--context", "colima", "ps", "--format", "{{.Names}}\t{{.Status}}"])
    guard result.ok else { return [] }
    return result.output.split(separator: "\n").map { line in
        let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
        return Container(name: parts[0], state: parts.count > 1 ? parts[1] : "")
    }
}

func energyUse(hostAgent: Int32) -> String {
    let vmPids = run(["pgrep", "-f", "com.apple.Virtualization.VirtualMachine"]).output
        .split(separator: "\n").map(String.init)
    var args = ["top", "-l", "2", "-s", "1", "-stats", "pid,cpu,power", "-pid", String(hostAgent)]
    for pid in vmPids {
        args += ["-pid", pid]
    }
    let lines = run(args).output.split(separator: "\n")
    guard let header = lines.lastIndex(where: { $0.hasPrefix("PID") }) else {
        return "Energy use unknown"
    }
    var cpu = 0.0
    var power = 0.0
    for line in lines[(header + 1)...] {
        let columns = line.split(separator: " ")
        guard columns.count >= 3 else { continue }
        cpu += Double(columns[1]) ?? 0
        power += Double(columns[2]) ?? 0
    }
    return String(format: "Energy impact %.1f · CPU %.0f%%", power, cpu)
}

func tinted(_ mask: NSImage, _ color: NSColor) -> NSImage {
    let image = NSImage(size: mask.size)
    image.lockFocus()
    mask.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
    color.set()
    NSRect(origin: .zero, size: mask.size).fill(using: .sourceAtop)
    image.unlockFocus()
    return image
}

final class Controller: NSObject, NSMenuDelegate {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    let blackLlama: NSImage
    let whiteLlama: NSImage
    var shownStatus: Status?
    var action: Status?
    var lastError: String?
    var kubernetesAction: String?
    var kubernetesError: String?
    var size: String?
    var energy: String?
    var containers: [Container] = []
    var timer: Timer?

    override init() {
        let mask = Bundle.main.image(forResource: "llama") ?? NSImage()
        blackLlama = tinted(mask, .black)
        whiteLlama = tinted(mask, .white)
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        updateIcon()
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.updateIcon() }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    var status: Status {
        if let action { return action }
        if hostAgentPid() != nil { return .running }
        return lastError == nil ? .stopped : .failed
    }

    func updateIcon() {
        let current = status
        guard current != shownStatus else { return }
        shownStatus = current
        let dotColor: NSColor? = switch current {
        case .running: .systemGreen
        case .starting, .stopping: .systemYellow
        case .failed: .systemRed
        case .stopped: nil
        }
        let size = NSSize(width: 18 * 73 / 92, height: 18)
        let dot = NSRect(x: size.width - 6, y: 12, width: 6, height: 6)
        let image = NSImage(size: size, flipped: false) { [blackLlama, whiteLlama] rect in
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let icon = NSImage(size: size)
            icon.lockFocus()
            (dark ? whiteLlama : blackLlama).draw(
                in: rect,
                from: .zero,
                operation: .sourceOver,
                fraction: current == .stopped ? 0.4 : 1
            )
            if let dotColor {
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: dot.insetBy(dx: -1.25, dy: -1.25)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                dotColor.setFill()
                NSBezierPath(ovalIn: dot).fill()
            }
            icon.unlockFocus()
            icon.draw(in: rect)
            return true
        }
        statusItem.button?.image = image
    }

    func menuWillOpen(_ menu: NSMenu) {
        updateIcon()
        rebuildMenu()
        DispatchQueue.global().async {
            let size = vmSize()
            let running = hostAgentPid() != nil
            let containers = running ? runningContainers() : []
            DispatchQueue.main.async {
                self.size = size
                self.containers = containers
                self.rebuildMenu()
            }
        }
        if let pid = hostAgentPid() {
            DispatchQueue.global().async {
                let energy = energyUse(hostAgent: pid)
                DispatchQueue.main.async {
                    self.energy = energy
                    self.rebuildMenu()
                }
            }
        }
    }

    func addLabel(_ title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
    }

    func addButton(_ title: String, _ action: Selector, enabled: Bool = true) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
        menu.addItem(item)
        return item
    }

    func rebuildMenu() {
        menu.removeAllItems()
        let current = status
        switch current {
        case .running: addLabel("Colima is running")
        case .stopped: addLabel("Colima is stopped")
        case .starting: addLabel("Colima is starting…")
        case .stopping: addLabel("Colima is stopping…")
        case .failed: addLabel("Colima failed: \(lastError ?? "unknown error")")
        }
        if let size { addLabel(size) }
        if current == .running {
            addLabel(energy ?? "Measuring energy use…")
            menu.addItem(.separator())
            let plainContainers = containers.filter { podContainer($0) == nil }
            if plainContainers.isEmpty {
                addLabel("No containers running")
            }
            for container in plainContainers {
                let item = NSMenuItem(title: container.name, action: nil, keyEquivalent: "")
                let submenu = NSMenu()
                let state = NSMenuItem(title: container.state, action: nil, keyEquivalent: "")
                state.isEnabled = false
                submenu.addItem(state)
                for (title, command) in [("Stop", "stop"), ("Restart", "restart")] {
                    let button = NSMenuItem(title: title, action: #selector(containerAction(_:)), keyEquivalent: "")
                    button.target = self
                    button.representedObject = [command, container.name]
                    submenu.addItem(button)
                }
                item.submenu = submenu
                menu.addItem(item)
            }
            addKubernetesSection()
        }
        menu.addItem(.separator())
        let busy = current == .starting || current == .stopping
        _ = addButton(current == .running ? "Stop Colima" : "Start Colima", #selector(toggleColima), enabled: !busy)
        let login = addButton("Open at Login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        _ = addButton("Quit", #selector(quit))
    }

    func addKubernetesSection() {
        menu.addItem(.separator())
        let podContainers = containers.compactMap(podContainer)
        let kubernetesRunning = !podContainers.isEmpty
        if let kubernetesAction {
            addLabel("Kubernetes is \(kubernetesAction)…")
        } else if let kubernetesError {
            addLabel("Kubernetes failed: \(kubernetesError)")
        } else {
            addLabel(kubernetesRunning ? "Kubernetes is running" : "Kubernetes is off")
        }
        let visible = podContainers.filter { $0.container != "POD" }
        for namespace in Set(visible.map(\.namespace)).sorted() {
            addLabel(namespace)
            let inNamespace = visible.filter { $0.namespace == namespace }
            for pod in Set(inNamespace.map(\.pod)).sorted() {
                let parts = inNamespace.filter { $0.pod == pod }
                let item = NSMenuItem(title: pod, action: nil, keyEquivalent: "")
                item.indentationLevel = 1
                if parts.count == 1 {
                    item.attributedTitle = detailTitle(pod, parts[0].state)
                } else {
                    item.attributedTitle = detailTitle(pod, "\(parts.count) containers")
                    let submenu = NSMenu()
                    submenu.autoenablesItems = false
                    for part in parts {
                        let row = NSMenuItem(title: part.container, action: nil, keyEquivalent: "")
                        row.attributedTitle = detailTitle(part.container, part.state)
                        submenu.addItem(row)
                    }
                    item.submenu = submenu
                }
                menu.addItem(item)
            }
        }
        _ = addButton(
            kubernetesRunning ? "Stop Kubernetes" : "Start Kubernetes",
            #selector(toggleKubernetes),
            enabled: kubernetesAction == nil
        )
    }

    @objc func toggleKubernetes() {
        let starting = !containers.contains { podContainer($0) != nil }
        kubernetesAction = starting ? "starting" : "stopping"
        kubernetesError = nil
        DispatchQueue.global().async {
            let result = run(["colima", "kubernetes", starting ? "start" : "stop"], includeErrors: true)
            let containers = runningContainers()
            DispatchQueue.main.async {
                self.kubernetesAction = nil
                self.kubernetesError = result.ok ? nil : readableError(result.output)
                self.containers = containers
                self.rebuildMenu()
            }
        }
    }

    @objc func toggleColima() {
        let starting = status != .running
        action = starting ? .starting : .stopping
        lastError = nil
        energy = nil
        updateIcon()
        DispatchQueue.global().async {
            let result = run(["colima", starting ? "start" : "stop"], includeErrors: true)
            DispatchQueue.main.async {
                self.action = nil
                self.lastError = result.ok ? nil : readableError(result.output)
                self.updateIcon()
            }
        }
    }

    @objc func containerAction(_ sender: NSMenuItem) {
        guard let parts = sender.representedObject as? [String] else { return }
        DispatchQueue.global().async {
            _ = run(["docker", "--context", "colima"] + parts)
        }
    }

    @objc func toggleLogin() {
        let service = SMAppService.mainApp
        try? service.status == .enabled ? service.unregister() : service.register()
    }

    @objc func quit() {
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
UserDefaults.standard.register(defaults: ["NSStatusItem Preferred Position Item-0": 240])
let controller = Controller()
app.run()
