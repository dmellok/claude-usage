import SwiftUI

enum Page {
    case usage, settings, mqtt, logs
}

struct ContentView: View {
    var usageService: UsageService
    @State private var page = Page.usage
    @AppStorage("show5Hour") private var show5Hour = true
    @AppStorage("show7Day") private var show7Day = true
    @AppStorage("showOpus") private var showOpus = true
    @AppStorage("showSonnet") private var showSonnet = true
    @AppStorage("showDesign") private var showDesign = true
    @AppStorage("showExtraUsage") private var showExtraUsage = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch page {
            case .usage:
                usageView
            case .settings:
                SettingsView(page: $page)
            case .mqtt:
                MQTTSettingsView(page: $page)
            case .logs:
                LogView(page: $page, usageService: usageService)
            }
        }
        .padding()
        .frame(width: 280)
        .onAppear { page = .usage }
    }

    private var usageView: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if let error = usageService.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.caption)

                if usageService.needsRelogin {
                    Button("Open Claude Code (type /login)") {
                        let tempScript = NSTemporaryDirectory() + "claude-login.command"
                        try? "#!/bin/bash\n/opt/homebrew/bin/claude\n".write(toFile: tempScript, atomically: true, encoding: .utf8)
                        chmod(tempScript, 0o755)
                        let process = Process()
                        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                        process.arguments = [tempScript]
                        try? process.run()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            if let data = usageService.usageData {
                usageContent(data)
            } else if usageService.isLoading {
                HStack {
                    Spacer()
                    ProgressView()
                        .controlSize(.small)
                    Spacer()
                }
                .frame(height: 60)
            }

            Divider()
            footer
        }
    }

    private var header: some View {
        HStack {
            Text("Claude Code Usage")
                .font(.headline)
            Spacer()
            if usageService.isLoading {
                ProgressView()
                    .controlSize(.small)
            }
            Button(action: { Task { await usageService.fetchUsage(force: true) } }) {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .disabled(usageService.isLoading)
        }
    }

    @ViewBuilder
    private func usageContent(_ data: UsageData) -> some View {
        if show5Hour, let fiveHour = data.fiveHour {
            UsageSection(title: "5-hour window", window: fiveHour)
        }

        if show7Day, let sevenDay = data.sevenDay {
            UsageSection(title: "7-day window", window: sevenDay)
        }

        if showOpus, let opus = data.sevenDayOpus, opus.resetsAt != nil {
            UsageSection(title: "  Opus", window: opus)
        }

        if showSonnet, let sonnet = data.sevenDaySonnet, sonnet.resetsAt != nil {
            UsageSection(title: "  Sonnet", window: sonnet)
        }

        if showDesign, let design = data.sevenDayDesign, design.resetsAt != nil {
            UsageSection(title: "  Design", window: design)
        }

        if showExtraUsage, let extra = data.extraUsage, extra.isEnabled == true {
            Divider()
            extraUsageSection(extra)
        }
    }

    private func extraUsageSection(_ extra: ExtraUsage) -> some View {
        let used = (extra.usedCredits ?? 0) / 100
        let limit = (extra.monthlyLimit ?? 0) / 100
        let currency = extra.currency ?? ""
        let pct = extra.utilization ?? 0

        return VStack(alignment: .leading, spacing: 4) {
            Text("Extra usage: $\(formatCredits(used))/$\(formatCredits(limit)) \(currency)")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                UsageBar(percentage: pct)
                Text("\(Int(pct))%")
                    .font(.caption)
                    .monospacedDigit()
                    .frame(width: 32, alignment: .trailing)
            }
        }
    }

    private func formatCredits(_ value: Double) -> String {
        value == value.rounded() ? String(format: "%.0f", value) : String(format: "%.2f", value)
    }

    private var footer: some View {
        HStack {
            if let lastUpdated = usageService.lastUpdated {
                Text("Updated \(lastUpdated.formatted(date: .omitted, time: .standard))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: { page = .logs }) {
                Image(systemName: "doc.text")
            }
            .buttonStyle(.borderless)
            Button(action: { page = .settings }) {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.caption)
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @Binding var page: Page
    @AppStorage("menuBarIcon") private var selectedIcon = "sparkle"
    @AppStorage("pollingInterval") private var pollingInterval = 10.0
    @AppStorage("show5Hour") private var show5Hour = true
    @AppStorage("show7Day") private var show7Day = true
    @AppStorage("showOpus") private var showOpus = true
    @AppStorage("showSonnet") private var showSonnet = true
    @AppStorage("showDesign") private var showDesign = true
    @AppStorage("showExtraUsage") private var showExtraUsage = true

    private let intervalSteps: [Double] = [5, 10, 15, 30, 60]
    private let iconOptions = [
        "gauge.with.needle", "gauge.with.needle.fill",
        "gauge.with.dots.needle.33percent", "gauge.with.dots.needle.67percent",
        "chart.bar", "chart.bar.fill",
        "chart.line.uptrend.xyaxis", "chart.xyaxis.line",
        "chart.pie", "chart.pie.fill",
        "chart.dots.scatter", "percent",
        "dial.low", "dial.medium", "dial.high",
        "speedometer",
        "sparkle", "star", "bolt", "brain",
        "cpu", "atom", "wand.and.stars", "terminal",
        "curlybraces", "chevron.left.forwardslash.chevron.right",
        "bubble.left", "c.circle"
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button(action: { page = .usage }) {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.borderless)
                Text("Settings")
                    .font(.headline)
                Spacer()
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Polling Interval")
                    .font(.subheadline)
                    .fontWeight(.medium)

                HStack(spacing: 6) {
                    ForEach(intervalSteps, id: \.self) { step in
                        Button(action: { pollingInterval = step }) {
                            Text(step < 60 ? "\(Int(step))m" : "1h")
                                .font(.caption)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(pollingInterval == step ? Color.accentColor.opacity(0.2) : Color.clear)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(pollingInterval == step ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: 1)
                                )
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Menu Bar Icon")
                    .font(.subheadline)
                    .fontWeight(.medium)

                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
                    ForEach(iconOptions, id: \.self) { icon in
                        Button(action: { selectedIcon = icon }) {
                            Image(systemName: icon)
                                .font(.title2)
                                .frame(width: 40, height: 40)
                                .background(
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(selectedIcon == icon ? Color.accentColor.opacity(0.2) : Color.clear)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(selectedIcon == icon ? Color.accentColor : Color.clear, lineWidth: 1.5)
                                )
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Visible Sections")
                    .font(.subheadline)
                    .fontWeight(.medium)

                VStack(alignment: .leading, spacing: 4) {
                    Toggle("5-hour window", isOn: $show5Hour)
                    Toggle("7-day window", isOn: $show7Day)
                    Toggle("Opus", isOn: $showOpus)
                    Toggle("Sonnet", isOn: $showSonnet)
                    Toggle("Design", isOn: $showDesign)
                    Toggle("Extra usage", isOn: $showExtraUsage)
                }
                .font(.caption)
                .toggleStyle(.switch)
                .controlSize(.mini)
            }

            Divider()

            Button(action: { page = .mqtt }) {
                HStack {
                    Label("MQTT Publishing", systemImage: "network")
                        .font(.subheadline)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.borderless)
        }
    }
}

// MARK: - MQTT Settings

struct MQTTSettingsView: View {
    @Binding var page: Page

    @State private var enabled: Bool
    @State private var host: String
    @State private var port: Int
    @State private var username: String
    @State private var password: String
    @State private var topic: String
    @State private var saved = false

    init(page: Binding<Page>) {
        _page = page
        let defaults = UserDefaults.standard
        _enabled = State(initialValue: defaults.bool(forKey: "mqttEnabled"))
        _host = State(initialValue: defaults.string(forKey: "mqttHost") ?? "")
        _port = State(initialValue: defaults.object(forKey: "mqttPort") as? Int ?? 1883)
        _username = State(initialValue: defaults.string(forKey: "mqttUsername") ?? "")
        _password = State(initialValue: defaults.string(forKey: "mqttPassword") ?? "")
        _topic = State(initialValue: defaults.string(forKey: "mqttTopic") ?? "claude/usage")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button(action: { page = .settings }) {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.borderless)
                Text("MQTT")
                    .font(.headline)
                Spacer()
            }

            Toggle("Enabled", isOn: $enabled)
                .font(.subheadline)

            if enabled {
                HStack(spacing: 8) {
                    TextField("Host", text: $host)
                        .textFieldStyle(.roundedBorder)
                    TextField("Port", value: $port, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 64)
                }
                TextField("Username", text: $username)
                    .textFieldStyle(.roundedBorder)
                SecureField("Password", text: $password)
                    .textFieldStyle(.roundedBorder)
                TextField("Topic", text: $topic)
                    .textFieldStyle(.roundedBorder)
            }

            Spacer().frame(height: 4)

            HStack {
                Spacer()
                if saved {
                    Text("Saved")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                Button("Save") {
                    save()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
    }

    private func save() {
        let defaults = UserDefaults.standard
        defaults.set(enabled, forKey: "mqttEnabled")
        defaults.set(host, forKey: "mqttHost")
        defaults.set(port, forKey: "mqttPort")
        defaults.set(username, forKey: "mqttUsername")
        defaults.set(password, forKey: "mqttPassword")
        defaults.set(topic, forKey: "mqttTopic")
        saved = true
    }
}

// MARK: - Logs

struct LogView: View {
    @Binding var page: Page
    var usageService: UsageService

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(action: { page = .usage }) {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.borderless)
                Text("Logs")
                    .font(.headline)
                Spacer()
                Button(action: { usageService.logs.removeAll() }) {
                    Text("Clear")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
            }

            if usageService.logs.isEmpty {
                Text("No log entries yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 20)
            } else {
                ScrollView {
                    Text(usageService.logs.reversed().joined(separator: "\n"))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 300)
            }
        }
    }
}

// MARK: - Usage Components

struct UsageSection: View {
    let title: String
    let window: UsageWindow

    var body: some View {
        let pct = window.utilization ?? 0

        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("resets in \(formatResetTime(window.resetsAt))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                UsageBar(percentage: pct)
                Text("\(Int(pct))%")
                    .font(.caption)
                    .monospacedDigit()
                    .frame(width: 32, alignment: .trailing)
            }
        }
    }
}

struct UsageBar: View {
    let percentage: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(.quaternary)
                if percentage > 0 {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(barColor)
                        .frame(width: geo.size.width * min(max(percentage / 100, 0), 1))
                }
            }
        }
        .frame(height: 8)
    }

    private var barColor: Color {
        if percentage >= 90 { return .red }
        if percentage >= 70 { return .orange }
        return .blue
    }
}

private func formatResetTime(_ isoString: String?) -> String {
    guard let isoString, !isoString.isEmpty else { return "—" }

    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    var date = formatter.date(from: isoString)
    if date == nil {
        formatter.formatOptions = [.withInternetDateTime]
        date = formatter.date(from: isoString)
    }
    guard let date else { return "—" }

    let seconds = Int(date.timeIntervalSinceNow)
    if seconds <= 0 { return "due" }

    let hours = seconds / 3600
    let minutes = (seconds % 3600) / 60

    if hours >= 24 {
        let days = hours / 24
        let remHours = hours % 24
        return "\(days)d \(remHours)h"
    }
    if hours > 0 { return "\(hours)h \(minutes)m" }
    return "\(minutes)m"
}

#Preview {
    ContentView(usageService: UsageService())
}
