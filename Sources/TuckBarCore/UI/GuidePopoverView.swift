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
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }

            menuBarDiagram

            VStack(alignment: .leading, spacing: 6) {
                Text(l10n.t("guide.step1"))
                Text(l10n.t("guide.step2"))
                Text(l10n.t("guide.step3"))
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.primary.opacity(0.9))
            .fixedSize(horizontal: false, vertical: true)

            if coordinator.usesNativeHidingEngine {
                permissionsCard
            }

            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text(l10n.t("guide.reveal_style"))
                        .font(.system(size: 11.5))
                    Spacer()
                    Picker("", selection: binding(\.revealStyle)) {
                        ForEach(RevealStyle.allCases, id: \.self) { style in
                            Text(l10n.t("menu.reveal_style.\(style.rawValue)")).tag(style)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(width: 176)
                }

                HStack(spacing: 8) {
                    Text(l10n.t("guide.popup_icon_size"))
                        .font(.system(size: 11.5))
                    Spacer(minLength: 6)
                    Slider(
                        value: popupIconSizeBinding,
                        in: Double(TuckBarSettings.minPopupIconSize)...Double(TuckBarSettings.maxPopupIconSize),
                        step: 1
                    )
                    .controlSize(.small)
                    .frame(width: 112)
                    Text(l10n.t("unit.pt", ["value": "\(coordinator.settings.popupIconSize)"]))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                }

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

                if GlassEffectSupport.isAvailable {
                    HStack {
                        Text(l10n.t("guide.glass_effect"))
                            .font(.system(size: 11.5))
                        Spacer()
                        Toggle("", isOn: binding(\.useGlassEffect))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                    }
                }

                HStack {
                    Text(l10n.t("guide.notification_badge"))
                        .font(.system(size: 11.5))
                    Spacer()
                    Toggle("", isOn: binding(\.showNotificationBadge))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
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
            .tuckGlassCard(enabled: coordinator.settings.useGlassEffect, cornerRadius: 9)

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
                .disabled(coordinator.usesNativeHidingEngine && !coordinator.hasFullDiskAccess)
                .frame(maxWidth: .infinity)
            }
        }
        .padding(14)
        .frame(width: 382)
        .background(
            coordinator.settings.useGlassEffect && GlassEffectSupport.isAvailable
                ? AnyShapeStyle(.clear)
                : AnyShapeStyle(.ultraThinMaterial)
        )
        .onAppear {
            coordinator.refreshPermissions()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            coordinator.refreshPermissions()
        }
    }

    private var permissionsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(l10n.t("permissions.header"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)

            permissionRow(
                title: l10n.t("permissions.fda.title"),
                detail: l10n.t("permissions.fda.detail"),
                granted: coordinator.hasFullDiskAccess,
                actionTitle: l10n.t("permissions.allow"),
                action: { coordinator.requestContainerAccess() }
            )

            permissionRow(
                title: l10n.t("permissions.ax.title"),
                detail: l10n.t("permissions.ax.detail"),
                granted: coordinator.hasAccessibilityAccess,
                actionTitle: l10n.t("permissions.open_settings"),
                action: { coordinator.requestOrOpenAccessibilitySettings() }
            )

            if !coordinator.hasFullDiskAccess {
                HStack(spacing: 6) {
                    Text(l10n.t("permissions.fda.relaunch_hint"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button(l10n.t("permissions.open_settings")) {
                        coordinator.openFullDiskAccessSettings()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    Button(l10n.t("permissions.relaunch")) {
                        coordinator.relaunchApplication()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
        }
        .padding(10)
        .tuckGlassCard(enabled: coordinator.settings.useGlassEffect, cornerRadius: 9)
    }

    private func permissionRow(
        title: String,
        detail: String,
        granted: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(granted ? Color.green : Color.orange)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                Text(detail)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 6)

            if granted {
                Text(l10n.t("permissions.granted"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.green)
            } else {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
            }
        }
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
            .padding(.trailing, 8)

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

    private var popupIconSizeBinding: Binding<Double> {
        Binding(
            get: { Double(coordinator.settings.popupIconSize) },
            set: { newVal in
                let rounded = Int(newVal.rounded())
                if rounded != coordinator.settings.popupIconSize {
                    coordinator.updateSettings { $0.popupIconSize = rounded }
                }
            }
        )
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
