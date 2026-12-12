import SwiftUI

public struct GuidePopoverView: View {
    @ObservedObject var coordinator: TuckCoordinator
    @ObservedObject var l10n: L10n = .shared
    let onDoneTuck: () -> Void
    let onClose: () -> Void

    public init(
        coordinator: TuckCoordinator,
        onDoneTuck: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.onDoneTuck = onDoneTuck
        self.onClose = onClose
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(red: 0.20, green: 0.68, blue: 0.86).opacity(0.18))
                        .frame(width: 32, height: 32)
                    Image(systemName: "infinity")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color(red: 0.30, green: 0.82, blue: 0.94))
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(l10n.t("guide.title"))
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(l10n.t("guide.subtitle"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if coordinator.isOrderInvalid {
                HStack(spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: 12))
                    Text(l10n.t("guide.order_warning"))
                        .font(.system(size: 11))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(9)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            }

            // Mini visual diagram of divider + infinity toggle
            menuBarDiagram

            VStack(alignment: .leading, spacing: 6) {
                Text(l10n.t("guide.step1"))
                Text(l10n.t("guide.step2"))
                Text(l10n.t("guide.step3"))
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.primary.opacity(0.9))
            .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text(l10n.t("guide.icon_style"))
                        .font(.system(size: 11.5))
                    Spacer()
                    Picker("", selection: binding(\.iconStyle)) {
                        Text("∞").tag(ToggleIconStyle.infinity)
                        Text("‹").tag(ToggleIconStyle.chevron)
                        Text("•").tag(ToggleIconStyle.dot)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 130)
                }

                HStack {
                    Text(l10n.t("guide.auto_collapse"))
                        .font(.system(size: 11.5))
                    Spacer()
                    Picker("", selection: binding(\.autoCollapseSeconds)) {
                        ForEach(TuckBarSettings.allowedAutoCollapseSeconds, id: \.self) { sec in
                            let label = sec == 0
                                ? l10n.t("menu.auto_collapse.off")
                                : l10n.t("menu.auto_collapse.seconds", ["seconds": "\(sec)"])
                            Text(label).tag(sec)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(width: 110)
                }

                HStack {
                    Text(l10n.t("guide.launch_at_login"))
                        .font(.system(size: 11.5))
                    Spacer()
                    Toggle("", isOn: binding(\.launchAtLogin))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }
            }
            .padding(10)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75))

            HStack(spacing: 8) {
                Button(l10n.t("guide.close")) {
                    onClose()
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)

                Button(l10n.t("guide.done_tuck")) {
                    onDoneTuck()
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.20, green: 0.68, blue: 0.86))
                .frame(maxWidth: .infinity)
            }
        }
        .padding(14)
        .frame(width: 356)
        .background(.ultraThinMaterial)
    }

    private var menuBarDiagram: some View {
        HStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "cloud")
                Image(systemName: "lock.shield")
                Image(systemName: "tray.full")
                Image(systemName: "waveform")
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))

            RoundedRectangle(cornerRadius: 1)
                .fill(Color.primary.opacity(0.45))
                .frame(width: 2, height: 13)
                .padding(.horizontal, 8)

            Image(systemName: "infinity")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(red: 0.30, green: 0.82, blue: 0.94))
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Color(red: 0.20, green: 0.68, blue: 0.86).opacity(0.18), in: RoundedRectangle(cornerRadius: 6))

            Spacer()

            HStack(spacing: 9) {
                Image(systemName: "wifi")
                Image(systemName: "battery.100")
                Text("12:15")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
            }
            .font(.system(size: 11))
            .foregroundStyle(.primary.opacity(0.85))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75))
    }

    private func binding<T>(_ keyPath: WritableKeyPath<TuckBarSettings, T>) -> Binding<T> {
        Binding(
            get: { coordinator.settings[keyPath: keyPath] },
            set: { newVal in
                coordinator.updateSettings { $0[keyPath: keyPath] = newVal }
            }
        )
    }
}

/// Visual comparison card used by `--render-screenshots` for README documentation.
public struct MenuBarComparisonPreview: View {
    @ObservedObject var l10n: L10n = .shared

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            strip(label: l10n.t("demo.collapsed_label"), expanded: false)
            strip(label: l10n.t("demo.expanded_label"), expanded: true)
        }
        .padding(22)
        .frame(width: 680)
        .background(Color(red: 0.09, green: 0.10, blue: 0.13))
    }

    private func strip(label: String, expanded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Text("Finder   File   Edit   View")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.85))

                Spacer()

                if expanded {
                    HStack(spacing: 11) {
                        Image(systemName: "cloud.fill")
                        Image(systemName: "lock.shield.fill")
                        Image(systemName: "antenna.radiowaves.left.and.right")
                        Image(systemName: "waveform")
                        Image(systemName: "tray.full.fill")
                        Image(systemName: "keyboard")
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(.primary.opacity(0.75))

                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.primary.opacity(0.45))
                        .frame(width: 2, height: 13)
                }

                Image(systemName: "infinity")
                    .font(.system(size: 13.5, weight: expanded ? .bold : .medium))
                    .foregroundStyle(Color(red: 0.30, green: 0.82, blue: 0.94))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color(red: 0.20, green: 0.68, blue: 0.86).opacity(expanded ? 0.22 : 0.12), in: RoundedRectangle(cornerRadius: 5))

                HStack(spacing: 10) {
                    Text("10.4 GB")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    Image(systemName: "wifi")
                    Image(systemName: "battery.100")
                    Text("12:15")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                }
                .font(.system(size: 12))
                .foregroundStyle(.primary.opacity(0.9))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Color(red: 0.15, green: 0.16, blue: 0.20), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75))
        }
    }
}
